import Foundation
import NexGenEngine

extension GenerationBatchStore.Snapshot {
    /// Why a queued item stays unsent: a refusal newer than this batch's approval binds its shot, asset or request.
    func refusalHold(itemID: String, home: URL) throws -> String? {
        guard let item = batch.payload.items.first(where: { $0.id == itemID }) else { return nil }
        if let refused = batch.refusedItem(holding: itemID, journal: journal) { return ProviderRefusalLog.holdReason(refused.purpose) }
        let refusal = try ProviderRefusalLog.refusal(binding: item.refusalScope, approvedAt: journal.approvedAt, home: home)
        return refusal.map { ProviderRefusalLog.holdReason($0.asset) }
    }
}

struct GenerationBatchAuthorization: Sendable, Equatable {
    let batchID: String
    let itemID: String

    /// Confirms the approved Bible away from the main actor. Pass the result to the check that follows in the same step.
    @MainActor
    func confirmedBible(editor: EditorViewModel) async throws -> ApprovedBibleCheck? {
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        return try await editor.pipelineAgentHarness.prepareApprovedBible(tool: .generateImage, dataRoot: root,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
    }

    @MainActor
    func requireQueued(package: GenerationPackageV1, editor: EditorViewModel, bible: ApprovedBibleCheck? = nil) throws {
        let snapshot = try current(package: package, editor: editor, bible: bible)
        guard snapshot.journal.executions.first(where: { $0.itemID == itemID })?.state == .queued else {
            throw GenerationRequestError.gate("This batch item already has an execution. Join its recorded job instead of generating again.")
        }
    }

    @MainActor
    func pricingOverride(package: GenerationPackageV1, editor: EditorViewModel) throws -> Bool {
        let snapshot = try approvedSnapshot(package: package, editor: editor)
        guard snapshot.authorityAvailable,
              snapshot.journal.executions.first(where: { $0.itemID == itemID })?.state == .queued else {
            throw GenerationRequestError.gate("This batch item has no unused approval on this Mac.")
        }
        return snapshot.journal.pricingOverrideItemIDs?.contains(itemID) == true
    }

    @MainActor
    func consume(authorization: GenerationAuthorization, editor: EditorViewModel, bible: ApprovedBibleCheck? = nil) throws {
        guard let package = authorization.generationPackage, let transactionID = authorization.transactionId,
              authorization.target == package.payload.target else {
            throw GenerationRequestError.gate("A batch submission needs its exact package and spend reservation.")
        }
        try authorization.projectMutationScope?.requireCurrent(editor: editor)
        let snapshot = try current(package: package, editor: editor, bible: bible)
        if let home = editor.workingRoot, let reason = try snapshot.refusalHold(itemID: itemID, home: home) {
            throw GenerationRequestError.gate(reason)
        }
        if let ceiling = package.payload.estimate {
            if let quote = authorization.estimate, quote.eurAmount > ceiling.eurAmount {
                throw GenerationRequestError.gate("The batch submission exceeds its reviewed price.")
            }
        } else {
            guard snapshot.journal.pricingOverrideItemIDs?.contains(itemID) == true else {
                throw GenerationRequestError.gate("This batch item has no explicit unknown-price approval.")
            }
        }
        let events = editor.generationLog.spendEvents.filter { $0.transactionId == transactionID }
        guard events.count == 1, let reservation = events.first, reservation.kind == .reserved,
              reservation.model == authorization.target.modelId, reservation.provider == authorization.target.provider,
              reservation.transport == authorization.target.transport, reservation.endpoint == authorization.target.endpoint,
              reservation.money == authorization.estimate else {
            throw GenerationRequestError.gate("The batch item's central spend reservation is missing or already consumed.")
        }
        let placeholders = editor.mediaAssets.filter {
            $0.generationInput?.spendTransactionId == transactionID && $0.generationInput?.generationPackageID == package.id
        }.map { $0.toManifestEntry(projectURL: editor.workingRoot) }
        guard placeholders.count == package.payload.outputCount else {
            throw GenerationRequestError.gate("The batch's output destinations were not recorded before submission.")
        }
        _ = try GenerationBatchStore.update(snapshot, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: itemID, packageID: package.id, transactionID: transactionID,
                placeholders: placeholders, batch: snapshot.batch)
        }
    }

    @MainActor
    func recordProviderRequest(transactionID: String, requestID: String, resumable: Bool, jobIDs: [String] = [],
                               editor: EditorViewModel) throws {
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("The batch project is closed.") }
        let snapshot = try GenerationBatchStore.load(id: batchID, home: home)
        _ = try GenerationBatchStore.update(snapshot, editor: editor) {
            try $0.recordProviderRequest(itemID: itemID, transactionID: transactionID, requestID: requestID, resumable: resumable,
                jobIDs: jobIDs)
        }
    }

    /// Kept in the journal, so a job with fewer results than ordered can still be closed after a restart.
    @MainActor
    func recordUndelivered(_ assetIDs: [String], editor: EditorViewModel) throws {
        guard let home = editor.workingRoot, let projectKey = editor.projectId else {
            throw GenerationRequestError.storage("The batch project is closed.")
        }
        let recorded = try GenerationExecutionAuthorityStore.live().state(projectKey: projectKey, batchID: batchID)
            .journal.executions.first { $0.itemID == itemID }?.undeliveredAssetIDs
        guard (recorded ?? []) != assetIDs else { return }
        _ = try GenerationBatchStore.update(GenerationBatchStore.load(id: batchID, home: home), editor: editor) {
            try $0.recordUndelivered(itemID: itemID, assetIDs: assetIDs)
        }
    }

    /// The provider ended this job without a result.
    @MainActor
    func recordFailure(detail: String, refused: Bool = false, editor: EditorViewModel) throws {
        let blank = detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        try GenerationBatchStore.recordFailure(self,
            detail: blank ? "The provider ended this job without a result." : detail,
            refusal: refused ? .refused : nil, editor: editor)
    }

    @MainActor
    func settle(editor: EditorViewModel) async throws {
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("The batch project is closed.") }
        guard let state = try GenerationBatchStore.recordedState(of: self, editor: editor),
              [.submitting, .running, .blocked].contains(state) else { return }
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let snapshot = try GenerationBatchStore.load(id: batchID, home: home)
        guard let execution = snapshot.journal.executions.first(where: { $0.itemID == itemID }),
              [.submitting, .running, .blocked].contains(execution.state) else { return }
        let item = snapshot.batch.payload.items.first { $0.id == itemID }!
        let assets = editor.mediaAssets.filter {
            execution.transactionID != nil && $0.generationInput?.spendTransactionId == execution.transactionID
                && $0.generationInput?.generationPackageID == item.package.id
        }
        let ready = assets.filter {
            if case .none = $0.generationStatus { return FileManager.default.fileExists(atPath: $0.url.path) }
            return false
        }
        let readyIDs = ready.map(\.id)
        let undelivered = Set(execution.undeliveredAssetIDs ?? []).subtracting(readyIDs).count
        let receipts = try await Task.detached(priority: .utility) {
            try readyIDs.compactMap { try GenerationBatchOutput.load(authorization: self, assetID: $0, home: home) }
        }.value
        try scope.requireCurrent(editor: editor)
        for receipt in receipts {
            guard let asset = editor.mediaAssets.first(where: { $0.id == receipt.asset.id }),
                  asset.generationStatus == .none,
                  asset.toManifestEntry(projectURL: home).source == receipt.asset.source,
                  asset.generationInput?.spendTransactionId == execution.transactionID,
                  asset.generationInput.map(GenerationPackageV1.normalized) == item.package.payload.generationInput else {
                throw GenerationRequestError.storage("A completed batch output changed while its receipt was verified.")
            }
        }
        let refused = execution.transactionID.map { editor.generationService.refusedTransactions.contains($0) } ?? false
        // The provider may still run and bill the other jobs of a partly refused request.
        let isOpen = execution.transactionID.map { GenerationService.isOpen($0, in: editor.generationLog) } ?? false
        let updated = try GenerationBatchStore.updateExecution(snapshot, itemID: itemID, editor: editor) { journal in
            if [.running, .blocked].contains(execution.state), !ready.isEmpty,
               ready.count + undelivered == item.package.payload.outputCount,
               Set(receipts.map(\.asset.id)) == Set(readyIDs) {
                try journal.finish(itemID: itemID, outputAssetIDs: ready.map(\.id), batch: snapshot.batch)
            } else if execution.state != .blocked {
                let failedDownloads = assets.filter(\.hasFailedDownload)
                let failure = (failedDownloads.isEmpty ? assets : failedDownloads).compactMap { asset -> String? in
                    if case .failed(let message) = asset.generationStatus {
                        return asset.hasFailedDownload ? "The result exists; only its download failed: \(message)" : message
                    }
                    return nil
                }.first
                // Only a refused job whose end is confirmed is over; one whose end is open stays blocked.
                try journal.stop(itemID: itemID, state: refused && !isOpen ? .failed : .blocked,
                    detail: failure ?? "The provider job has not produced every requested output. Reconcile the recorded request before retrying.",
                    refusal: refused ? .refused : nil)
            }
        }
        if GenerationBatchCoordinator.completedItemIDs(updated.journal).contains(itemID) {
            editor.agentService.completeGenerationBatchItem(itemID, batchID: batchID)
        }
    }

    @MainActor
    private func approvedSnapshot(package: GenerationPackageV1, editor: EditorViewModel) throws -> GenerationBatchStore.Snapshot {
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("The batch project is closed.") }
        let snapshot = try GenerationBatchStore.load(id: batchID, home: home)
        guard snapshot.authorityAvailable, snapshot.batch.payload.projectKey == editor.projectId,
              snapshot.batch.payload.items.first(where: { $0.id == itemID })?.package == package else {
            throw GenerationRequestError.gate("The generation request is not part of this project's approved batch.")
        }
        return snapshot
    }

    @MainActor
    private func current(package: GenerationPackageV1, editor: EditorViewModel, bible: ApprovedBibleCheck?) throws -> GenerationBatchStore.Snapshot {
        let snapshot = try approvedSnapshot(package: package, editor: editor)
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("The batch project is closed.") }
        let option = SpendOption(modelId: package.payload.target.modelId, modelName: package.payload.target.modelId,
            target: package.payload.target, requiresCatalogAvailability: true)
        guard try option.isAvailable(activation: editor.generationBatchCoordinator.providerActivation(),
                                 catalog: editor.generationBatchCoordinator.modelCatalog, in: editor) else {
            throw GenerationRequestError.gate("The approved provider and model are unavailable. This item cannot switch routes automatically.")
        }
        if let root = DataRootResolver.dataRoot(of: home) {
            let tool: ToolName
            switch package.payload.operation == "upscale" ? "upscale" : package.payload.modality {
            case "upscale": tool = .upscaleMedia
            case "image": tool = .generateImage
            case "video": tool = .generateVideo
            case "audio": tool = .generateAudio
            default: throw GenerationRequestError.gate("The approved batch operation is not supported by this phase.")
            }
            let phase = try editor.pipelineAgentHarness.guardCurrentPhaseWork(
                tool: tool, dataRoot: root, declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract, confirmed: bible)
            guard phase == snapshot.batch.payload.phase else {
                throw GenerationRequestError.gate("The pipeline phase changed after batch approval.")
            }
        } else if snapshot.batch.payload.phase != nil {
            throw GenerationRequestError.gate("The approved batch's pipeline is no longer available.")
        }
        return snapshot
    }
}
