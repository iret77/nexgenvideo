import Foundation
import NexGenEngine

extension ToolExecutor {
    func getGenerationBatches(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        guard let home = editor.workingRoot else { throw ToolError("Open a project to read its generation batches.") }
        if let id = args["batchID"] as? String {
            if let pending = editor.generationBatchCoordinator.pending, pending.id == id {
                return .ok(String(decoding: try GenerationPackageV1.canonicalData(pending), as: UTF8.self))
            }
            let snapshot = try await Task.detached(priority: .utility) { try GenerationBatchStore.load(id: id, home: home) }.value
            guard editor.workingRoot == home else { throw ToolError("The project changed while reading batch status.") }
            let batch = BatchWithPause(snapshot: snapshot, paused: BatchPause(batchID: id, editor: editor))
            return .ok(String(decoding: try GenerationPackageV1.canonicalData(batch), as: UTF8.self))
        }
        struct Summary: Encodable {
            struct Item: Encodable {
                let id: String
                let purpose: String
                let packageID: String
                let state: String
                let outputAssetIDs: [String]
                let detail: String?
                var providerRefusal: String? = nil
            }
            let id: String
            let approved: Bool
            let executionAuthorized: Bool
            var paused: BatchPause? = nil
            let items: [Item]
        }
        let snapshots = try await Task.detached(priority: .utility) { try GenerationBatchStore.all(home: home) }.value
        guard editor.workingRoot == home else { throw ToolError("The project changed while reading batch status.") }
        var values = snapshots.map { snapshot in
            Summary(id: snapshot.batch.id, approved: true, executionAuthorized: snapshot.authorityAvailable,
                paused: BatchPause(batchID: snapshot.batch.id, editor: editor), items: snapshot.batch.payload.items.map { item in
                let execution = snapshot.journal.executions.first(where: { $0.itemID == item.id })!
                return .init(id: item.id, purpose: item.purpose, packageID: item.package.id,
                    state: execution.state.rawValue, outputAssetIDs: execution.outputAssetIDs, detail: execution.detail,
                    providerRefusal: execution.refusal?.rawValue)
            })
        }
        if let pending = editor.generationBatchCoordinator.pending {
            values.append(Summary(id: pending.id, approved: false, executionAuthorized: false, items: pending.payload.items.map {
                .init(id: $0.id, purpose: $0.purpose, packageID: $0.package.id, state: "awaiting_approval", outputAssetIDs: [], detail: nil)
            }))
        }
        return .ok(String(decoding: try GenerationPackageV1.canonicalData(values), as: UTF8.self))
    }

    /// A pause is no execution state: its items stay queued in the journal.
    private struct BatchPause: Encodable {
        let reason: String
        let detail: String
        let canContinue: Bool
        let instruction: String

        @MainActor
        init?(batchID: String, editor: EditorViewModel) {
            guard let pause = editor.generationBatchCoordinator.pausedBatches[batchID],
                  let note = editor.agentService.pausedBatchNote(batchID) else { return nil }
            reason = pause.reason.rawValue
            detail = pause.detail
            canContinue = !pause.needsNewRequests
            instruction = note
        }
    }

    /// The recorded snapshot with its keys unchanged, plus the pause when there is one.
    private struct BatchWithPause: Encodable {
        let snapshot: GenerationBatchStore.Snapshot
        let paused: BatchPause?

        private enum CodingKeys: String, CodingKey { case paused }

        func encode(to encoder: any Encoder) throws {
            try snapshot.encode(to: encoder)
            guard let paused else { return }
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(paused, forKey: .paused)
        }
    }

    /// A batch sends its requests without waiting for an accepted result, so it takes only sketches that continue none of the others.
    static func requireIndependentSketches(_ selections: [PipelineStoryboardSketchGeneration.CompileSelection]) throws {
        let moments = Set(selections.map(\.momentID))
        let dependent = selections.filter { !moments.isDisjoint(with: $0.predecessorMomentIDs ?? []) }.map(\.momentID)
        guard dependent.isEmpty else {
            throw ToolError("These Storyboard moments continue another sketch in the same batch: \(dependent.joined(separator: ", ")). "
                + "Generate, inspect and assign the earlier sketch first, then compile and send them. Nothing was prepared.")
        }
    }

    static func batchItemTitle(_ raw: Any?) throws -> String? {
        guard let raw else { return nil }
        let title = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (1...GenerationBatch.Item.titleMaxLength).contains(title.count),
              title.rangeOfCharacter(from: .newlines) == nil else {
            throw ToolError("A batch item title needs one line of 1–32 characters.")
        }
        return title
    }

    func prepareGenerationBatch(_ editor: EditorViewModel, _ args: [String: Any], origin: ToolCallOrigin) async throws -> ToolResult {
        guard let rawID = args["requestID"] as? String, let nonce = UUID(uuidString: rawID),
              let entries = args["items"] as? [[String: Any]], !entries.isEmpty, entries.count <= 50,
              let home = editor.workingRoot, let projectKey = editor.projectId else {
            throw ToolError("A batch needs a saved project, a stable UUID requestID and 1–50 described generation requests.")
        }
        let requestBytes = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys, .withoutEscapingSlashes])
        let requestHash = FileDigest.sha256(of: requestBytes)
        let recorded = try await Task.detached(priority: .utility) {
            try GenerationBatchStore.all(home: home).first(where: { $0.batch.payload.nonce == nonce })
        }.value
        guard editor.workingRoot == home else { throw ToolError("The project changed while preparing the batch.") }
        if let recorded {
            guard recorded.batch.payload.requestSHA256 == requestHash else { throw ToolError("This requestID already describes another batch. Prepare changed work with a new requestID.") }
            return .ok("This batch was already approved: \(recorded.batch.id). Read get_generation_batches; do not submit it again.")
        }
        if let pending = editor.generationBatchCoordinator.pending {
            guard pending.payload.nonce == nonce, pending.payload.requestSHA256 == requestHash else {
                throw ToolError("A generation batch is already waiting for review. Wait for that decision before preparing another manifest.")
            }
            return .ok("Batch \(pending.id) is still waiting for the native review decision. No generation was submitted.")
        }
        guard editor.agentService.pendingSpendApproval == nil, editor.agentService.pendingDialog == nil,
              !editor.agentService.spendApprovalIsRunning else {
            throw ToolError("Finish the current native decision or generation before preparing a batch.")
        }
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let collector = GenerationBatchPreparation()
        collector.bible = try await confirmBible(editor)
        defer { collector.bible = nil }
        try scope.requireCurrent(editor: editor)
        let sketchRequests = entries.compactMap { entry -> [String: Any]? in
            guard entry["tool"] as? String == ToolName.generateImage.rawValue,
                  let request = entry["request"] as? [String: Any], request.string("storyboardCompileReceipt") != nil else { return nil }
            return request
        }
        if !sketchRequests.isEmpty {
            let sketchPhase = try GenerationBatchPreparation.$current.withValue(collector) { try imageRequestPhase(editor: editor) }
            try Self.requireIndependentSketches(sketchRequests.compactMap {
                try storyboardSketchRequest($0, phase: sketchPhase, editor: editor)?.selection
            })
        }
        try await awaitOfferedModels(entries.compactMap { entry -> (ToolName, String?)? in
            guard let tool = (entry["tool"] as? String).flatMap({ ToolName(rawValue: $0) }) else { return nil }
            return (tool, (entry["request"] as? [String: Any])?.string("model"))
        })
        let imageRequests = entries.compactMap { entry in
            entry["tool"] as? String == ToolName.generateImage.rawValue ? entry["request"] as? [String: Any] ?? [:] : nil
        }
        var storyRequests = try await GenerationBatchPreparation.$current.withValue(collector) {
            try await checkStoryRequests(imageRequests, editor: editor)
        }
        var items: [GenerationBatch.Item] = []
        var recoveries: [String: GenerationBatchRecovery] = [:]
        var phase: String?
        // Each entry is its own job, so a one-time model choice goes to the first matching entry only.
        var oneTimeJobs: [String: UUID] = [:]
        var storyRecords: [String: StoryImageRequestV1] = [:]
        do {
            try await GenerationBatchPreparation.$current.withValue(collector) {
                for entry in entries {
                    let story = entry["tool"] as? String == ToolName.generateImage.rawValue ? storyRequests.removeFirst() : nil
                    guard let toolName = entry["tool"] as? String, let tool = ToolName(rawValue: toolName),
                          [.generateImage, .generateVideo].contains(tool),
                          let purpose = (entry["request"] as? [String: Any])?.string("expected") ?? entry["purpose"] as? String,
                          !purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, purpose.count <= 160,
                          let rawRequest = entry["request"] as? [String: Any] else { throw ToolError("A batch item is incomplete.") }
                    if let root = DataRootResolver.dataRoot(of: home) {
                        let actualPhase = try currentPhaseIfEnforced(tool: tool, editor: editor, dataRoot: root)
                        if !items.isEmpty, actualPhase != phase { throw ToolError("One generation batch cannot cross pipeline phases.") }
                        phase = actualPhase
                        if items.isEmpty, let open = editor.generationBatchCoordinator.pausedBatch(phase: actualPhase, projectID: projectKey) {
                            throw ToolError(editor.agentService.pausedBatchNote(open.snapshot.batch.id)
                                ?? "An approved generation batch of this phase waits for the user's decision.")
                        }
                    }
                    collector.story = story
                    let request = try expandingIdPrefixes(in: rawRequest, editor: editor)
                    let count = collector.entries.count
                    let itemID = UUID().uuidString
                    let entryJob = OneTimeModelJob()
                    oneTimeJobs[itemID] = entryJob.id
                    _ = try await OneTimeModelJob.$current.withValue(entryJob) {
                        try await generate(editor, request, type: tool == .generateImage ? .image : .video, origin: origin)
                    }
                    guard collector.entries.count == count + 1, let prepared = collector.entries.last else {
                        throw ToolError("The batch item did not produce exactly one prepared request.")
                    }
                    try scope.requireCurrent(editor: editor)
                    let item = GenerationBatch.Item(id: itemID, purpose: purpose, package: prepared.package,
                        sheetSubject: story.flatMap { GenerationSheetSubject($0) }, title: try Self.batchItemTitle(entry["title"]))
                    guard !item.needsTitle else {
                        throw ToolError("Give this request a title of 1–32 characters that names its result: \(purpose)")
                    }
                    items.append(item)
                    if let story { storyRecords[itemID] = story }
                    recoveries[itemID] = prepared.recovery
                }
            }
            collector.bible = nil
            _ = try await confirmBible(editor)
            try scope.requireCurrent(editor: editor)
            let batch = try GenerationBatch(payload: .init(nonce: nonce, projectKey: projectKey, phase: phase,
                items: items, requestSHA256: requestHash))
            if let root = DataRootResolver.dataRoot(of: home) {
                for (id, record) in storyRecords { try StoryEvidenceStore.save(record, id: id, dataRoot: root) }
            }
            editor.agentPanelVisible = true
            let presented = try editor.agentService.presentGenerationBatch(
                batch,
                recoveries: recoveries,
                origin: origin,
                editor: editor
            )
            editor.agentService.holdOneTimeModelJobs(oneTimeJobs, forBatch: batch.id)
            return presented.adding(readingTasks: collector.readingTasks)
        } catch {
            // Preparation aborted: no entry ran, so every reserved one-time choice stays for the retry.
            for job in oneTimeJobs.values { editor.agentService.finishOneTimeModelJob(job, succeeded: false) }
            throw error
        }
    }
}
