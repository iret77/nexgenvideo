import Foundation
import os

/// Spend transactions a generation task of this process is still working on.
enum ActiveSpendTransactions {
    private static let state = OSAllocatedUnfairLock(initialState: Set<String>())

    static func begin(_ transactionID: String?) {
        guard let transactionID else { return }
        state.withLock { _ = $0.insert(transactionID) }
    }

    static func end(_ transactionID: String?) {
        guard let transactionID else { return }
        state.withLock { _ = $0.remove(transactionID) }
    }

    static var current: Set<String> { state.withLock { $0 } }
}

/// One read-only answer from a provider about a submitted run.
enum ProviderRunStatus: Sendable, Equatable {
    case running
    case completed(GenerationProviderCost?)
    case failed(String, GenerationProviderCost?)
    case refused(ProviderContentRefusal, String, GenerationProviderCost?)
}

/// An MCP connection that can list tools and ask a status tool about an accepted job.
protocol MCPStatusClient: MCPToolCalling {
    func discoverTools() async throws -> [MCPProviderClient.DiscoveredTool]
    func disconnect() async
}

extension MCPProviderClient: MCPStatusClient {}

/// Provider transport dependencies shared by active Fal runs and status reconciliation.
struct ProviderRunReconciliation: Sendable {
    var session: URLSession = .shared
    var minimumInterval: TimeInterval = 60
    /// How long a run settled without a fal bill keeps being checked for a late one.
    var lateBillWindow: TimeInterval = 7 * 24 * 60 * 60
    var providerKey: @Sendable (GenerationProvider) -> String? = { ProviderKeychain.load($0) }
    var falCharge: @Sendable (_ requestID: String, _ endpoint: String, _ apiKey: String) async -> GenerationMoney? = {
        try? await ProviderMoneyClient.shared.falCharge(requestId: $0, endpoint: $1, apiKey: $2)
    }
    var mcpClient: @Sendable (GenerationProvider) async -> (any MCPStatusClient)? = {
        await ProviderMCP.client(for: $0) as (any MCPStatusClient)?
    }
    var mcpReferenceUploader: MCPMediaUpload.ReferenceUploader? = nil
}

/// A submitted run whose provider receipt can be queried for its status.
struct ReconcilableRun: Sendable, Equatable {
    let transactionID: String
    let reservation: GenerationSpendEvent
    let requestID: String
}

extension GenerationService {
    /// fal runs settled without money whose bill may still appear, within the look-back window.
    nonisolated static func unbilledFalRuns(in log: GenerationLog, settledAfter cutoff: Date) -> [ReconcilableRun] {
        var reservations: [String: GenerationSpendEvent] = [:]
        var receipts: [String: GenerationSpendEvent] = [:]
        var settlements: [String: GenerationSpendEvent] = [:]
        var excluded: Set<String> = []
        var order: [String] = []
        for event in log.spendEvents {
            switch event.kind {
            case .reserved:
                guard reservations[event.transactionId] == nil else { continue }
                reservations[event.transactionId] = event
                order.append(event.transactionId)
            case .submitted:
                receipts[event.transactionId] = event
            case .settled:
                if event.money == nil { settlements[event.transactionId] = event } else { excluded.insert(event.transactionId) }
            case .charged, .released:
                excluded.insert(event.transactionId)
            }
        }
        return order.compactMap { id in
            guard !excluded.contains(id), let reservation = reservations[id],
                  reservation.provider == .fal, reservation.transport == .api,
                  let settlement = settlements[id], settlement.createdAt >= cutoff,
                  let receipt = receipts[id], receipt.providerRequestResumable == true,
                  let requestID = receipt.providerRequestId, !requestID.isEmpty else { return nil }
            return ReconcilableRun(transactionID: id, reservation: reservation, requestID: requestID)
        }
    }

    /// Open runs with a real, resumable provider receipt, in ledger order.
    nonisolated static func reconcilableRuns(in log: GenerationLog, excluding skipped: Set<String>) -> [ReconcilableRun] {
        var reservations: [String: GenerationSpendEvent] = [:]
        var receipts: [String: GenerationSpendEvent] = [:]
        var closed: Set<String> = []
        var order: [String] = []
        for event in log.spendEvents {
            switch event.kind {
            case .reserved:
                guard reservations[event.transactionId] == nil else { continue }
                reservations[event.transactionId] = event
                order.append(event.transactionId)
            case .submitted:
                receipts[event.transactionId] = event
            case .charged, .settled, .released:
                closed.insert(event.transactionId)
            }
        }
        return order.compactMap { id in
            guard !closed.contains(id), !skipped.contains(id),
                  let reservation = reservations[id], let receipt = receipts[id],
                  receipt.providerRequestResumable == true,
                  let requestID = receipt.providerRequestId, !requestID.isEmpty else { return nil }
            return ReconcilableRun(transactionID: id, reservation: reservation, requestID: requestID)
        }
    }

    /// Status reads only — never a submit, retry or cancel; an unknown answer leaves the run untouched.
    @discardableResult
    func reconcileOpenRuns(editor: EditorViewModel, now: Date = Date()) async -> Int {
        guard let home = editor.workingRoot, !reconcilingHomes.contains(home) else { return 0 }
        flushPendingReceipts(editor: editor)
        if let last = lastReconciliation[home], now.timeIntervalSince(last) < reconciliation.minimumInterval {
            return 0
        }
        guard let scope = try? GenerationProjectMutationScope(projectHome: home, editor: editor) else { return 0 }
        lastReconciliation[home] = now
        reconcilingHomes.insert(home)
        defer { reconcilingHomes.remove(home) }
        guard (try? await reconciliationOwnership(scope: scope, editor: editor)) != nil else { return 0 }
        var settled = 0
        for run in Self.reconcilableRuns(in: editor.generationLog, excluding: ActiveSpendTransactions.current) {
            guard !Task.isCancelled, (try? scope.requireCurrent(editor: editor)) != nil,
                  let batchItems = try? await reconciliationOwnership(scope: scope, editor: editor) else { break }
            guard batchItems[run.transactionID] == nil else { continue }
            guard let status = await providerStatus(of: run), status != .running else { continue }
            guard !Task.isCancelled, (try? scope.requireCurrent(editor: editor)) != nil else { break }
            guard !ActiveSpendTransactions.current.contains(run.transactionID) else { continue }
            if await settleReconciled(run, status: status, scope: scope, editor: editor) { settled += 1 }
        }
        let cutoff = now.addingTimeInterval(-reconciliation.lateBillWindow)
        for run in Self.unbilledFalRuns(in: editor.generationLog, settledAfter: cutoff) {
            guard !Task.isCancelled,
                  let batchItems = try? await reconciliationOwnership(scope: scope, editor: editor) else { break }
            guard batchItems.permitsLateBill(run.transactionID),
                  !ActiveSpendTransactions.current.contains(run.transactionID) else { continue }
            let batchItem = batchItems[run.transactionID]
            guard await Self.hasBatchBillingAuthority(batchItem, run: run,
                projectKey: batchItems.projectKey) else { continue }
            guard !Task.isCancelled,
                  let currentItems = try? await reconciliationOwnership(scope: scope, editor: editor),
                  currentItems.projectKey == batchItems.projectKey,
                  currentItems[run.transactionID] == batchItem,
                  currentItems.permitsLateBill(run.transactionID),
                  !ActiveSpendTransactions.current.contains(run.transactionID),
                  (try? scope.requireCurrent(editor: editor)) != nil,
                  let key = reconciliation.providerKey(.fal) else { break }
            guard let bill = await reconciliation.falCharge(run.requestID, run.reservation.endpoint, key) else { continue }
            // A late bill replaces a settlement that recorded no money; the write stays in the queried project.
            guard !Task.isCancelled,
                  await Self.hasBatchBillingAuthority(batchItem, run: run,
                    projectKey: batchItems.projectKey),
                  !Task.isCancelled,
                  let currentItems = try? await reconciliationOwnership(scope: scope, editor: editor),
                  currentItems.projectKey == batchItems.projectKey,
                  currentItems[run.transactionID] == batchItem,
                  currentItems.permitsLateBill(run.transactionID),
                  !ActiveSpendTransactions.current.contains(run.transactionID),
                  (try? scope.requireCurrent(editor: editor)) != nil,
                  Self.unbilledFalRuns(in: editor.generationLog, settledAfter: cutoff).contains(run) else { continue }
            let authorization = GenerationAuthorization(
                transactionId: run.transactionID,
                target: ResolvedGenerationTarget(modelId: run.reservation.model, provider: .fal,
                    endpoint: run.reservation.endpoint, binding: nil),
                estimate: run.reservation.money,
                projectMutationScope: scope,
                batchItem: batchItem
            )
            markFinished(authorization: authorization, billed: bill, note: "fal billed this run after it settled.",
                editor: editor)
            if !Self.unbilledFalRuns(in: editor.generationLog, settledAfter: cutoff).contains(run) { settled += 1 }
        }
        return settled
    }

    private func reconciliationOwnership(scope: GenerationProjectMutationScope,
                                         editor: EditorViewModel) async throws -> GenerationBatchStore.ReconciliationOwnership {
        try Task.checkCancellation()
        try scope.requireCurrent(editor: editor)
        let reading = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try GenerationBatchStore.reconciliationOwnership(home: scope.projectHome)
        }
        let result = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        try Task.checkCancellation()
        try scope.requireCurrent(editor: editor)
        return result
    }

    private static func hasBatchBillingAuthority(_ batch: GenerationBatchAuthorization?, run: ReconcilableRun,
                                                  projectKey: String?) async -> Bool {
        guard let batch else { return true }
        guard let projectKey else { return false }
        let reading = Task.detached(priority: .utility) {
            guard !Task.isCancelled, let record = try? GenerationExecutionAuthorityStore.live().load(projectKey: projectKey, batchID: batch.batchID) else {
                return false
            }
            return !record.spendEvents.contains {
                $0.transactionId == run.transactionID && ($0.kind == .charged || $0.kind == .released
                    || ($0.kind == .settled && $0.money != nil))
            } && record.journal.executions.contains { $0.itemID == batch.itemID && $0.transactionID == run.transactionID }
                && record.spendEvents.contains {
                    $0.kind == .submitted && $0.transactionId == run.transactionID
                        && $0.providerRequestId == run.requestID && $0.providerRequestResumable == true
                        && $0.provider == run.reservation.provider && $0.transport == run.reservation.transport
                        && $0.endpoint == run.reservation.endpoint && $0.model == run.reservation.model
                }
        }
        return await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
    }

    private func providerStatus(of run: ReconcilableRun) async -> ProviderRunStatus? {
        let event = run.reservation
        let config = reconciliation
        if event.transport == .mcp {
            guard let client = await config.mcpClient(event.provider) else { return nil }
            let status: ProviderRunStatus?
            do {
                try Task.checkCancellation()
                let tools = try await client.discoverTools()
                try Task.checkCancellation()
                status = try await MCPGenerationExecutor.status(jobID: run.requestID, provider: event.provider,
                    tools: tools, client: client)
            } catch {
                status = nil
            }
            await client.disconnect()
            return status
        }
        guard let key = config.providerKey(event.provider) else { return nil }
        do {
            switch event.provider {
            case .fal:
                return try await FalClient(apiKey: key, session: config.session)
                    .status(endpoint: event.endpoint, requestId: run.requestID)
            case .runway:
                return try await RunwayClient(apiKey: key, session: config.session).status(taskId: run.requestID)
            case .marble:
                return try await MarbleClient(apiKey: key, session: config.session).status(operationId: run.requestID)
            default:
                return nil
            }
        } catch {
            return nil
        }
    }

    private func settleReconciled(
        _ run: ReconcilableRun,
        status: ProviderRunStatus,
        scope: GenerationProjectMutationScope,
        editor: EditorViewModel
    ) async -> Bool {
        guard !Task.isCancelled, (try? scope.requireCurrent(editor: editor)) != nil,
              let batchItems = try? await reconciliationOwnership(scope: scope, editor: editor),
              batchItems[run.transactionID] == nil else { return false }
        let event = run.reservation
        let binding = event.transport == .api ? nil : ProviderBinding(
            provider: event.provider, transport: event.transport, kind: .generation,
            providerRef: event.endpoint, billing: .perCall)
        let authorization = GenerationAuthorization(
            transactionId: run.transactionID,
            target: ResolvedGenerationTarget(modelId: event.model, provider: event.provider,
                endpoint: event.endpoint, binding: binding),
            estimate: event.money,
            projectMutationScope: scope
        )
        let cost: GenerationProviderCost?
        let note: String
        var refusal: ProviderRunEndedError?
        switch status {
        case .running:
            return false
        case .refused(let contentRefusal, let message, let reported):
            cost = reported
            note = "The provider confirmed the run ended without a result: \(message)"
            refusal = ProviderRunEndedError(message: message, contentRefusal: contentRefusal)
        case .completed(let reported):
            cost = reported
            note = "The provider confirmed the run finished; its output never reached NexGenVideo."
        case .failed(let message, let reported):
            cost = reported
            note = "The provider confirmed the run ended without a result: \(message)"
        }
        var billed: GenerationMoney?
        if event.provider == .fal, event.transport == .api, let key = reconciliation.providerKey(.fal) {
            billed = await reconciliation.falCharge(run.requestID, event.endpoint, key)
        }
        // The bill lookup awaited; the write must still target the project the query started in.
        guard !Task.isCancelled, (try? scope.requireCurrent(editor: editor)) != nil,
              let batchItems = try? await reconciliationOwnership(scope: scope, editor: editor),
              batchItems[run.transactionID] == nil,
              Self.isOpen(run.transactionID, in: editor.generationLog),
              !ActiveSpendTransactions.current.contains(run.transactionID) else { return false }
        markFinished(authorization: authorization, billed: billed, providerCost: cost, note: note, editor: editor)
        if let refusal {
            recordContentRefusal(refusal, requestID: run.requestID,
                placeholders: editor.mediaAssets.filter { $0.generationInput?.spendTransactionId == run.transactionID },
                authorization: authorization, editor: editor)
        }
        return !Self.isOpen(run.transactionID, in: editor.generationLog)
    }

    nonisolated static func isOpen(_ transactionID: String, in log: GenerationLog) -> Bool {
        !log.spendEvents.contains {
            $0.transactionId == transactionID && [.charged, .settled, .released].contains($0.kind)
        }
    }
}
