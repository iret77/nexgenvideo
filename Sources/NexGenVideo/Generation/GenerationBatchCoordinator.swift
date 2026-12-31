import Foundation
import Observation
import NexGenEngine

@MainActor
final class GenerationBatchRecovery {
    let options: [SpendOption]
    let requiresConfirmation: Bool
    private let pipelineScope: SpendPipelineScope?
    private let prepareOperation: @MainActor (EditorViewModel, SpendOption) async throws -> GenerationPackageV1

    init(
        options: [SpendOption],
        pipelineScope: SpendPipelineScope? = nil,
        requiresConfirmation: Bool = false,
        prepare: @escaping @MainActor (EditorViewModel, SpendOption) async throws -> GenerationPackageV1
    ) {
        self.options = options
        self.pipelineScope = pipelineScope
        self.requiresConfirmation = requiresConfirmation
        prepareOperation = prepare
    }

    func prepare(editor: EditorViewModel, option: SpendOption) async throws -> GenerationPackageV1 {
        guard let selected = options.first(where: { $0.id == option.id }),
              selected.target == option.target,
              try selected.isAvailable(activation: .current(), in: editor) else {
            throw GenerationRequestError.gate("The selected generation route is no longer available.")
        }
        if let pipelineScope {
            try await editor.pipelineAgentHarness.prepareApprovedBible(tool: pipelineScope.tool, dataRoot: pipelineScope.dataRoot,
                declaredBinding: pipelineScope.declaredBinding, declaredProductionContract: pipelineScope.declaredProductionContract)
        }
        let lease = try pipelineScope?.acquireMutation(
            editor: editor,
            label: "Prepare generation batch route"
        )
        defer {
            if let lease {
                lease.coordinator.endMutation(projectRoot: lease.dataRoot, id: lease.id)
            }
        }
        return try await prepareOperation(editor, selected)
    }
}

@MainActor
final class GenerationBatchPreparation {
    @TaskLocal static var current: GenerationBatchPreparation?
    var entries: [(package: GenerationPackageV1, recovery: GenerationBatchRecovery)] = []
    /// What the entry being prepared must show.
    var story: StoryImageRequestV1?
    /// Confirmed for this preparation only; the batch confirms it again before the user reviews it.
    var bible: ApprovedBibleCheck?
    /// Open checks on the raw prompts among the entries.
    var readingTasks: [String] = []
}

@MainActor
@Observable
final class GenerationBatchCoordinator {
    var pending: GenerationBatch?
    private(set) var snapshots: [GenerationBatchStore.Snapshot] = []
    private(set) var error: String? {
        didSet {
            activityErrorBatchID = nil
            if oldValue != error { acknowledgedActivityError = nil }
        }
    }
    /// What every batch of the project is judged against, shared by all views of its batches.
    @ObservationIgnored let projectState = GenerationBatchFacts.ProjectStateCache()
    private(set) var approving = false
    /// Set while a batch is approved under the user's phase approval, so the dock shows no card.
    private(set) var autoApprovingPhase: String?
    @ObservationIgnored private var jobs: [String: Task<Void, Never>] = [:]
    /// Tests compare approval records without starting provider work.
    @ObservationIgnored var startsApprovedBatches = true
    @ObservationIgnored var outdatedCheck: @MainActor (Error, GenerationPackageV1, EditorViewModel) async -> Bool = {
        await GenerationBatchCoordinator.isOutdated($0, package: $1, editor: $2)
    }
    @ObservationIgnored private var readID = UUID()
    @ObservationIgnored private var recoveries: [String: GenerationBatchRecovery] = [:]
    private(set) var recoveringItemIDs: Set<String> = []
    private(set) var activeBatchID: String?
    private(set) var lastProgressAt: [String: Date] = [:]
    private(set) var providerConfirmedAt: [String: Date] = [:]
    private(set) var preflightIssue: String?
    private(set) var preflighting = false
    @ObservationIgnored private var preflightID = UUID()
    private var preflightApprovedBatchID: String?
    @ObservationIgnored var catalogReadiness: @MainActor () async -> Void = {
        _ = await ModelAvailabilityGate.shared.waitUntilUsable { !CatalogDiscovery.progress().awaitsFirstCatalog(in: .shared) }
    }
    @ObservationIgnored var quoteLoader: GenerationBudgetGuard.QuoteLoader = LiveGenerationPricing.quote
    @ObservationIgnored var providerActivation: @MainActor () -> ProviderActivation = { .current() }
    @ObservationIgnored var modelCatalog: ModelCatalog = .shared
    private(set) var pausedBatches: [String: Pause] = [:]
    @ObservationIgnored private var continuationAfterCancellation: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var executionLifetimes: [String: GenerationBatchExecutionLifetime] = [:]
    @ObservationIgnored private var closeDrain: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var restorationReads: [UUID: Task<Void, Never>] = [:]
    private struct PreparationTask {
        let lifetime: GenerationBatchExecutionLifetime
        let task: Task<Void, Never>
    }
    @ObservationIgnored private var preparationTasks: [UUID: PreparationTask] = [:]
    @ObservationIgnored private var preventingNewWork = false

    var hasCloseWork: Bool { !jobs.isEmpty || !restorationReads.isEmpty || !preparationTasks.isEmpty || continuationAfterCancellation != nil || closeDrain != nil }

    struct Pause: Equatable {
        let id = UUID()
        enum Reason: String { case hostBusy, requestRefused, unsent }
        let reason: Reason
        let detail: String
        /// The project no longer matches the approved requests, so sending them again cannot succeed.
        var needsNewRequests = false

        /// The recorded reason as a full sentence.
        var reasonSentence: String {
            guard reason == .requestRefused else { return explanation }
            let text = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.last.map { ".!?".contains($0) } == true ? text : text + "."
        }

        /// What happened and what the user can do about it.
        var explanation: String {
            switch reason {
            case .hostBusy:
                return String(localized: "Another production step was using the project. Continue when it has finished.")
            case .unsent:
                return String(localized: "These approved requests were not sent before the project was closed. Continue to send them, or cancel them.")
            case .requestRefused where needsNewRequests:
                return String(localized: "The project changed after you approved these requests, so they can no longer be sent. Prepare them again. Finished results are kept.")
            case .requestRefused:
                return String(localized: "The next request could not be sent: \(reasonSentence) Resolve this and continue, or cancel the remaining requests.")
            }
        }
    }

    struct PausedBatch {
        let snapshot: GenerationBatchStore.Snapshot
        let pause: Pause
    }

    /// The newest batch of a phase whose approved requests wait for the user.
    func pausedBatch(phase: String?, projectID: String?) -> PausedBatch? {
        for snapshot in snapshots.reversed() where snapshot.batch.payload.projectKey == projectID && snapshot.batch.payload.phase == phase
            && snapshot.journal.executions.contains(where: { $0.state == .queued }) {
            if let pause = pausedBatches[snapshot.batch.id] { return PausedBatch(snapshot: snapshot, pause: pause) }
        }
        return nil
    }

    /// Whether a phase already has generated results, with or without its document.
    func hasResults(phase: String, projectID: String?) -> Bool {
        snapshots.contains { snapshot in
            snapshot.batch.payload.projectKey == projectID && snapshot.batch.payload.phase == phase
                && snapshot.journal.executions.contains { $0.state == .complete }
        }
    }

    /// Paused and blocked batches as open problems, newest first. A dismissed alert ends a blocked one, a pause stays until it is decided.
    func openProblems(projectID: String?) -> [DiagnosticsProjection.Problem] {
        let noticed = Set(activityNotices(projectID: projectID).map(\.batchID))
        return snapshots.reversed().filter { $0.batch.payload.projectKey == projectID }.compactMap { snapshot in
            let blocked = noticed.contains(snapshot.batch.id)
                ? snapshot.journal.executions.filter { $0.state == .blocked }.compactMap(\.detail) : []
            let details = [pausedBatches[snapshot.batch.id]?.explanation].compactMap { $0 } + Set(blocked).sorted()
            guard !details.isEmpty else { return nil }
            return DiagnosticsProjection.Problem(id: "batch-" + snapshot.batch.id, title: GenerationBatchPresentation.title(of: snapshot),
                detail: details.joined(separator: "\n"), retryEvidence: nil, order: -1)
        }
    }

    struct ActivityNotice: Equatable {
        let batchID: String
        let revision: Int
        let pause: Pause?
        let needsAttention: Bool
        let failed: Bool
        /// The provider's content check refused one of them.
        let refused: Bool
        /// The blocked and failed requests.
        var problems: Set<String>

        /// Progress on the other requests raises the revision without a new problem.
        func isNew(after earlier: Self?) -> Bool {
            guard let earlier else { return true }
            return (pause != nil && pause != earlier.pause) || !problems.isSubset(of: earlier.problems)
        }
    }

    private var acknowledgedActivity: [String: ActivityNotice] = [:]
    private var acknowledgedActivityError: String?
    private var activityErrorBatchID: String?

    var activityError: String? { error == acknowledgedActivityError ? nil : error }
    /// The message no paused batch explains itself.
    var errorWithoutBatch: String? { activityErrorBatchID == nil ? error : nil }

    func activityNotices(projectID: String?) -> [ActivityNotice] {
        snapshots.filter { $0.batch.payload.projectKey == projectID }.compactMap { snapshot in
            let pause = pausedBatches[snapshot.batch.id]
            let problems = snapshot.journal.executions.filter { $0.state == .blocked || $0.state == .failed }
            guard pause != nil || !problems.isEmpty else { return nil }
            let notice = ActivityNotice(batchID: snapshot.batch.id, revision: snapshot.journal.revision,
                pause: pause, needsAttention: pause != nil || problems.contains { $0.state == .blocked },
                failed: problems.contains { $0.state == .failed }, refused: problems.contains { $0.refusal == .refused },
                problems: Set(problems.map(\.itemID)))
            return notice.isNew(after: acknowledgedActivity[notice.batchID]) ? notice : nil
        }
    }

    func acknowledgeActivity(_ notice: ActivityNotice, projectID: String?) {
        guard activityNotices(projectID: projectID).contains(notice) else { return }
        acknowledgedActivity[notice.batchID] = notice
        if activityErrorBatchID == notice.batchID { acknowledgeActivityError() }
    }

    func acknowledgeActivityError() { acknowledgedActivityError = error }

    /// Batches the user approved or continued since the project opened. Only these send unsent requests, so a pause whose
    /// record is missing, unwritable or from an older version never costs money after a reopen.
    @ObservationIgnored private var sendsUnsentRequests: Set<String> = []

    func recordPause(batchID: String, reason: Pause.Reason, detail: String, message: String, needsNewRequests: Bool = false) {
        sendsUnsentRequests.remove(batchID)
        pausedBatches[batchID] = Pause(reason: reason, detail: detail, needsNewRequests: needsNewRequests)
        error = message
        acknowledgedActivityError = nil
        activityErrorBatchID = batchID
    }

    func clearPause(batchID: String) {
        pausedBatches.removeValue(forKey: batchID)
        if activityErrorBatchID == batchID { error = nil }
    }

    /// Keeps the reason for the next time the project opens.
    private func persistPause(_ snapshot: GenerationBatchStore.Snapshot, reason: Pause.Reason, detail: String, needsNewRequests: Bool = false) {
        do {
            try GenerationExecutionAuthorityStore.live().recordPause(
                .init(reason: reason.rawValue, detail: detail, needsNewRequests: needsNewRequests),
                projectKey: snapshot.batch.payload.projectKey, batchID: snapshot.batch.id)
        } catch { Log.generation.error("the pause of batch \(snapshot.batch.id) was not recorded: \(error.localizedDescription)") }
    }

    private func clearPauseRecord(batchID: String, projectID: String?) {
        guard let projectID else { return }
        do { try GenerationExecutionAuthorityStore.live().clearPause(projectKey: projectID, batchID: batchID) }
        catch { Log.generation.error("the pause of batch \(batchID) was not cleared: \(error.localizedDescription)") }
    }

    var canApprovePending: Bool {
        !preventingNewWork && closeDrain == nil && pending != nil && preflightApprovedBatchID == pending?.id && preflightIssue == nil && !preflighting
    }

    func preflightKey(editor: EditorViewModel) -> String {
        let referenceIDs = Set(pending?.payload.items.flatMap { $0.package.payload.references.map(\.assetID) } ?? [])
        let sources = editor.mediaAssets.filter { referenceIDs.contains($0.id) }.map {
            [$0.id, $0.type.rawValue, $0.url.absoluteString].joined(separator: "|")
        }.sorted().joined(separator: "\n")
        return [pending?.id ?? "none", editor.workingRoot?.absoluteString ?? "closed", sources].joined(separator: "\n")
    }

    func preflight(editor: EditorViewModel, expectedBatchID: String) async {
        await prepareOwned(editor: editor) { await self.performPreflight(editor: editor, expectedBatchID: expectedBatchID) }
    }

    private func performPreflight(editor: EditorViewModel, expectedBatchID: String) async {
        guard let batch = pending, batch.id == expectedBatchID else { return }
        let requestID = UUID()
        let key = preflightKey(editor: editor)
        preflightID = requestID
        preflighting = true
        preflightApprovedBatchID = nil
        defer { if preflightID == requestID { preflighting = false } }
        do {
            var checked = Set<String>()
            for item in batch.payload.items where checked.insert(item.package.id).inserted {
                try await item.package.requireCurrentContext(editor: editor)
                try await GenerationPackageInputs.validate(package: item.package, editor: editor)
            }
            guard !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true,
                  preflightID == requestID, pending?.id == expectedBatchID,
                  preflightKey(editor: editor) == key else { return }
            preflightIssue = nil
            preflightApprovedBatchID = expectedBatchID
        } catch {
            guard !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true,
                  preflightID == requestID, pending?.id == expectedBatchID else { return }
            preflightIssue = error.localizedDescription
        }
    }

    var isRecovering: Bool { !recoveringItemIDs.isEmpty }
    var canRetryPricing: Bool {
        pending?.payload.items.contains {
            $0.package.payload.estimate == nil
                && ($0.package.payload.pricingFailure?.isRetryable ?? true)
        } == true
    }

    func present(_ batch: GenerationBatch, recoveries: [String: GenerationBatchRecovery]) throws {
        try batch.validate()
        guard !preventingNewWork, closeDrain == nil else { throw GenerationRequestError.gate("The project is closing. This batch was not presented or approved.") }
        guard pending == nil,
              Set(recoveries.keys) == Set(batch.payload.items.map(\.id)) else {
            throw GenerationRequestError.gate("Every batch item needs an explicit pricing and route recovery path.")
        }
        self.recoveries = recoveries
        pending = batch
        error = nil
        preflightIssue = nil
        preflightApprovedBatchID = nil
    }

    func record(_ snapshot: GenerationBatchStore.Snapshot) {
        if let previous = snapshots.first(where: { $0.batch.id == snapshot.batch.id }),
           previous.journal.revision != snapshot.journal.revision {
            lastProgressAt[snapshot.batch.id] = Date()
        }
        readID = UUID()
        if let index = snapshots.firstIndex(where: { $0.batch.id == snapshot.batch.id }) { snapshots[index] = snapshot }
        else { snapshots.append(snapshot) }
        // A request that ran again and failed again is a new problem.
        let problems = snapshot.journal.executions.filter { $0.state == .blocked || $0.state == .failed }.map(\.itemID)
        acknowledgedActivity[snapshot.batch.id]?.problems.formIntersection(problems)
    }

    func remove(itemID: String, editor: EditorViewModel) {
        guard !preventingNewWork, let pending, !approving else { return }
        if pending.payload.items.count == 1 { decline(editor: editor); return }
        do {
            let updated = try pending.removing(itemIDs: [itemID])
            var updatedRecoveries = recoveries
            updatedRecoveries.removeValue(forKey: itemID)
            editor.agentService.replaceGenerationBatchPresentation(oldID: pending.id, newID: updated.id)
            recoveries = updatedRecoveries
            recoveringItemIDs.remove(itemID)
            self.pending = updated
            error = nil
        }
        catch { self.error = error.localizedDescription }
    }

    func decline(editor: EditorViewModel) {
        guard !preventingNewWork, !approving, let pending else { return }
        self.pending = nil
        error = nil
        recoveries = [:]
        recoveringItemIDs = []
        editor.agentService.completeGenerationBatch(pending.id, message: "The user declined the generation batch. No batch item was submitted.")
    }

    func requestRevision(editor: EditorViewModel) {
        guard !preventingNewWork, !approving, let pending else { return }
        let message = revisionMessage()
        self.pending = nil
        error = nil
        recoveries = [:]
        recoveringItemIDs = []
        editor.agentService.completeGenerationBatch(pending.id, message: message)
    }

    func revisionMessage() -> String {
        var message = "The user requests a revised generation proposal. Nothing was submitted. Explain the intended outputs briefly, "
            + "then offer a concrete next step. Preserve the user's chosen model; ask before substituting it. "
            + "Do not re-present the same unresolved proposal. A missing price estimate is not a blocker and does not require changing the request."
        if let failure = preflightIssue ?? error {
            message += "\nRequest failure to resolve before preparing a new batch:\n" + failure
            let references = pending?.payload.items.flatMap { $0.package.payload.references } ?? []
            if !references.isEmpty {
                message += "\nReference identities:\n" + Set(references.map {
                    "\($0.displayName ?? "Unnamed reference"): \($0.assetID)"
                }).sorted().joined(separator: "\n")
            }
        }
        return message
    }

    /// Under a phase grant, authority is created only while that grant still holds; else the batch stays pending.
    @discardableResult
    func approve(editor: EditorViewModel, expectedBatchID: String, approval: GenerationBatchApproval = .verifiedPrices,
                 underPhaseApproval grant: PhaseSpendApproval? = nil, reviewedByUser: Bool = false) async -> Bool {
        var approved = false
        let approvedAt = Date()
        await prepareOwned(editor: editor) {
            approved = await self.performApprove(editor: editor, expectedBatchID: expectedBatchID, approval: approval,
                underPhaseApproval: grant, reviewedByUser: reviewedByUser, at: approvedAt)
        }
        return approved
    }

    private func performApprove(editor: EditorViewModel, expectedBatchID: String, approval: GenerationBatchApproval,
                                underPhaseApproval grant: PhaseSpendApproval?, reviewedByUser: Bool, at approvedAt: Date) async -> Bool {
        guard let manifest = pending, manifest.id == expectedBatchID, !approving, !isRecovering,
              manifest.totalEUR != nil || approval == .acceptUnknownPrices else { return false }
        approving = true
        defer { approving = false }
        await preflight(editor: editor, expectedBatchID: expectedBatchID)
        guard pending?.id == expectedBatchID, canApprovePending else { return false }
        let confirm: @MainActor () throws -> Void = {
            try Task.checkCancellation()
            try GenerationBatchExecutionLifetime.requireActive()
            guard let grant else { return }
            // A phase approval older than a refusal is no decision about it, so the card asks.
            guard editor.phaseSpendApproval.isActive(grant, editor: editor),
                  ProviderRefusalLog.permitsAutomaticStart(of: manifest.payload.items.map(\.refusalScope),
                      approvedAt: grant.grantedAt, home: editor.workingRoot) else { throw PhaseSpendApprovalEnded() }
        }
        do {
            _ = try await GenerationBatchStore.approve(manifest, editor: editor, approval: approval, at: approvedAt,
                automatically: grant != nil && !reviewedByUser, confirm: confirm)
            pending = nil
            recoveries = [:]
            error = nil
            editor.agentService.noteGenerationBatchStarted(manifest.id)
            if startsApprovedBatches, !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true {
                start(batchID: manifest.id, editor: editor)
            }
            return true
        } catch is PhaseSpendApprovalEnded {
            return false
        } catch {
            guard !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return false }
            self.error = "Generation approval failed: " + error.localizedDescription
            await preflight(editor: editor, expectedBatchID: expectedBatchID)
            return false
        }
    }

    /// The user approves every paid agent run of this batch's phase, starting with this batch.
    func approveForPhase(editor: EditorViewModel, expectedBatchID: String) async {
        let approvedAt = Date()
        await prepareOwned(editor: editor) {
            await self.performApproveForPhase(editor: editor, expectedBatchID: expectedBatchID, at: approvedAt)
        }
    }

    private func performApproveForPhase(editor: EditorViewModel, expectedBatchID: String, at approvedAt: Date) async {
        guard let manifest = pending, manifest.id == expectedBatchID, let phase = manifest.payload.phase,
              !approving, !isRecovering else { return }
        await preflight(editor: editor, expectedBatchID: expectedBatchID)
        guard pending?.id == expectedBatchID, canApprovePending, !approving, !isRecovering else { return }
        guard let grant = editor.phaseSpendApproval.grant(phase: phase, editor: editor,
            coversUnknownPrices: manifest.totalEUR == nil, at: approvedAt) else {
            error = "This phase can't be approved as a whole right now. Approve this batch on its own."
            return
        }
        await approveRecordingPhaseRun(manifest, editor: editor, grant: grant, reviewedByUser: true)
    }

    /// Approves a presented batch under an active phase approval through the same call the approve
    /// button makes, so its manifest and execution authority are identical to a manual approval.
    func approveUnderPhaseApproval(editor: EditorViewModel, expectedBatchID: String, grant: PhaseSpendApproval) {
        guard !preventingNewWork, closeDrain == nil, let presented = pending, presented.id == expectedBatchID,
              PhaseSpendApprovalController.covers(grant, priceKnown: presented.totalEUR != nil) else { return }
        let phase = grant.phase
        autoApprovingPhase = phase
        Task { @MainActor [weak self, weak editor] in
            guard let self else { return }
            defer { if self.autoApprovingPhase == phase { self.autoApprovingPhase = nil } }
            guard let editor, let manifest = self.pending, manifest.id == expectedBatchID,
                  await !GenerationRetake.needUserDecision(manifest.payload.items.map {
                      (package: $0.package, batch: GenerationBatchAuthorization(batchID: manifest.id, itemID: $0.id))
                  }, editor: editor),
                  self.pending?.id == expectedBatchID,
                  PhaseSpendApprovalController.covers(grant, priceKnown: manifest.totalEUR != nil),
                  editor.phaseSpendApproval.isActive(grant, editor: editor) else { return }
            await self.approveRecordingPhaseRun(manifest, editor: editor, grant: grant)
        }
    }

    func approveRecordingPhaseRun(_ manifest: GenerationBatch, editor: EditorViewModel,
                                  grant: PhaseSpendApproval?, reviewedByUser: Bool = false) async {
        await prepareOwned(editor: editor) {
            await self.performApproveRecordingPhaseRun(manifest, editor: editor, grant: grant, reviewedByUser: reviewedByUser)
        }
    }

    private func performApproveRecordingPhaseRun(_ manifest: GenerationBatch, editor: EditorViewModel,
                                                 grant: PhaseSpendApproval?, reviewedByUser: Bool) async {
        if let grant, !PhaseSpendApprovalController.covers(grant, priceKnown: manifest.totalEUR != nil) { return }
        let approved = await approve(editor: editor, expectedBatchID: manifest.id,
            approval: manifest.totalEUR == nil ? .acceptUnknownPrices : .verifiedPrices, underPhaseApproval: grant,
            reviewedByUser: reviewedByUser)
        guard approved, !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true else { return }
        let count = manifest.payload.items.count
        editor.phaseSpendApproval.recordRun(
            label: count == 1 ? String(localized: "Batch of 1 request") : String(localized: "Batch of \(count) requests"),
            detail: manifest.payload.items.map(\.purpose).joined(separator: ", "),
            images: manifest.payload.items.reduce(0) { $0 + $1.package.imageCount },
            costEUR: manifest.totalEUR,
            batchID: manifest.id,
            editor: editor
        )
    }

    func routeOptions(itemID: String, editor: EditorViewModel) -> [SpendOption] {
        guard let item = pending?.payload.items.first(where: { $0.id == itemID }) else { return [] }
        return recoveries[itemID]?.options.filter {
            $0.target != item.package.payload.target && (try? $0.isAvailable(activation: .current(), in: editor)) == true
        } ?? []
    }

    func retryPricing(
        editor: EditorViewModel,
        quoteLoader: @escaping GenerationBudgetGuard.QuoteLoader = LiveGenerationPricing.quote
    ) async {
        await prepareOwned(editor: editor) { await self.performRetryPricing(editor: editor, quoteLoader: quoteLoader) }
    }

    private func performRetryPricing(editor: EditorViewModel, quoteLoader: GenerationBudgetGuard.QuoteLoader) async {
        guard let original = pending, !approving, !isRecovering else { return }
        let items = original.payload.items.filter {
            $0.package.payload.estimate == nil
                && ($0.package.payload.pricingFailure?.isRetryable ?? true)
        }
        guard !items.isEmpty else { return }
        let itemIDs = Set(items.map(\.id))
        recoveringItemIDs.formUnion(itemIDs)
        error = nil
        defer {
            if pending == nil || pending?.payload.nonce == original.payload.nonce {
                recoveringItemIDs.subtract(itemIDs)
            }
        }
        do {
            for item in items {
                guard pending?.payload.nonce == original.payload.nonce,
                      pending?.payload.items.contains(where: { $0.id == item.id }) == true else {
                    continue
                }
                do {
                    try await item.package.requireCurrentContext(editor: editor)
                    let snapshot = try await GenerationPackageInputs.restore(package: item.package, editor: editor)
                    let pricingInput = try item.package.pricingInput()
                    let estimate: GenerationMoney?
                    let failure: GenerationPricingFailure?
                    do {
                        estimate = try await quoteLoader(item.package.payload.target, pricingInput)
                        failure = nil
                    } catch {
                        try Task.checkCancellation()
                        estimate = nil
                        failure = .classified(
                            error,
                            provider: item.package.payload.target.provider,
                            endpoint: item.package.payload.target.endpoint
                        )
                    }
                    guard pending?.payload.nonce == original.payload.nonce,
                          pending?.payload.items.contains(where: { $0.id == item.id }) == true else {
                        continue
                    }
                    try Task.checkCancellation()
                    try GenerationBatchExecutionLifetime.requireActive()
                    let package = try item.package.replacingPricing(estimate: estimate, failure: failure)
                    try await GenerationPackageInputs.persist(package: package, snapshot: snapshot, editor: editor)
                    try Task.checkCancellation()
                    try GenerationBatchExecutionLifetime.requireActive()
                    guard let current = pending,
                          current.payload.nonce == original.payload.nonce,
                          current.payload.items.contains(where: { $0.id == item.id }) else {
                        continue
                    }
                    let updated = try current.replacingPackage(itemID: item.id, with: package)
                    editor.agentService.replaceGenerationBatchPresentation(oldID: current.id, newID: updated.id)
                    pending = updated
                } catch {
                    guard pending?.payload.nonce == original.payload.nonce,
                          pending?.payload.items.contains(where: { $0.id == item.id }) == true else {
                        continue
                    }
                    throw error
                }
            }
        } catch {
            if !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true,
               pending?.payload.nonce == original.payload.nonce {
                self.error = error.localizedDescription
            }
        }
    }

    func changeRoute(itemID: String, option: SpendOption, editor: EditorViewModel) async {
        await prepareOwned(editor: editor) { await self.performChangeRoute(itemID: itemID, option: option, editor: editor) }
    }

    private func performChangeRoute(itemID: String, option: SpendOption, editor: EditorViewModel) async {
        guard let original = pending, !approving, !recoveringItemIDs.contains(itemID),
              let recovery = recoveries[itemID],
              let item = original.payload.items.first(where: { $0.id == itemID }),
              option.target != item.package.payload.target else { return }
        recoveringItemIDs.insert(itemID)
        error = nil
        defer {
            if pending == nil || pending?.payload.nonce == original.payload.nonce {
                recoveringItemIDs.remove(itemID)
            }
        }
        do {
            let package = try await recovery.prepare(editor: editor, option: option)
            try Task.checkCancellation()
            try GenerationBatchExecutionLifetime.requireActive()
            guard package.payload.target == option.target else {
                throw GenerationRequestError.gate("The prepared request did not use the selected route.")
            }
            try await package.requireCurrentContext(editor: editor)
            try Task.checkCancellation()
            try GenerationBatchExecutionLifetime.requireActive()
            guard let current = pending,
                  current.payload.nonce == original.payload.nonce,
                  current.payload.items.contains(where: { $0.id == itemID }) else {
                return
            }
            let updated = try current.replacingPackage(itemID: itemID, with: package)
            editor.agentService.replaceGenerationBatchPresentation(oldID: current.id, newID: updated.id)
            pending = updated
        } catch {
            if !Task.isCancelled, GenerationBatchExecutionLifetime.current?.isAbandoned != true,
               pending?.payload.nonce == original.payload.nonce,
               pending?.payload.items.contains(where: { $0.id == itemID }) == true {
                self.error = error.localizedDescription
            }
        }
    }

    /// The batch items whose generation completed.
    static func completedItemIDs(_ journal: GenerationBatchJournal) -> Set<String> {
        Set(journal.executions.filter { $0.state == .complete }.map(\.itemID))
    }

    /// The batch items whose provider job is recorded and can still bring a result.
    static func openItemIDs(_ journal: GenerationBatchJournal) -> Set<String> {
        Set(journal.executions.filter {
            [.submitting, .running].contains($0.state) || ($0.state == .blocked && $0.providerRequestResumable)
        }.map(\.itemID))
    }

    /// The batch's journal as last recorded here. Loading the batch from disk would also restore its archived media.
    func recordedJournal(batchID: String) throws -> GenerationBatchJournal {
        guard let snapshot = snapshots.first(where: { $0.batch.id == batchID }) else {
            throw GenerationRequestError.storage("The generation batch is not recorded for this project.")
        }
        return snapshot.journal
    }

    private func hold(itemID: String, reason: String, snapshot: GenerationBatchStore.Snapshot, editor: EditorViewModel) throws {
        _ = try GenerationBatchStore.update(snapshot, editor: editor) {
            try $0.stop(itemID: itemID, state: .blocked, detail: reason, refusal: .held)
        }
    }

    /// What the agent learns about refusals when the batch settles; empty without one.
    static func refusalSummary(_ journal: GenerationBatchJournal) -> String {
        let refused = journal.executions.filter { $0.refusal == .refused }.count
        let held = journal.executions.filter { $0.refusal == .held }.count
        guard refused + held > 0 else { return "" }
        return (refused > 0 ? " Refused by the provider's content check: \(refused)." : "")
            + (held > 0 ? " Held and not sent because a refused request belongs to the same shot or asset: \(held)." : "")
            + " The cause is not known. Do not prepare the same requests again; propose a change of staging or reference, or a separately approved route, to the user."
    }

    func cancelRemaining(batchID: String, editor: EditorViewModel) {
        guard !preventingNewWork else { return }
        readID = UUID()
        do {
            guard let home = editor.workingRoot else { return }
            let snapshot = try GenerationBatchStore.load(id: batchID, home: home)
            let canceled = try GenerationBatchStore.update(snapshot, editor: editor) { $0.cancelRemaining() }
            if activeBatchID != batchID,
               !canceled.journal.executions.contains(where: { [.queued, .submitting, .running].contains($0.state) }) {
                let pause = pausedBatches[batchID]
                clearPause(batchID: batchID)
                sendsUnsentRequests.remove(batchID)
                clearPauseRecord(batchID: batchID, projectID: editor.projectId)
                editor.agentService.completeGenerationBatch(batchID,
                    message: "Generation batch \(batchID) has settled after cancellation. Read get_generation_batches for completed outputs and canceled or blocked items before continuing the phase."
                        + Self.cancellationNote(pause),
                    completedItemIDs: Self.completedItemIDs(canceled.journal),
                    openItemIDs: Self.openItemIDs(canceled.journal))
                resumeAfterTerminalCancellation(editor: editor)
            }
        } catch { self.error = error.localizedDescription }
    }

    /// Whether a refused request can only be prepared again: by its own reason, or because the project no longer matches it.
    private static func isOutdated(_ refusal: Error, package: GenerationPackageV1, editor: EditorViewModel) async -> Bool {
        if case GenerationRequestError.outdated = refusal { return true }
        do { try await package.requireCurrentContext(editor: editor) } catch { return true }
        do { try await GenerationPackageInputs.validate(package: package, editor: editor) } catch {
            if case GenerationRequestError.outdated = error { return true }
        }
        return false
    }

    private static func cancellationNote(_ pause: Pause?) -> String {
        guard let pause, pause.reason == .requestRefused else { return "" }
        return pause.needsNewRequests
            ? " Its approved requests no longer matched the project (\(pause.detail)). Keep the completed outputs, compile the canceled items again from the current project and prepare them as a new batch with a new requestID."
            : " It had been paused because a request was refused: \(pause.detail)"
    }

    /// Withdraws approved requests the project has outgrown; the agent prepares the open ones again for a new approval.
    func prepareAgain(batchID: String, editor: EditorViewModel) {
        guard prepareAgainBlockReason(batchID: batchID, editor: editor) == nil else { return }
        // After a reopen no chat waits for this batch, so its open requests become a work order first; without one nothing is withdrawn.
        if !editor.agentService.awaitsGenerationBatch(batchID) {
            guard let snapshot = snapshots.first(where: { $0.batch.id == batchID }) else { return }
            guard editor.prepareGenerationAgain(snapshot, reason: pausedBatches[batchID]?.detail) else {
                activityErrorBatchID = nil
                error = editor.agentService.workOrderRefusal ?? editor.agentService.sendRefusalReason
                return
            }
        }
        cancelRemaining(batchID: batchID, editor: editor)
    }

    func prepareAgainBlockReason(batchID: String, editor: EditorViewModel) -> String? {
        continueBlockReason(editor: editor)
            ?? (editor.agentService.awaitsGenerationBatch(batchID) ? nil : editor.agentService.newWorkBlockReason)
    }

    private func resumeAfterTerminalCancellation(editor: EditorViewModel) {
        guard !preventingNewWork, closeDrain == nil, jobs.isEmpty, let home = editor.workingRoot else { return }
        let projectID = editor.projectId, generation = editor.openWorkingCopyGeneration
        let runner = editor.pipelinePhaseRunCoordinator
        let root = DataRootResolver.dataRoot(of: home)
        continuationAfterCancellation?.task.cancel()
        let id = UUID()
        let task = Task { @MainActor [weak self, weak editor] in
            if let root {
                while runner.runningPhase(projectRoot: root) != nil {
                    do { try await Task.sleep(for: .milliseconds(50)) }
                    catch { return }
                }
            }
            guard let self else { return }
            defer { if self.continuationAfterCancellation?.id == id { self.continuationAfterCancellation = nil } }
            guard !Task.isCancelled, let editor, editor.workingRoot == home,
                  editor.projectId == projectID, editor.openWorkingCopyGeneration == generation,
                  self.jobs.isEmpty else { return }
            self.resume(editor: editor, retryKnownJobs: false)
        }
        continuationAfterCancellation = (id, task)
    }

    @discardableResult
    func resume(editor: EditorViewModel, retryKnownJobs: Bool = true) -> Task<Void, Never>? {
        guard !preventingNewWork, jobs.isEmpty, closeDrain == nil, let home = editor.workingRoot else { return nil }
        editor.generationService.flushPendingReceipts(editor: editor)
        let requestID = UUID()
        let projectID = editor.projectId, generation = editor.openWorkingCopyGeneration
        readID = requestID
        let task = Task { @MainActor [weak self, weak editor] in
            defer { self?.restorationReads.removeValue(forKey: requestID) }
            do {
                let (snapshots, pauses) = try await Task.detached(priority: .utility) {
                    let snapshots = try GenerationBatchStore.all(home: home)
                    return (snapshots, try GenerationBatchStore.pauses(snapshots))
                }.value
                guard !Task.isCancelled, let self, let editor, editor.workingRoot == home,
                      editor.projectId == projectID, editor.openWorkingCopyGeneration == generation,
                      self.readID == requestID, self.jobs.isEmpty else { return }
                try GenerationBatchStore.reconcileRuntime(snapshots, editor: editor)
                GenerationPendingDownload.restore(snapshots, editor: editor)
                self.snapshots = snapshots
                self.error = nil
                for snapshot in snapshots where snapshot.authorityAvailable && self.pausedBatches[snapshot.batch.id] == nil
                    && !self.sendsUnsentRequests.contains(snapshot.batch.id)
                    && snapshot.journal.executions.contains(where: { $0.state == .queued }) {
                    let recorded = pauses[snapshot.batch.id]
                    let reason: Pause.Reason = if let recorded { Pause.Reason(rawValue: recorded.reason) ?? .requestRefused } else { .unsent }
                    self.pausedBatches[snapshot.batch.id] = Pause(reason: reason,
                        detail: recorded?.detail ?? "", needsNewRequests: recorded?.needsNewRequests ?? false)
                }
                // Accepted jobs are always followed; unsent requests only for batches of this session.
                let candidates = snapshots.filter { snapshot in
                    snapshot.authorityAvailable && snapshot.journal.executions.contains {
                        [.submitting, .running].contains($0.state)
                            || ($0.state == .queued && self.sendsUnsentRequests.contains(snapshot.batch.id))
                            || (retryKnownJobs && $0.state == .blocked && $0.providerRequestResumable)
                    }
                }.map(\.batch.id)
                if let first = candidates.first {
                    self.launch(batchID: first, editor: editor, resumeBlocked: retryKnownJobs,
                               remainingBatchIDs: Array(candidates.dropFirst()))
                }
            } catch {
                guard !Task.isCancelled, let self, let editor, editor.workingRoot == home,
                      editor.projectId == projectID, editor.openWorkingCopyGeneration == generation,
                      self.readID == requestID, self.jobs.isEmpty else { return }
                self.error = error.localizedDescription
            }
        }
        restorationReads[requestID] = task
        return task
    }

    /// The user's approval or Continue: these batches may send their unsent requests.
    func start(batchID: String, editor: EditorViewModel, resumeBlocked: Bool = false,
               remainingBatchIDs: [String] = []) {
        sendsUnsentRequests.formUnion([batchID] + remainingBatchIDs)
        launch(batchID: batchID, editor: editor, resumeBlocked: resumeBlocked, remainingBatchIDs: remainingBatchIDs)
    }

    private func launch(batchID: String, editor: EditorViewModel, resumeBlocked: Bool, remainingBatchIDs: [String]) {
        guard !preventingNewWork, jobs.isEmpty, closeDrain == nil, let home = editor.workingRoot else { return }
        activeBatchID = batchID
        if sendsUnsentRequests.contains(batchID) {
            if pausedBatches[batchID] != nil { editor.agentService.noteGenerationBatchContinued(batchID) }
            clearPause(batchID: batchID)
            clearPauseRecord(batchID: batchID, projectID: editor.projectId)
        }
        providerConfirmedAt.removeValue(forKey: batchID)
        let projectID = editor.projectId, generation = editor.openWorkingCopyGeneration
        let lifetime = GenerationBatchExecutionLifetime()
        executionLifetimes[batchID] = lifetime
        jobs[batchID] = Task { @MainActor [weak self, weak editor] in
            guard let self else { return }
            guard let editor else {
                self.jobs.removeValue(forKey: batchID)
                self.executionLifetimes.removeValue(forKey: batchID)
                if self.activeBatchID == batchID { self.activeBatchID = nil }
                return
            }
            await GenerationBatchExecutionLifetime.$current.withValue(lifetime) {
                await ProviderStatusSignal.$observer.withValue({ [weak self] in
                    Task { @MainActor in self?.recordProviderStatus(batchID: batchID) }
                }) {
                    await self.run(batchID: batchID, editor: editor, home: home, projectID: projectID,
                        generation: generation, lifetime: lifetime, resumeBlocked: resumeBlocked, remainingBatchIDs: remainingBatchIDs)
                }
            }
        }
    }

    @discardableResult
    func cancelForClose(preventNewWork: Bool = false) -> Task<Void, Never> {
        if preventNewWork { preventingNewWork = true }
        if let closeDrain { return closeDrain.task }
        readID = UUID()
        sendsUnsentRequests = []
        preflightID = UUID()
        preflightApprovedBatchID = nil
        preflighting = false
        let preparations = Array(preparationTasks.values)
        preparations.forEach { $0.lifetime.abandon(); $0.task.cancel() }
        let continuation = continuationAfterCancellation?.task
        continuationAfterCancellation = nil
        continuation?.cancel()
        executionLifetimes.values.forEach { $0.abandon() }
        let tasks = Array(jobs.values)
        tasks.forEach { $0.cancel() }
        let readers = Array(restorationReads.values)
        readers.forEach { $0.cancel() }
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            await continuation?.value
            for task in tasks { await task.value }
            for task in readers { await task.value }
            for preparation in preparations { await preparation.task.value }
            if self?.closeDrain?.id == id { self?.closeDrain = nil }
        }
        closeDrain = (id, task)
        return task
    }

    private func prepareOwned(editor: EditorViewModel, operation: @escaping @MainActor () async -> Void) async {
        guard !Task.isCancelled, !preventingNewWork, closeDrain == nil,
              GenerationBatchExecutionLifetime.current?.isAbandoned != true,
              let home = editor.workingRoot else { return }
        let project = editor.projectId, generation = editor.openWorkingCopyGeneration
        let lifetime = GenerationBatchExecutionLifetime.current ?? GenerationBatchExecutionLifetime()
        let id = UUID()
        let task = Task { @MainActor in
            defer { self.preparationTasks.removeValue(forKey: id) }
            guard !Task.isCancelled, !lifetime.isAbandoned, !self.preventingNewWork,
                  editor.workingRoot == home, editor.projectId == project, editor.openWorkingCopyGeneration == generation else { return }
            await GenerationBatchExecutionLifetime.$current.withValue(lifetime) { await operation() }
        }
        preparationTasks[id] = PreparationTask(lifetime: lifetime, task: task)
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func recordProviderStatus(batchID: String, at date: Date = Date()) {
        guard activeBatchID == batchID, executionLifetimes[batchID]?.isAbandoned != true else { return }
        providerConfirmedAt[batchID] = date
    }

    enum Continuation: Equatable {
        case queuedRequests
        case recordedJobs
    }

    func continuation(for snapshot: GenerationBatchStore.Snapshot, editor: EditorViewModel? = nil) -> Continuation? {
        guard snapshot.authorityAvailable else { return nil }
        if snapshot.journal.executions.contains(where: { $0.state == .queued }) { return .queuedRequests }
        if snapshot.journal.executions.contains(where: {
            [.running, .blocked].contains($0.state) && $0.providerRequestResumable
                && $0.providerRequestID != nil && $0.transactionID != nil
        }) { return .recordedJobs }
        if let editor, snapshot.journal.executions.contains(where: { execution in
            execution.state == .submitting && execution.transactionID.map { transaction in
                editor.generationLog.spendEvents.contains {
                    $0.transactionId == transaction && $0.kind == .submitted && $0.providerRequestResumable == true
                        && $0.providerRequestId?.isEmpty == false
                }
            } == true
        }) { return .recordedJobs }
        return nil
    }

    /// Whether an open request moves on without the user: its batch is running, or it was approved to be sent in its turn.
    func attends(to state: GenerationBatchJournal.State, in snapshot: GenerationBatchStore.Snapshot) -> Bool {
        let id = snapshot.batch.id
        if activeBatchID == id { return true }
        return snapshot.authorityAvailable && state == .queued && pausedBatches[id] == nil && sendsUnsentRequests.contains(id)
    }

    func canContinue(_ snapshot: GenerationBatchStore.Snapshot, editor: EditorViewModel) -> Bool {
        continuation(for: snapshot, editor: editor) != nil && continueBlockReason(editor: editor) == nil
    }

    /// Why Continue and Resume have to wait; nil when a batch can start now.
    func continueBlockReason(editor: EditorViewModel) -> String? {
        guard !preventingNewWork, closeDrain == nil, let home = editor.workingRoot else { return String(localized: "The project is closing.") }
        guard activeBatchID == nil, jobs.isEmpty else { return String(localized: "Another batch is still running.") }
        if let reason = cancelBlockReason { return reason }
        guard !editor.agentService.isStreaming else { return String(localized: "Available when the agent has finished its turn.") }
        if let root = DataRootResolver.dataRoot(of: home), editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) != nil {
            return String(localized: "Waiting for other pipeline work.")
        }
        return nil
    }

    /// Why the remaining requests cannot be canceled right now.
    var cancelBlockReason: String? {
        if approving { return String(localized: "An approval is being recorded.") }
        return isRecovering ? String(localized: "Prices or models are being updated.") : nil
    }

    func continueBatch(batchID: String, editor: EditorViewModel) {
        do {
            guard let home = editor.workingRoot else { return }
            let current = try GenerationBatchStore.load(id: batchID, home: home)
            record(current)
            guard canContinue(current, editor: editor) else { return }
            error = nil
            start(batchID: batchID, editor: editor, resumeBlocked: true)
        } catch { self.error = error.localizedDescription }
    }

    func requireAfterGenerationWait(_ authorization: GenerationBatchAuthorization, placeholderID: String,
                                    editor: EditorViewModel) throws {
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("The batch project is closed.") }
        let current = try GenerationBatchStore.load(id: authorization.batchID, home: home)
        guard current.authorityAvailable,
              let execution = current.journal.executions.first(where: { $0.itemID == authorization.itemID }) else {
            throw GenerationRequestError.gate("The generation execution authority is no longer available.")
        }
        if execution.state == .queued {
            let message: String
            if let asset = editor.mediaAssets.first(where: { $0.id == placeholderID }), case .failed(let detail) = asset.generationStatus {
                message = detail
            } else { message = "The approved request was refused before submission." }
            throw GenerationRequestError.gate(message)
        }
    }

    private func run(batchID: String, editor: EditorViewModel, home: URL, projectID: String?, generation: UUID?,
                     lifetime: GenerationBatchExecutionLifetime, resumeBlocked: Bool,
                     remainingBatchIDs: [String]) async {
        func isCurrent() -> Bool {
            !Task.isCancelled && !lifetime.isAbandoned && editor.workingRoot == home
                && editor.projectId == projectID && editor.openWorkingCopyGeneration == generation
        }
        var settled = false
        var pausedForHost = false
        let sendsUnsent = sendsUnsentRequests.contains(batchID)
        defer {
            if executionLifetimes[batchID] === lifetime {
                self.jobs.removeValue(forKey: batchID)
                executionLifetimes.removeValue(forKey: batchID)
                if activeBatchID == batchID { self.activeBatchID = nil }
            }
            if isCurrent(), !pausedForHost {
                if let next = remainingBatchIDs.first {
                    self.launch(batchID: next, editor: editor, resumeBlocked: resumeBlocked,
                                remainingBatchIDs: Array(remainingBatchIDs.dropFirst()))
                } else if settled { self.resume(editor: editor, retryKnownJobs: false) }
            }
        }
        do {
            guard isCurrent() else { return }
            await catalogReadiness()
            guard isCurrent() else { return }
            let opened = try GenerationBatchStore.load(id: batchID, home: home)
            if !snapshots.contains(where: { $0.batch.id == batchID }) { record(opened) }
            let manifest = opened.batch
            for item in manifest.payload.items {
                guard isCurrent() else { return }
                let snapshot = try GenerationBatchStore.load(id: batchID, home: home)
                guard let state = snapshot.journal.executions.first(where: { $0.itemID == item.id }) else { continue }
                if state.state == .queued, !sendsUnsent { continue }
                let authorization = GenerationBatchAuthorization(batchID: batchID, itemID: item.id)
                do {
                    if state.state == .queued, let reason = try snapshot.refusalHold(itemID: item.id, home: home) {
                        try hold(itemID: item.id, reason: reason, snapshot: snapshot, editor: editor)
                        continue
                    }
                    var lease: (root: URL, id: UUID)?
                    if [.queued, .submitting, .running].contains(state.state) || (state.state == .blocked && resumeBlocked),
                       let root = DataRootResolver.dataRoot(of: home) {
                        guard let id = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: manifest.payload.phase ?? "Generation batch") else {
                            record(snapshot)
                            pausedForHost = true
                            // A batch that already waits for the user keeps its reason.
                            guard pausedBatches[batchID] == nil else { return }
                            let detail = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) ?? "Pipeline work"
                            persistPause(snapshot, reason: .hostBusy, detail: detail)
                            recordPause(batchID: batchID, reason: .hostBusy, detail: detail,
                                message: "Generation is paused while another pipeline job runs. Continue the approved requests when that work finishes.")
                            editor.agentService.noteGenerationBatchPaused(batchID)
                            return
                        }
                        lease = (root, id)
                    }
                    defer {
                        if let lease { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: lease.root, id: lease.id) }
                    }
                    switch state.state {
                    case .queued:
                        let generation = try await GenerationController.restoreApprovedBatchItem(authorization, editor: editor)
                        guard isCurrent() else { return }
                        let result = try await GenerationController.submitPrepared(generation, editor: editor, quoteLoader: quoteLoader).get()
                        await editor.generationService.waitForBatchGeneration(placeholderId: result.placeholderId)
                        guard isCurrent() else { return }
                        try requireAfterGenerationWait(authorization, placeholderID: result.placeholderId, editor: editor)
                    case .running:
                        try await editor.generationService.resumeBatchJob(authorization, editor: editor)
                    case .submitting:
                        guard let transaction = state.transactionID,
                              let receipt = editor.generationLog.spendEvents.first(where: {
                                  $0.transactionId == transaction && $0.kind == .submitted && $0.providerRequestResumable == true
                              }), let requestID = receipt.providerRequestId else {
                            throw GenerationRequestError.gate("Submission was interrupted before a provider receipt was saved. This item will not be sent again.")
                        }
                        try authorization.recordProviderRequest(transactionID: transaction, requestID: requestID, resumable: true, editor: editor)
                        try await editor.generationService.resumeBatchJob(authorization, editor: editor)
                    case .blocked where resumeBlocked && state.providerRequestResumable:
                        try await editor.generationService.resumeBatchJob(authorization, editor: editor)
                    case .complete, .failed, .canceled, .blocked: break
                    }
                } catch {
                    guard isCurrent() else { return }
                    let current = try GenerationBatchStore.load(id: batchID, home: home)
                    if let execution = current.journal.executions.first(where: { $0.itemID == item.id }), execution.state == .queued {
                        // Another request can be refused while this one is being prepared.
                        if let reason = try? current.refusalHold(itemID: item.id, home: home) {
                            try hold(itemID: item.id, reason: reason, snapshot: current, editor: editor)
                            continue
                        }
                        let needsNewRequests = await outdatedCheck(error, item.package, editor)
                        guard isCurrent() else { return }
                        // The user may have canceled the request during the check.
                        let latest = try GenerationBatchStore.load(id: batchID, home: home)
                        record(latest)
                        guard latest.journal.executions.first(where: { $0.itemID == item.id })?.state == .queued else { continue }
                        persistPause(latest, reason: .requestRefused, detail: error.localizedDescription, needsNewRequests: needsNewRequests)
                        recordPause(batchID: batchID, reason: .requestRefused, detail: error.localizedDescription,
                            message: "The approved request has not been sent. \(error.localizedDescription) Continue after resolving this issue, or cancel the remaining requests.",
                            needsNewRequests: needsNewRequests)
                        editor.agentService.noteGenerationBatchPaused(batchID)
                        pausedForHost = true
                        return
                    }
                    if let execution = current.journal.executions.first(where: { $0.itemID == item.id }),
                       [.submitting, .running].contains(execution.state) {
                        _ = try GenerationBatchStore.update(current, editor: editor) {
                            try $0.stop(itemID: item.id, state: .blocked, detail: error.localizedDescription)
                        }
                    }
                }
            }
            guard isCurrent() else { return }
            let journal = try recordedJournal(batchID: batchID)
            if !sendsUnsent, journal.executions.contains(where: { $0.state == .queued }) {
                settled = true
                return
            }
            // Its unsent requests may have been canceled while an accepted job was followed.
            if !sendsUnsent {
                clearPause(batchID: batchID)
                clearPauseRecord(batchID: batchID, projectID: projectID)
            }
            editor.agentService.completeGenerationBatch(batchID,
                message: "Generation batch \(batchID) has settled. Read get_generation_batches for completed outputs and any failed or blocked items before continuing the phase."
                    + Self.refusalSummary(journal),
                completedItemIDs: Self.completedItemIDs(journal), openItemIDs: Self.openItemIDs(journal))
            settled = true
        } catch { if isCurrent() { self.error = error.localizedDescription } }
    }
}
