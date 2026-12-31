import Foundation
import NexGenEngine

@MainActor
enum GenerationBatchStore {
    struct Snapshot: Codable, Sendable, Equatable {
        let batch: GenerationBatch
        var journal: GenerationBatchJournal
        let authorityAvailable: Bool
        let authoritySpendEvents: [GenerationSpendEvent]
        let recoveredOutputs: [GenerationBatchOutput]

        init(batch: GenerationBatch, journal: GenerationBatchJournal, authorityAvailable: Bool = false,
             authoritySpendEvents: [GenerationSpendEvent] = [], recoveredOutputs: [GenerationBatchOutput] = []) {
            self.batch = batch
            self.journal = journal
            self.authorityAvailable = authorityAvailable
            self.authoritySpendEvents = authoritySpendEvents
            self.recoveredOutputs = recoveredOutputs
        }

        init(record: GenerationExecutionAuthorityStore.Record, recoveredOutputs: [GenerationBatchOutput] = []) {
            self.init(batch: record.batch, journal: record.journal, authorityAvailable: true,
                authoritySpendEvents: record.spendEvents, recoveredOutputs: recoveredOutputs)
        }

        nonisolated func validate() throws { try journal.validate(batch: batch) }

        /// A job that stopped before its last result keeps the ones it delivered.
        nonisolated func hasVerifiedOutput(_ assetID: String, of execution: GenerationBatchJournal.Execution) -> Bool {
            execution.outputAssetIDs.contains(assetID)
                || recoveredOutputs.contains { $0.asset.id == assetID && $0.itemID == execution.itemID }
        }

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.batch == rhs.batch && lhs.journal == rhs.journal
                && lhs.authorityAvailable == rhs.authorityAvailable
                && lhs.authoritySpendEvents == rhs.authoritySpendEvents
        }
    }

    nonisolated static func load(id: String, home: URL,
                                 authority supplied: GenerationExecutionAuthorityStore? = nil) throws -> Snapshot {
        let authority = try supplied ?? .live()
        let project = try loadProjectIfPresent(id: id, home: home)
        let projectKey = projectIdentity(home: home)
        if let projectKey, let record = try authority.loadIfPresent(projectKey: projectKey, batchID: id) {
            if let project, project.batch != record.batch {
                throw GenerationRequestError.storage("The project batch manifest conflicts with this host's approved execution.")
            }
            let outputs = try authority.hydrate(record, into: home)
            return Snapshot(record: record, recoveredOutputs: outputs)
        }
        guard let project else {
            throw GenerationRequestError.storage("The generation batch is not recorded for this project.")
        }
        return Snapshot(batch: project.batch, journal: project.journal, recoveredOutputs: projectOutputs(project, home: home))
    }

    /// The results a project copy carries with their receipts, for a Mac without the execution record. Damaged ones do not count.
    nonisolated private static func projectOutputs(_ project: Snapshot, home: URL) -> [GenerationBatchOutput] {
        project.journal.executions.flatMap { execution in
            execution.placeholders.compactMap { placeholder in
                try? GenerationBatchOutput.load(authorization: .init(batchID: project.batch.id, itemID: execution.itemID),
                    assetID: placeholder.id, home: home, snapshot: project)
            }
        }
    }

    nonisolated static func all(home: URL,
                                authority supplied: GenerationExecutionAuthorityStore? = nil) throws -> [Snapshot] {
        let authority = try supplied ?? .live()
        let directory = try directory(home: home, create: false)
        var ids: Set<String> = []
        if FileManager.default.fileExists(atPath: directory.path) {
            ids.formUnion(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .map(\.lastPathComponent))
        }
        if let projectKey = projectIdentity(home: home) {
            ids.formUnion(try authority.all(projectKey: projectKey).map { $0.batch.id })
        }
        return try ids.map { try load(id: $0, home: home, authority: authority) }
            .sorted { $0.journal.approvedAt < $1.journal.approvedAt }
    }

    /// The recorded pauses of batches that still hold unsent requests, by batch ID.
    nonisolated static func pauses(_ snapshots: [Snapshot],
                                   authority supplied: GenerationExecutionAuthorityStore? = nil) throws
        -> [String: GenerationExecutionAuthorityStore.PauseRecord] {
        let authority = try supplied ?? .live()
        var pauses: [String: GenerationExecutionAuthorityStore.PauseRecord] = [:]
        for snapshot in snapshots where snapshot.authorityAvailable && snapshot.journal.executions.contains(where: { $0.state == .queued }) {
            pauses[snapshot.batch.id] = try authority.pause(projectKey: snapshot.batch.payload.projectKey, batchID: snapshot.batch.id)
        }
        return pauses
    }

    /// `confirm` runs after the last await, immediately before execution authority is created.
    static func approve(_ batch: GenerationBatch, editor: EditorViewModel,
                        approval: GenerationBatchApproval = .verifiedPrices,
                        authority supplied: GenerationExecutionAuthorityStore? = nil,
                        at date: Date = Date(),
                        automatically: Bool = false,
                        confirm: (@MainActor () throws -> Void)? = nil) async throws -> Snapshot {
        guard let home = editor.workingRoot else {
            throw GenerationRequestError.storage("Save this project before approving a generation batch.")
        }
        guard batch.payload.projectKey == editor.projectId else {
            throw GenerationRequestError.gate("The generation batch belongs to another project.")
        }
        let authority = try supplied ?? .live()
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let workingCopyGeneration = editor.openWorkingCopyGeneration
        let authorityID = try authority.authorityID(projectKey: batch.payload.projectKey, batchID: batch.id)
        let snapshot = Snapshot(batch: batch,
            journal: try GenerationBatchJournal(approving: batch, authorityID: authorityID, approval: approval, at: date,
                automatically: automatically),
            authorityAvailable: true)
        var checked = Set<String>()
        for item in batch.payload.items where checked.insert(item.package.id).inserted {
            try await item.package.requireCurrentContext(editor: editor)
            try await GenerationPackageInputs.validate(package: item.package, editor: editor)
        }
        try scope.requireCurrent(editor: editor)
        var approvedSnapshot: Snapshot?
        defer {
            if let approvedSnapshot, approvedSnapshot.authorityAvailable,
               editor.openWorkingCopyGeneration == workingCopyGeneration,
               editor.projectId == approvedSnapshot.batch.payload.projectKey,
               (try? scope.requireCurrent(editor: editor)) != nil {
                editor.generationBatchCoordinator.record(approvedSnapshot)
            }
        }
        if try authority.loadIfPresent(projectKey: batch.payload.projectKey, batchID: batch.id) != nil {
            let existing = try load(id: batch.id, home: home, authority: authority)
            guard existing.batch == batch else {
                throw GenerationRequestError.gate("This batch identity already belongs to another manifest.")
            }
            approvedSnapshot = existing
            return existing
        }
        try confirm?()
        for item in batch.payload.items { try item.package.persist(editor: editor) }
        try markDirty(editor: editor)
        let record = try authority.create(batch: batch, journal: snapshot.journal, home: home)
        let stored = Snapshot(record: record)
        approvedSnapshot = stored
        // The durable authority is the approval; a missing projection is rewritten by the next journal update.
        do {
            try scope.requireCurrent(editor: editor)
            try writeProjectProjection(record: record, home: home)
        } catch {
            Log.generation.error("approved batch \(batch.id) has no project projection yet: \(error.localizedDescription)")
        }
        return stored
    }

    static func update(_ expected: Snapshot, editor: EditorViewModel,
                       authority supplied: GenerationExecutionAuthorityStore? = nil,
                       addingSpendEvents: [GenerationSpendEvent] = [],
                       mutate: (inout GenerationBatchJournal) throws -> Void) throws -> Snapshot {
        guard let home = editor.workingRoot else {
            throw GenerationRequestError.storage("The generation batch project is no longer open.")
        }
        guard expected.authorityAvailable, let projectKey = editor.projectId,
              projectKey == expected.batch.payload.projectKey else {
            throw GenerationRequestError.gate("This project copy has batch history but no execution authority on this host.")
        }
        let authority = try supplied ?? .live()
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let workingCopyGeneration = editor.openWorkingCopyGeneration
        let current = try load(id: expected.batch.id, home: home, authority: authority)
        guard current == expected else {
            throw GenerationRequestError.gate("The generation batch advanced in another operation. Read its current state before continuing.")
        }
        var updatedJournal = current.journal
        try mutate(&updatedJournal)
        let candidate = Snapshot(batch: current.batch, journal: updatedJournal, authorityAvailable: true,
            authoritySpendEvents: current.authoritySpendEvents + addingSpendEvents,
            recoveredOutputs: current.recoveredOutputs)
        try candidate.validate()
        guard updatedJournal.approvedAt == current.journal.approvedAt,
              updatedJournal.startedAutomatically == current.journal.startedAutomatically,
              updatedJournal.pricingOverrideItemIDs == current.journal.pricingOverrideItemIDs,
              updatedJournal.revision >= current.journal.revision,
              updatedJournal.revision > current.journal.revision || !addingSpendEvents.isEmpty || candidate == current else {
            throw GenerationRequestError.gate("The generation batch cannot replace its approval or rewind execution.")
        }
        guard candidate != current else {
            // A result can arrive without changing the journal.
            if (try? scope.requireCurrent(editor: editor)) != nil,
               let shown = editor.generationBatchCoordinator.snapshots.first(where: { $0.batch.id == current.batch.id }),
               shown == current, shown.recoveredOutputs != current.recoveredOutputs {
                editor.generationBatchCoordinator.record(current)
            }
            return current
        }
        try scope.requireCurrent(editor: editor)
        try markDirty(editor: editor)
        let authorityRecord = try authority.load(projectKey: projectKey, batchID: expected.batch.id)
        guard Snapshot(record: authorityRecord, recoveredOutputs: current.recoveredOutputs) == current else {
            throw GenerationRequestError.gate("The generation execution authority advanced in another operation.")
        }
        let updatedRecord = try authority.update(expected: authorityRecord, journal: updatedJournal,
            adding: addingSpendEvents)
        let updated = Snapshot(record: updatedRecord, recoveredOutputs: current.recoveredOutputs)
        publish(updatedRecord, snapshot: updated, home: home, scope: scope, workingCopyGeneration: workingCopyGeneration, editor: editor)
        return updated
    }

    private static func publish(_ record: GenerationExecutionAuthorityStore.Record, snapshot: Snapshot, home: URL,
                                scope: GenerationProjectMutationScope, workingCopyGeneration: UUID?, editor: EditorViewModel) {
        do {
            try scope.requireCurrent(editor: editor)
            try writeProjectProjection(record: record, home: home)
        } catch {
            Log.generation.error("batch \(record.batch.id) changed without a project projection: \(error.localizedDescription)")
        }
        if editor.openWorkingCopyGeneration == workingCopyGeneration,
           editor.projectId == snapshot.batch.payload.projectKey,
           (try? scope.requireCurrent(editor: editor)) != nil {
            editor.generationBatchCoordinator.record(snapshot)
        }
    }

    /// The recorded state of one item, read without verifying the media of its batch.
    static func recordedState(of item: GenerationBatchAuthorization, editor: EditorViewModel) throws -> GenerationBatchJournal.State? {
        guard let projectKey = editor.projectId else {
            throw GenerationRequestError.storage("The batch project is closed.")
        }
        return try GenerationExecutionAuthorityStore.live().state(projectKey: projectKey, batchID: item.batchID)
            .journal.executions.first { $0.itemID == item.itemID }?.state
    }

    static func recordFailure(_ item: GenerationBatchAuthorization, detail: String,
                              refusal: GenerationBatchJournal.Refusal? = nil, editor: EditorViewModel) throws {
        guard let state = try recordedState(of: item, editor: editor), [.submitting, .running].contains(state) else { return }
        guard let home = editor.workingRoot, let projectKey = editor.projectId else {
            throw GenerationRequestError.storage("The batch project is closed.")
        }
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let workingCopyGeneration = editor.openWorkingCopyGeneration
        try markDirty(editor: editor)
        let record = try GenerationExecutionAuthorityStore.live().recordFailure(item, projectKey: projectKey, detail: detail,
            refusal: refusal)
        let delivered = editor.generationBatchCoordinator.snapshots.first { $0.batch.id == record.batch.id }?.recoveredOutputs ?? []
        publish(record, snapshot: Snapshot(record: record, recoveredOutputs: delivered), home: home, scope: scope,
            workingCopyGeneration: workingCopyGeneration, editor: editor)
    }

    static func updateExecution(_ expected: Snapshot, itemID: String, editor: EditorViewModel,
                                authority supplied: GenerationExecutionAuthorityStore? = nil,
                                mutate: (inout GenerationBatchJournal) throws -> Void) throws -> Snapshot {
        guard let home = editor.workingRoot else {
            throw GenerationRequestError.storage("The generation batch project is no longer open.")
        }
        let authority = try supplied ?? .live()
        let current = try load(id: expected.batch.id, home: home, authority: authority)
        guard current.batch == expected.batch, current.journal.approvedAt == expected.journal.approvedAt,
              let execution = expected.journal.executions.first(where: { $0.itemID == itemID }),
              current.journal.executions.first(where: { $0.itemID == itemID }) == execution else {
            throw GenerationRequestError.gate("This batch item advanced while its output was verified. Read its current execution before continuing.")
        }
        return try update(current, editor: editor, authority: authority) { journal in
            try mutate(&journal)
            guard journal.executions.filter({ $0.itemID != itemID }) == current.journal.executions.filter({ $0.itemID != itemID }) else {
                throw GenerationRequestError.gate("An item update cannot change another batch execution.")
            }
        }
    }

    static func recordSpendEvent(_ event: GenerationSpendEvent, authorization: GenerationBatchAuthorization,
                                 editor: EditorViewModel,
                                 authority supplied: GenerationExecutionAuthorityStore? = nil) throws {
        guard editor.projectId != nil else {
            throw GenerationRequestError.storage("The generation batch project is closed.")
        }
        let authority = try supplied ?? .live()
        try authority.recordSpendEvent(event, authorization: authorization)
    }

    static func reconcileRuntime(_ snapshots: [Snapshot], editor: EditorViewModel) throws {
        guard let home = editor.workingRoot else {
            throw GenerationRequestError.storage("The generation batch project is closed.")
        }
        var changedLog = false
        for event in snapshots.flatMap(\.authoritySpendEvents) {
            if let existing = editor.generationLog.spendEvents.first(where: { $0.id == event.id }) {
                guard existing == event else {
                    throw GenerationRequestError.storage("A project spend event conflicts with its execution authority.")
                }
            } else {
                editor.generationLog.spendEvents.append(event)
                changedLog = true
            }
        }
        if changedLog { editor.generationLog.stampVersion() }
        try GenerationBudgetGuard.validateLedger(log: editor.generationLog,
            generatedAssets: editor.mediaAssets)
        if changedLog { try editor.persistGenerationLog() }

        var changedMedia = false
        // Without this Mac's execution record, the project's own media list decides.
        for receipt in snapshots.filter(\.authorityAvailable).flatMap(\.recoveredOutputs) {
            guard case .project(let path) = receipt.asset.source else { continue }
            let url = try ProjectLocalFile.resolve(path, dataRoot: home)
            if let asset = editor.mediaAssets.first(where: { $0.id == receipt.asset.id }) {
                let current = asset.toManifestEntry(projectURL: home)
                guard current.generationInput?.spendTransactionId == receipt.transactionID,
                      current.generationInput?.generationPackageID == receipt.packageID else {
                    throw GenerationRequestError.storage("A project asset conflicts with a recovered generation output.")
                }
                asset.url = url
                asset.duration = receipt.asset.duration
                asset.sourceWidth = receipt.asset.sourceWidth
                asset.sourceHeight = receipt.asset.sourceHeight
                asset.sourceFPS = receipt.asset.sourceFPS
                asset.hasAudio = receipt.asset.hasAudio ?? false
                asset.pendingDownloadURL = nil
                asset.generationStatus = .none
            } else {
                let asset = MediaAsset(entry: receipt.asset, resolvedURL: url)
                asset.generationStatus = .none
                editor.mediaAssets.append(asset)
            }
            if let index = editor.mediaManifest.entries.firstIndex(where: { $0.id == receipt.asset.id }) {
                guard editor.mediaManifest.entries[index].generationInput?.spendTransactionId == receipt.transactionID else {
                    throw GenerationRequestError.storage("A project manifest entry conflicts with a recovered generation output.")
                }
                if editor.mediaManifest.entries[index] != receipt.asset {
                    editor.mediaManifest.entries[index] = receipt.asset
                    changedMedia = true
                }
            } else {
                editor.mediaManifest.entries.append(receipt.asset)
                changedMedia = true
            }
        }
        if changedMedia {
            guard let key = editor.openWorkingCopyKey else {
                throw GenerationRequestError.storage("Recovered generation output needs a live working copy.")
            }
            try ProjectWorkingCopy.markDirty(key: key)
            editor.onPipelineChanged?()
        }
    }

    /// Transactions a validated, project-local journal of this project's own batch proves finished.
    nonisolated static func completedTransactionIDs(home: URL) -> Set<String> {
        guard let projectKey = projectIdentity(home: home) else { return [] }
        let folder = home.appendingPathComponent("generation-batches", isDirectory: true)
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var completed: Set<String> = []
        for id in ids where !id.hasPrefix(".") {
            guard let snapshot = try? loadProjectIfPresent(id: id, home: home),
                  snapshot.batch.payload.projectKey == projectKey else { continue }
            for execution in snapshot.journal.executions where execution.state == .complete {
                if let transaction = execution.transactionID { completed.insert(transaction) }
            }
        }
        return completed
    }

    /// The refusals every batch journal of this project holds, whether or not the project's record could be written.
    /// `unreadable` counts the journals too damaged to tell.
    nonisolated static func refusals(home: URL) throws -> (refusals: [ProviderRefusalLog.Binding], unreadable: Int) {
        var refused: [String: Snapshot] = [:], readable: Set<String> = [], unreadable = 0
        if let projectKey = projectIdentity(home: home) {
            let host = try GenerationExecutionAuthorityStore.live().refusedRecords(projectKey: projectKey)
            for record in host.records { refused[record.batch.id] = Snapshot(record: record) }
            readable = host.readable
            unreadable = host.unreadable
        }
        let folder = try directory(home: home, create: false)
        if FileManager.default.fileExists(atPath: folder.path) {
            for id in try FileManager.default.contentsOfDirectory(atPath: folder.path) where !id.hasPrefix(".") && refused[id] == nil {
                let journal = folder.appendingPathComponent(id + "/journal.json")
                guard FileManager.default.fileExists(atPath: journal.path) else { continue }
                switch GenerationBatchJournal.mentionsRefusal(try Data(contentsOf: journal)) {
                case true?: refused[id] = try loadProjectIfPresent(id: id, home: home)
                case false?: break
                // This Mac's own record of the batch already tells.
                case nil: if !readable.contains(id) { unreadable += 1 }
                }
            }
        }
        let refusals = refused.values.flatMap { snapshot in
            snapshot.journal.executions.compactMap { execution -> ProviderRefusalLog.Binding? in
                guard execution.refusal == .refused,
                      let item = snapshot.batch.payload.items.first(where: { $0.id == execution.itemID }) else { return nil }
                return .init(scope: item.refusalScope, refusedAt: execution.refusedAt ?? snapshot.journal.approvedAt,
                    asset: item.purpose, transactionID: execution.transactionID)
            }
        }.sorted { $0.refusedAt < $1.refusedAt }
        return (refusals, unreadable)
    }

    /// Every transaction a validated project-local batch journal tracks; batch resume owns those runs.
    nonisolated static func batchTransactionIDs(home: URL) throws -> Set<String> {
        Set(try batchItemsByTransaction(home: home).keys)
    }

    /// The batch item each tracked transaction belongs to.
    nonisolated static func batchItemsByTransaction(home: URL) throws -> [String: GenerationBatchAuthorization] {
        let folder = home.appendingPathComponent("generation-batches", isDirectory: true)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) == nil else {
            throw GenerationRequestError.storage("The project generation batch history cannot be verified.")
        }
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        guard home.resolvingSymlinksInPath().appendingPathComponent("generation-batches").standardizedFileURL
                == folder.resolvingSymlinksInPath().standardizedFileURL else {
            throw GenerationRequestError.storage("The project generation batch history cannot be verified.")
        }
        let ids = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var items: [String: GenerationBatchAuthorization] = [:]
        for id in ids where !id.hasPrefix(".") {
            guard let snapshot = try loadProjectIfPresent(id: id, home: home),
                  snapshot.batch.payload.projectKey == projectIdentity(home: home) else {
                throw GenerationRequestError.storage("The project generation batch history is incomplete or belongs to another project.")
            }
            for execution in snapshot.journal.executions {
                guard let transaction = execution.transactionID else { continue }
                guard items[transaction] == nil else {
                    throw GenerationRequestError.storage("A generation transaction belongs to more than one recorded batch item.")
                }
                items[transaction] = GenerationBatchAuthorization(batchID: snapshot.batch.id, itemID: execution.itemID)
            }
        }
        return items
    }

    struct ReconciliationOwnership: Sendable {
        let projectKey: String
        let items: [String: GenerationBatchAuthorization]
        let projectedItems: [String: GenerationBatchAuthorization]

        nonisolated subscript(_ transaction: String) -> GenerationBatchAuthorization? { items[transaction] }

        nonisolated func permitsLateBill(_ transaction: String) -> Bool {
            items[transaction] == nil || projectedItems[transaction] == items[transaction]
        }
    }

    nonisolated static func reconciliationOwnership(home: URL,
        authority supplied: GenerationExecutionAuthorityStore? = nil) throws -> ReconciliationOwnership {
        let projected = try batchItemsByTransaction(home: home)
        guard let projectKey = projectIdentity(home: home) else {
            throw GenerationRequestError.storage("The generation history has no verified project identity.")
        }
        let authority = try supplied ?? .live()
        var items = projected
        for record in try authority.all(projectKey: projectKey) {
            for execution in record.journal.executions {
                guard let transaction = execution.transactionID else { continue }
                let item = GenerationBatchAuthorization(batchID: record.batch.id, itemID: execution.itemID)
                guard items[transaction] == nil || items[transaction] == item else {
                    throw GenerationRequestError.storage("The project and host disagree about a generation transaction's batch.")
                }
                items[transaction] = item
            }
            guard record.spendEvents.allSatisfy({ items[$0.transactionId]?.batchID == record.batch.id }) else {
                throw GenerationRequestError.storage("The host generation history has an unassigned batch transaction.")
            }
        }
        return ReconciliationOwnership(projectKey: projectKey, items: items, projectedItems: projected)
    }

    nonisolated private static func loadProjectIfPresent(id: String, home: URL) throws -> Snapshot? {
        let path = try relativePath(id: id)
        let manifestURL = home.appendingPathComponent(path + "/manifest.json")
        let journalURL = home.appendingPathComponent(path + "/journal.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              FileManager.default.fileExists(atPath: journalURL.path) else { return nil }
        let manifestBytes = try Data(contentsOf: ProjectLocalFile.resolve(path + "/manifest.json", dataRoot: home))
        let journalBytes = try Data(contentsOf: ProjectLocalFile.resolve(path + "/journal.json", dataRoot: home))
        let batch = try JSONDecoder().decode(GenerationBatch.self, from: manifestBytes)
        let journal = try JSONDecoder().decode(GenerationBatchJournal.self, from: journalBytes)
        let snapshot = Snapshot(batch: batch, journal: journal)
        try snapshot.validate()
        guard batch.id == id, try GenerationPackageV1.canonicalData(batch) == manifestBytes,
              try GenerationPackageV1.canonicalData(journal) == journalBytes else {
            throw GenerationRequestError.storage("The generation batch has changed or incomplete recorded bytes.")
        }
        return snapshot
    }

    private static func writeProjectProjection(record: GenerationExecutionAuthorityStore.Record, home: URL) throws {
        let folder = try directory(home: home, create: true)
        let destination = folder.appendingPathComponent(record.batch.id, isDirectory: true)
        let manifest = try GenerationPackageV1.canonicalData(record.batch)
        if FileManager.default.fileExists(atPath: destination.path) {
            let existing = try Data(contentsOf: ProjectLocalFile.resolve(
                try relativePath(id: record.batch.id) + "/manifest.json", dataRoot: home))
            guard existing == manifest else {
                throw GenerationRequestError.storage("The project batch manifest conflicts with its execution authority.")
            }
        } else {
            let staging = folder.appendingPathComponent(".\(record.batch.id)-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            try manifest.write(to: staging.appendingPathComponent("manifest.json"), options: .withoutOverwriting)
            try GenerationPackageV1.canonicalData(record.journal)
                .write(to: staging.appendingPathComponent("journal.json"), options: .withoutOverwriting)
            try FileManager.default.moveItem(at: staging, to: destination)
            return
        }
        try GenerationPackageV1.canonicalData(record.journal)
            .write(to: destination.appendingPathComponent("journal.json"), options: .atomic)
    }

    nonisolated private static func projectIdentity(home: URL) -> String? {
        if let identity = ProjectIdentity.existingUUID(for: home) { return identity }
        let name = home.lastPathComponent
        guard name.hasPrefix("p-") else { return nil }
        let identity = String(name.dropFirst(2))
        return UUID(uuidString: identity) == nil ? nil : identity
    }

    private static func markDirty(editor: EditorViewModel) throws {
        guard let key = editor.openWorkingCopyKey else {
            throw GenerationRequestError.storage("The generation batch has no recoverable working copy.")
        }
        try ProjectWorkingCopy.markDirty(key: key)
    }

    nonisolated private static func relativePath(id: String) throws -> String {
        guard id.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw GenerationRequestError.storage("Invalid generation batch identity.")
        }
        return "generation-batches/\(id)"
    }

    nonisolated private static func directory(home: URL, create: Bool) throws -> URL {
        if create {
            do { return try ProjectLocalFile.ensureDirectory("generation-batches", dataRoot: home) }
            catch { throw GenerationRequestError.storage("Generation batch storage is not a safe project-local directory.") }
        }
        return home.appendingPathComponent("generation-batches", isDirectory: true)
    }
}
