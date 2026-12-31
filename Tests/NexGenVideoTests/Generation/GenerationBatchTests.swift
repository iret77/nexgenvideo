import Darwin
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Generation batch single-use execution")
@MainActor
struct GenerationBatchTests {
    private final class AcceptedRequestURLProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard request.httpMethod == "POST", request.url?.absoluteString == "https://queue.fal.run/fal-ai/gemini-25-flash-image/edit",
                  let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"request_id":"accepted-close-unit-job"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
    /// Status and result of a recorded fal job, named by its request ID.
    private final class RecordedJobURLProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard request.httpMethod == "GET", let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
            }
            let (status, body): (Int, Data) = switch (url.path.hasSuffix("/status"), url.path) {
            case (true, let path) where path.contains("job-failed"): (200, Data(#"{"status":"FAILED","error":"provider stopped"}"#.utf8))
            case (true, let path) where path.contains("job-rejected"): (200, Data(#"{"status":"COMPLETED","error":"content refused"}"#.utf8))
            case (true, _): (200, Data(#"{"status":"COMPLETED"}"#.utf8))
            case (false, let path) where path.contains("job-empty"): (200, Data(#"{"images":[]}"#.utf8))
            case (false, let path) where path.contains("job-delivered"): (200, Data(#"{"images":[{"url":"https://output.invalid/result.png?access=secret"}]}"#.utf8))
            case (false, "/result.png"): RecordedJobURLProtocol.download.answer
            default: (401, Data(#"{"detail":"key rejected"}"#.utf8))
            }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}

        static let download = Download()

        /// What the provider's file server answers right now.
        final class Download: @unchecked Sendable {
            private let lock = NSLock()
            private var current = (404, Data())
            var answer: (Int, Data) {
                get { lock.withLock { current } }
                set { lock.withLock { current = newValue } }
            }
        }
    }
    private final class ReconciliationProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        func record() { lock.withLock { calls += 1 } }
        var count: Int { lock.withLock { calls } }
    }
    @MainActor
    private final class PendingQuoteFixture {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var didStart = false

        func quote(
            _ target: ResolvedGenerationTarget,
            _ input: GenerationPricingInput
        ) async -> GenerationMoney {
            _ = target
            _ = input
            didStart = true
            await withCheckedContinuation { continuation = $0 }
            return GenerationPackageFixture.money(0.40)
        }

        func finish() {
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private final class CancellationQuoteFixture {
        private var continuation: CheckedContinuation<GenerationMoney, Error>?
        private(set) var didStart = false
        private(set) var didCancel = false

        func quote() async throws -> GenerationMoney {
            didStart = true
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard !Task.isCancelled else {
                        didCancel = true
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    self.continuation = continuation
                }
            } onCancel: {
                Task { @MainActor in
                    self.didCancel = true
                    self.continuation?.resume(throwing: CancellationError())
                    self.continuation = nil
                }
            }
        }

        func finish() {
            continuation?.resume(returning: GenerationPackageFixture.money(0.40))
            continuation = nil
        }
    }

    private final class OrderRuntime: AgentRuntimeAdapter {
        let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: [], providerExtensions: [])
        private(set) var state: AgentRuntimeState = .idle
        private(set) var orders: [String] = []
        func start(_ request: AgentRuntimeSessionRequest) throws { state = .ready(sessionID: request.sessionID) }
        func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }
        func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
            orders.append(request.currentMessage.content.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined())
            state = .running(sessionID: request.sessionID, turnID: request.turnID)
            return AsyncStream { _ in }
        }
        func cancel(sessionID: UUID) { state = .ready(sessionID: sessionID) }
        func end(sessionID: UUID) { state = .ended(sessionID: sessionID) }
    }

    private func runwayInput(
        _ model: String,
        count: Int = 1,
        quality: String? = nil,
        references: Int = 0
    ) -> GenerationPricingInput {
        GenerationPricingInput(
            modelId: "runway/\(model)",
            modality: .image,
            durationSeconds: nil,
            outputCount: count,
            resolution: nil,
            quality: quality,
            promptCharacterCount: 1,
            generateAudio: nil,
            referenceCount: references
        )
    }

    private func fixture(budget: Double? = nil, agentService: AgentService? = nil) async throws -> (URL, EditorViewModel, GenerationBatch) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-batch-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        if let budget {
            let dataRoot = root.appendingPathComponent("pipeline")
            try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
            try Data("project: demo\nmode: beat\n".utf8).write(to: dataRoot.appendingPathComponent(PipelineLayout.projectFile))
            try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: dataRoot)
            let brief = try Brief(project: "demo", generated: "2026-10-10", mission: .demo,
                targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", budgetEur: budget,
                conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
            try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)
        }
        let editor = agentService.map { EditorViewModel(agentService: $0) } ?? EditorViewModel()
        editor.projectURL = root
        let (generation, package) = try await GenerationPackageFixture.prepare(editor: editor)
        let references = try #require(generation.references)
        try await GenerationPackageInputs.persist(package: package, snapshot: references, editor: editor)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey,
            phase: nil, items: (0..<3).map { index in
                .init(id: UUID().uuidString, purpose: "Character view \(index + 1)", package: package)
            }))
        return (root, editor, batch)
    }

    private func cleanup(_ root: URL) {
        if let projectKey = ProjectIdentity.existingUUID(for: root),
           let authority = try? GenerationExecutionAuthorityStore.live(),
           let records = try? authority.all(projectKey: projectKey) {
            for record in records { try? authority.removeForTesting(projectKey: projectKey, batchID: record.batch.id) }
        }
        if let key = ProjectIdentity.existingKey(for: root) { ProjectWorkingCopy.discard(key: key) }
        try? FileManager.default.removeItem(at: root)
    }

    private func placeholders(_ item: GenerationBatch.Item, transaction: String) -> [MediaManifestEntry] {
        var input = item.package.payload.generationInput
        input.spendTransactionId = transaction
        input.generationPackageID = item.package.id
        let root = URL(fileURLWithPath: "/fixture.ngv")
        return (0..<item.package.payload.outputCount).map { index in
            MediaAsset(id: "output-\(item.id)-\(index)", url: root.appendingPathComponent(Project.mediaDirectoryName + "/fixture-\(index).png"),
                type: .image, name: item.purpose, duration: 1, generationInput: input).toManifestEntry(projectURL: root)
        }
    }

    private func waitUntil(timeout: Duration = .seconds(30), _ predicate: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if predicate() { return true }
            do { try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(5)))) }
            catch { return false }
        }
        return predicate()
    }

    @Test func boundedWaitObservesDelayedStateAndRejectsMissingState() async {
        let clock = ContinuousClock()
        let started = clock.now
        var ready = false
        let completion = Task { @MainActor in
            try? await clock.sleep(for: .milliseconds(75))
            ready = true
        }
        #expect(await waitUntil { ready })
        await completion.value
        #expect(started.duration(to: clock.now) >= .milliseconds(75))
        #expect(await waitUntil(timeout: .milliseconds(20)) { false } == false)
    }

    @Test func busyPhasePreservesApprovedQueuedItemsAndDoesNotAdvanceTheBatchQueue() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let next = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: batch.payload.projectKey,
            phase: batch.payload.phase, items: batch.payload.items))
        let nextApproved = try await GenerationBatchStore.approve(next, editor: editor)
        let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: dataRoot, label: "Native edit"))
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease) }
        coordinator.start(batchID: batch.id, editor: editor, remainingBatchIDs: [next.id])
        try #require(await waitUntil { coordinator.activeBatchID == nil })
        let paused = try GenerationBatchStore.load(id: batch.id, home: home)
        #expect(paused == approved)
        #expect(try GenerationBatchStore.load(id: next.id, home: home) == nextApproved)
        #expect(coordinator.continuation(for: paused) == .queuedRequests)
        #expect(!coordinator.canContinue(paused, editor: editor))
        #expect(coordinator.error?.contains("paused") == true)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
        editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease)
        #expect(coordinator.canContinue(paused, editor: editor))
        await Task.yield()
        #expect(coordinator.activeBatchID == nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == approved)
    }

    @Test func cancelingAPausedBatchCompletesItsActualAgentSuspension() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let service = editor.agentService
        service.newChat()
        service.isStreaming = true
        let origin = ToolCallOrigin.embeddedRuntime(chatSessionID: try #require(service.currentSessionId), runtimeGenerationID: UUID())
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        let result = try service.presentGenerationBatch(batch, recoveries: recoveries, origin: origin, editor: editor)
        #expect(result.turnDisposition == .suspendTurn)
        let marker = try #require(result.content.compactMap { block -> String? in
            if case .text(let text) = block { return text }; return nil
        }.first)
        service.messages = [AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "paused-batch", content: [.text(marker)], isError: false)])]
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let coordinator = editor.generationBatchCoordinator
        defer { coordinator.cancelForClose() }
        coordinator.catalogReadiness = {}
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: dataRoot, label: "Native edit"))
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease) }
        coordinator.start(batchID: batch.id, editor: editor)
        try #require(await waitUntil { coordinator.pausedBatches[batch.id]?.reason == .hostBusy && coordinator.activeBatchID == nil })
        #expect(!service.hasPendingHostFollowUp)
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        #expect(service.hasPendingHostFollowUp)
        #expect(coordinator.pausedBatches[batch.id] == nil)
        #expect(coordinator.error == nil)
        #expect(coordinator.activityError == nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.allSatisfy { $0.state == .canceled })
        let texts = service.messages.flatMap(\.blocks).flatMap { block -> [String] in
            guard case .toolResult(let id, let content, _) = block, id == "paused-batch" else { return [] }
            return content.compactMap { if case .text(let text) = $0 { return text }; return nil }
        }
        #expect(texts.contains { $0.contains("has settled after cancellation") })
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func aPreSubmissionRefusalPreservesTheApprovedQueuedJournal() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        coordinator.start(batchID: batch.id, editor: editor)
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .requestRefused })
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == approved)
        #expect(coordinator.canContinue(approved, editor: editor))
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
        await Task.yield()
        #expect(coordinator.activeBatchID == nil)
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        coordinator.continueBatch(batchID: batch.id, editor: editor)
        #expect(coordinator.activeBatchID == nil)
    }

    @Test func automaticRestorationDoesNotRestartAnExplicitlyRefusedBatch() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        coordinator.start(batchID: batch.id, editor: editor)
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .requestRefused })
        let restore = try #require(coordinator.resume(editor: editor, retryKnownJobs: false))
        await restore.value
        #expect(coordinator.activeBatchID == nil)
        #expect(coordinator.pausedBatches[batch.id]?.reason == .requestRefused)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == approved)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    private func texts(_ result: ToolResult) -> String {
        result.content.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined()
    }

    private func refuse(_ batch: GenerationBatch, editor: EditorViewModel) async throws {
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        coordinator.start(batchID: batch.id, editor: editor)
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .requestRefused })
    }

    @Test func aRefusedBatchStaysPausedAfterReopeningUntilTheUserContinues() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        try await refuse(batch, editor: editor)
        let detail = try #require(editor.generationBatchCoordinator.pausedBatches[batch.id]?.detail)

        let reopened = GenerationBatchCoordinator()
        reopened.catalogReadiness = {}
        reopened.providerActivation = { ProviderActivation() }
        let restore = try #require(reopened.resume(editor: editor))
        await restore.value
        #expect(reopened.activeBatchID == nil)
        let pause = try #require(reopened.pausedBatches[batch.id])
        #expect(pause.reason == .requestRefused && pause.detail == detail && !pause.needsNewRequests)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == approved)
        #expect(editor.generationLog.spendEvents.isEmpty)

        let authority = try GenerationExecutionAuthorityStore.live()
        reopened.continueBatch(batchID: batch.id, editor: editor)
        #expect(reopened.activeBatchID == batch.id && reopened.pausedBatches[batch.id] == nil)
        #expect(try authority.pause(projectKey: batch.payload.projectKey, batchID: batch.id) == nil)
        try #require(await waitUntil { reopened.activeBatchID == nil })
        reopened.cancelRemaining(batchID: batch.id, editor: editor)
        #expect(try authority.pause(projectKey: batch.payload.projectKey, batchID: batch.id) == nil)
    }

    @Test func anUnreadablePauseRecordStillHoldsTheBatch() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let authority = try GenerationExecutionAuthorityStore.live()
        let recorded = GenerationExecutionAuthorityStore.PauseRecord(reason: "requestRefused", detail: "Refused.", needsNewRequests: true)
        try authority.recordPause(recorded, projectKey: batch.payload.projectKey, batchID: batch.id)
        #expect(try authority.pause(projectKey: batch.payload.projectKey, batchID: batch.id) == recorded)
        let file = try #require(regularFiles(in: authority.root).first {
            $0.lastPathComponent == "pause.json" && $0.deletingLastPathComponent().lastPathComponent == batch.id
        })
        try Data("{".utf8).write(to: file)
        let reopened = GenerationBatchCoordinator()
        reopened.catalogReadiness = {}
        let restore = try #require(reopened.resume(editor: editor))
        await restore.value
        #expect(reopened.activeBatchID == nil && reopened.pausedBatches[batch.id]?.reason == .requestRefused)
    }

    @Test func aBatchPausedForTheHostKeepsItsReasonAfterReopening() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: dataRoot, label: "Native edit"))
        coordinator.start(batchID: batch.id, editor: editor)
        let paused = await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .hostBusy }
        editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease)
        try #require(paused)

        let reopened = GenerationBatchCoordinator()
        reopened.catalogReadiness = {}
        let restore = try #require(reopened.resume(editor: editor))
        await restore.value
        #expect(reopened.activeBatchID == nil && reopened.pausedBatches[batch.id]?.reason == .hostBusy)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func reopeningFollowsAcceptedJobsButHoldsUnsentRequestsWithoutAnyPauseRecord() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let first = batch.payload.items[0]
        _ = try GenerationBatchStore.update(approved, editor: editor) {
            try $0.beginSubmission(itemID: first.id, packageID: first.package.id, transactionID: "interrupted",
                placeholders: self.placeholders(first, transaction: "interrupted"), batch: batch)
        }
        let reopened = GenerationBatchCoordinator()
        reopened.catalogReadiness = {}
        let restore = try #require(reopened.resume(editor: editor))
        await restore.value
        #expect(reopened.pausedBatches[batch.id]?.reason == .unsent)
        try #require(await waitUntil {
            (try? GenerationBatchStore.load(id: batch.id, home: home))?.journal.executions.first?.state == .blocked && !reopened.hasCloseWork
        })
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.dropFirst().allSatisfy { $0.state == .queued })
        #expect(reopened.activeBatchID == nil && reopened.pausedBatches[batch.id]?.reason == .unsent)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func aCancellationDuringTheRefusalCheckIsNotOverwrittenByAPause() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        var checks = 0
        coordinator.outdatedCheck = { _, _, editor in
            checks += 1
            coordinator.cancelRemaining(batchID: batch.id, editor: editor)
            return false
        }
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        coordinator.start(batchID: batch.id, editor: editor)
        try #require(await waitUntil { checks == 1 && coordinator.activeBatchID == nil })
        #expect(coordinator.pausedBatches[batch.id] == nil)
        #expect(coordinator.snapshots.first { $0.batch.id == batch.id }?.journal.executions.allSatisfy { $0.state == .canceled } == true)
    }

    @Test func aRefusalThatNamesAnOutdatedRequestNeedsNoFurtherEvidence() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let package = batch.payload.items[0].package, check = editor.generationBatchCoordinator.outdatedCheck
        #expect(await check(GenerationRequestError.outdated("The reference path changed."), package, editor))
        #expect(await !check(GenerationRequestError.gate("No provider is connected."), package, editor))
    }

    @Test func requestsTheProjectHasOutgrownAreOfferedForPreparationAgain() async throws {
        let runtime = OrderRuntime()
        var readinessFailure: AgentStreamError? = .upstream("Sign in first.")
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false, runtimeAdapterFactory: { _ in runtime },
            runtimeReadinessOverride: { readinessFailure }, runtimeHostContextOverride: { .hostOwned(tools: []) })
        service.loadSessions(from: nil)
        let (root, editor, batch) = try await fixture(budget: 100, agentService: service)
        defer { service.cancel(); cleanup(root) }
        let home = try #require(editor.workingRoot)
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let brief = try #require(DataRootResolver.dataRoot(of: home)).appendingPathComponent(PipelineLayout.briefFile)
        try (Data(contentsOf: brief) + Data("\n# Changed after approval\n".utf8)).write(to: brief)
        try await refuse(batch, editor: editor)
        let coordinator = editor.generationBatchCoordinator
        #expect(coordinator.pausedBatches[batch.id]?.needsNewRequests == true)
        // No chat waits for this batch and it has no phase: without an agent to take the order nothing is withdrawn.
        coordinator.prepareAgain(batchID: batch.id, editor: editor)
        #expect(coordinator.pausedBatches[batch.id] != nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.allSatisfy { $0.state == .queued })
        readinessFailure = nil
        coordinator.prepareAgain(batchID: batch.id, editor: editor)
        #expect(coordinator.pausedBatches[batch.id] == nil)
        try #require(await waitUntil { runtime.orders.count == 1 })
        #expect(runtime.orders[0].contains(batch.id) && batch.payload.items.allSatisfy { runtime.orders[0].contains($0.id) })
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.allSatisfy { $0.state == .canceled })
    }

    @Test func preparingAgainAfterItsChatWasDeletedOrdersTheRequestsInAnotherChat() async throws {
        let runtime = OrderRuntime()
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false, runtimeAdapterFactory: { _ in runtime },
            runtimeReadinessOverride: { nil }, runtimeHostContextOverride: { .hostOwned(tools: []) })
        service.loadSessions(from: nil)
        let (root, editor, batch) = try await fixture(budget: 100, agentService: service)
        defer { service.cancel(); cleanup(root) }
        service.newChat()
        let chat = try #require(service.currentSessionId)
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        _ = try service.presentGenerationBatch(batch, recoveries: recoveries, origin: .inAppChat(sessionID: chat), editor: editor)
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        coordinator.outdatedCheck = { _, _, _ in true }
        #expect(await coordinator.approve(editor: editor, expectedBatchID: batch.id))
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.needsNewRequests == true })
        #expect(service.awaitsGenerationBatch(batch.id))
        service.deleteSession(chat)
        #expect(!service.awaitsGenerationBatch(batch.id))
        coordinator.prepareAgain(batchID: batch.id, editor: editor)
        #expect(coordinator.pausedBatches[batch.id] == nil)
        try #require(await waitUntil { runtime.orders.count == 1 })
        #expect(runtime.orders[0].contains(batch.id))
    }

    @Test func cancelingUnsentRequestsWhileAnAcceptedJobIsFollowedEndsThePause() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let first = batch.payload.items[0]
        _ = try GenerationBatchStore.update(approved, editor: editor) {
            try $0.beginSubmission(itemID: first.id, packageID: first.package.id, transactionID: "interrupted",
                placeholders: self.placeholders(first, transaction: "interrupted"), batch: batch)
        }
        let authority = try GenerationExecutionAuthorityStore.live(), projectKey = batch.payload.projectKey
        try authority.recordPause(.init(reason: "unsent", detail: "", needsNewRequests: false), projectKey: projectKey, batchID: batch.id)
        let reopened = editor.generationBatchCoordinator
        var pausedAtCancel = false
        reopened.catalogReadiness = { [weak reopened] in
            pausedAtCancel = reopened?.pausedBatches[batch.id]?.reason == .unsent
            reopened?.cancelRemaining(batchID: batch.id, editor: editor)
        }
        let restore = try #require(reopened.resume(editor: editor))
        await restore.value
        try #require(await waitUntil { pausedAtCancel && !reopened.hasCloseWork })
        #expect(reopened.pausedBatches[batch.id] == nil)
        #expect(try authority.pause(projectKey: projectKey, batchID: batch.id) == nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.map(\.state) == [.blocked, .canceled, .canceled])
    }

    @Test func thePausedBatchReachesTheAgentAndTheOpenProblems() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let service = editor.agentService
        service.newChat()
        service.isStreaming = true
        let origin = ToolCallOrigin.embeddedRuntime(chatSessionID: try #require(service.currentSessionId), runtimeGenerationID: UUID())
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        let marker = texts(try service.presentGenerationBatch(batch, recoveries: recoveries, origin: origin, editor: editor))
        service.messages = [AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "paused", content: [.text(marker)], isError: false)])]
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        #expect(coordinator.openProblems(projectID: editor.projectId).isEmpty)
        #expect(await coordinator.approve(editor: editor, expectedBatchID: batch.id))
        #expect(coordinator.pending == nil)
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .requestRefused })
        let sessionID = try #require(service.currentSessionId)
        let provider = service.currentWorkTime?.providerSeconds ?? 0, waited = service.currentWorkTime?.waitingSeconds ?? 0
        let pause = try #require(coordinator.pausedBatches[batch.id])

        let chat = service.messages.flatMap(\.blocks).compactMap { block -> String? in
            guard case .toolResult(_, let content, _) = block, case .text(let text)? = content.first else { return nil }
            return text
        }
        #expect(chat.count == 1 && chat[0].contains(pause.detail) && !chat[0].contains("waiting for native approval"))
        let reason = try #require(service.toolCallBlockReason(tool: .getTimeline, args: [:], origin: origin))
        #expect(reason.contains(pause.detail) && reason.contains("do not suggest a new chat or a restart"))
        #expect(service.toolCallBlockReason(tool: .getGenerationBatches, args: [:], origin: origin) == nil)

        let executor = ToolExecutor(editor: editor)
        let one = texts(try await executor.getGenerationBatches(editor, ["batchID": batch.id]))
        let every = texts(try await executor.getGenerationBatches(editor, [:]))
        let single = try #require(JSONSerialization.jsonObject(with: Data(one.utf8)) as? [String: Any])
        #expect(single["batch"] != nil && single["journal"] != nil)
        let all = try #require(JSONSerialization.jsonObject(with: Data(every.utf8)) as? [[String: Any]])
        let listed = try #require(all.first { $0["id"] as? String == batch.id })
        for value in [single, listed] {
            let paused = try #require(value["paused"] as? [String: Any])
            #expect(paused["reason"] as? String == "requestRefused" && paused["detail"] as? String == pause.detail)
        }

        let problem = try #require(coordinator.openProblems(projectID: editor.projectId).first)
        #expect(problem.isOpen && problem.detail.contains(pause.detail))

        service.isStreaming = false
        #expect(service.sessionAttention(for: sessionID) == .actionRequired)
        try await Task.sleep(for: .milliseconds(20))
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        #expect(service.currentWorkTime?.providerSeconds ?? 0 == provider)
        #expect(service.currentWorkTime?.waitingSeconds ?? 0 > waited)
    }

    @Test(arguments: [GenerationBatchCoordinator.Pause.Reason.hostBusy, .requestRefused])
    func aPausedBatchIsFoundByItsPhaseWithAReadableReason(_ reason: GenerationBatchCoordinator.Pause.Reason) async throws {
        let (root, editor, base) = try await fixture()
        defer { cleanup(root) }
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: base.payload.projectKey, phase: "bible", items: base.payload.items))
        let coordinator = editor.generationBatchCoordinator, projectID = base.payload.projectKey
        coordinator.record(.init(batch: batch, journal: try .init(approving: batch, authorityID: "fixture"), authorityAvailable: true))
        #expect(coordinator.pausedBatch(phase: "bible", projectID: projectID) == nil)
        coordinator.recordPause(batchID: batch.id, reason: reason, detail: "The light is wrong", message: "Fixture")
        let paused = try #require(coordinator.pausedBatch(phase: "bible", projectID: projectID))
        #expect(paused.snapshot.batch.id == batch.id && !paused.pause.explanation.isEmpty)
        #expect(paused.pause.explanation.contains("The light is wrong.") == (reason == .requestRefused))
        #expect(coordinator.pausedBatch(phase: "brief", projectID: projectID) == nil)
        #expect(!coordinator.hasResults(phase: "bible", projectID: projectID))
        coordinator.clearPause(batchID: batch.id)
        #expect(coordinator.pausedBatch(phase: "bible", projectID: projectID) == nil)
    }

    @Test func terminalCancellationResumesOtherApprovedWorkOnlyAfterTheHostLeaseEnds() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let other = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: batch.payload.projectKey,
            phase: batch.payload.phase, items: batch.payload.items))
        let otherApproved = try await GenerationBatchStore.approve(other, editor: editor)
        let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: dataRoot, label: "Other native edit"))
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease) }
        coordinator.start(batchID: batch.id, editor: editor, remainingBatchIDs: [other.id])
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .hostBusy })
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        await Task.yield()
        #expect(coordinator.activeBatchID == nil)
        #expect(try GenerationBatchStore.load(id: other.id, home: home) == otherApproved)
        editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease)
        try #require(await waitUntil { coordinator.activeBatchID == nil && coordinator.pausedBatches[other.id]?.reason == .requestRefused })
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.allSatisfy { $0.state == .canceled })
        #expect(try GenerationBatchStore.load(id: other.id, home: home) == otherApproved)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func asynchronousConsumeRefusalAndCancellationKeepTheirActualJournalStates() async throws {
        for canceled in [false, true] {
            let (root, editor, batch) = try await fixture()
            defer { cleanup(root) }
            let home = try #require(editor.workingRoot)
            let coordinator = editor.generationBatchCoordinator
            defer { coordinator.cancelForClose() }
            coordinator.providerActivation = { ProviderActivation() }
            editor.generationService.reconciliation.providerKey = { _ in nil }
            let approved = try await GenerationBatchStore.approve(batch, editor: editor)
            let item = batch.payload.items[0]
            let batchItem = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
            let reserved = try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
                target: item.package.payload.target, editor: editor, approvedPackage: item.package,
                requiresVerifiedCeiling: true, batchItem: batchItem, quoteLoader: { _, _ in GenerationPackageFixture.money() })
            let references = try await GenerationPackageInputs.restore(package: item.package, editor: editor)
            let authorization = GenerationAuthorization(transactionId: reserved.transactionId, target: reserved.target,
                estimate: reserved.estimate, projectMutationScope: reserved.projectMutationScope,
                compileRecipe: item.package.payload.generationInput.compileRecipe, referenceSnapshot: references,
                generationPackage: item.package, batchItem: batchItem)
            let parameters = try item.package.restoreParameters()
            var failed = false
            let placeholder = editor.generationService.generate(genInput: item.package.payload.generationInput,
                assetType: .image, placeholderDuration: 1, buildParams: { _ in parameters.parameters },
                preparedParameters: parameters, fileExtension: "png", projectURL: home, editor: editor,
                authorization: authorization, onFailure: { failed = true })
            if canceled { coordinator.cancelRemaining(batchID: batch.id, editor: editor) }
            await editor.generationService.waitForGeneration(placeholderId: placeholder)
            #expect(failed)
            let current = try GenerationBatchStore.load(id: batch.id, home: home)
            if canceled {
                #expect(current.journal.executions.allSatisfy { $0.state == .canceled })
                try coordinator.requireAfterGenerationWait(batchItem, placeholderID: placeholder, editor: editor)
                let asset = try #require(editor.mediaAssets.first { $0.id == placeholder })
                #expect(asset.generationStatus == .failed(MediaAsset.GenerationStatus.generationCanceledMessage))
                #expect(editor.generationLog.spendEvents.contains { $0.transactionId == reserved.transactionId && $0.kind == .released })
            } else {
                #expect(current.journal == approved.journal)
                #expect(throws: (any Error).self) {
                    try coordinator.requireAfterGenerationWait(batchItem, placeholderID: placeholder, editor: editor)
                }
                let asset = try #require(editor.mediaAssets.first { $0.id == placeholder })
                if case .failed(let reason) = asset.generationStatus {
                    #expect(reason.contains("approved provider and model are unavailable"))
                } else { Issue.record("The actual asynchronous consume refusal must fail its placeholder.") }
            }
            #expect(!editor.generationLog.spendEvents.contains { $0.kind == .submitted || $0.kind == .charged })
        }
    }

    @Test func canceledRestorationCannotReconcileOrStartItsLoadedApproval() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot)
        #expect(try GenerationBatchStore.all(home: home).contains {
            $0.batch.id == batch.id && $0.authorityAvailable && $0.journal.executions.allSatisfy { $0.state == .queued }
        })
        let restoration = GenerationBatchCoordinator()
        restoration.catalogReadiness = {}
        #expect(restoration.snapshots.isEmpty)
        let task = try #require(restoration.resume(editor: editor))
        task.cancel()
        await task.value
        #expect(restoration.snapshots.isEmpty)
        #expect(restoration.activeBatchID == nil)
        #expect(restoration.error == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
    }

    @Test func closingAfterRestorationHasStartedItsJobPreservesUnusedApproval() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot), coordinator = editor.generationBatchCoordinator
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let barrier = PendingQuoteFixture()
        let target = batch.payload.items[0].package.payload.target
        let pricing = try batch.payload.items[0].package.pricingInput()
        coordinator.catalogReadiness = { _ = await barrier.quote(target, pricing) }
        defer { barrier.finish(); coordinator.cancelForClose() }
        let restoration = try #require(coordinator.resume(editor: editor))
        await restoration.value
        #expect(coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .unsent)
        coordinator.continueBatch(batchID: batch.id, editor: editor)
        try #require(await waitUntil { barrier.didStart && coordinator.activeBatchID == batch.id })
        #expect(coordinator.hasCloseWork)
        #expect(coordinator.snapshots.contains { $0.batch.id == batch.id && $0.authorityAvailable })
        let closing = coordinator.cancelForClose()
        let repeated = coordinator.cancelForClose()
        barrier.finish()
        await closing.value
        await repeated.value
        #expect(!coordinator.hasCloseWork)
        #expect(coordinator.activeBatchID == nil)
        #expect(coordinator.error == nil)
        #expect(coordinator.pausedBatches.isEmpty)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == approved)
        #expect(editor.generationLog.spendEvents.isEmpty && editor.mediaAssets.isEmpty)
    }

    private func regularFiles(in root: URL) throws -> [URL] {
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var result: [URL] = []
        for case let file as URL in files where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            result.append(file)
        }
        return result
    }

    @Test func closeCancelsAndDrainsAnActualPricingPreparationBeforePublication() async throws {
        let (root, editor, priced) = try await fixture()
        defer { cleanup(root) }
        let original = priced.payload.items[0]
        let package = try original.package.replacingPricing(estimate: nil, failure: .init(reason: .exchangeRateUnavailable,
            provider: nil, endpoint: "fixture://ecb", detail: "Controlled quote wait"))
        let inputs = try await GenerationPackageInputs.restore(package: original.package, editor: editor)
        try await GenerationPackageInputs.persist(package: package, snapshot: inputs, editor: editor)
        let item = GenerationBatch.Item(id: original.id, purpose: original.purpose, package: package)
        let batch = try GenerationBatch(payload: .init(nonce: priced.payload.nonce, projectKey: priced.payload.projectKey,
            phase: priced.payload.phase, items: [item], requestSHA256: priced.payload.requestSHA256))
        let coordinator = editor.generationBatchCoordinator, barrier = CancellationQuoteFixture()
        try coordinator.present(batch, recoveries: [item.id: GenerationBatchRecovery(options: []) { _, _ in package }])
        let home = try #require(editor.workingRoot)
        let files = try regularFiles(in: home)
        var before: [String: Data] = [:]
        for file in files {
            before[file.path] = try Data(contentsOf: file)
        }
        let preparation = Task { await coordinator.retryPricing(editor: editor, quoteLoader: { _, _ in try await barrier.quote() }) }
        defer { preparation.cancel(); barrier.finish(); coordinator.cancelForClose() }
        try #require(await waitUntil { barrier.didStart && coordinator.isRecovering })
        #expect(coordinator.hasCloseWork)
        await coordinator.cancelForClose().value
        await preparation.value
        #expect(barrier.didCancel)
        #expect(!coordinator.hasCloseWork && !coordinator.isRecovering)
        #expect(coordinator.pending == batch && coordinator.error == nil)
        for (path, bytes) in before { #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes) }
        let after = try regularFiles(in: home)
        var paths = Set<String>()
        for file in after { paths.insert(file.path) }
        #expect(paths == Set(before.keys))
        #expect(editor.generationLog.spendEvents.isEmpty && editor.mediaAssets.isEmpty)
    }

    @Test func committedQuitCannotStartNewWorkAfterItsDrainHasCompleted() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        try coordinator.present(batch, recoveries: recoveries)
        await coordinator.preflight(editor: editor, expectedBatchID: batch.id)
        try #require(coordinator.canApprovePending)
        await coordinator.cancelForClose(preventNewWork: true).value
        #expect(!coordinator.hasCloseWork && !coordinator.canApprovePending)
        await coordinator.approve(editor: editor, expectedBatchID: batch.id)
        #expect(coordinator.pending == batch && coordinator.activeBatchID == nil)
        #expect(coordinator.resume(editor: editor) == nil)
        let home = try #require(editor.workingRoot)
        #expect(try GenerationBatchStore.all(home: home).isEmpty)
        #expect(editor.generationLog.spendEvents.isEmpty && editor.mediaAssets.isEmpty)
    }

    @Test func closeCancelsTheOwnedContinuationWithoutWaitingForAForeignPhase() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let lease = try #require(editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: dataRoot, label: "Unrelated native edit"))
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: dataRoot, id: lease) }
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        try #require(coordinator.hasCloseWork)
        await Task.yield()
        let close = coordinator.cancelForClose()
        var drained = false
        let observer = Task { await close.value; drained = true }
        defer { observer.cancel() }
        for _ in 0..<200 {
            if drained { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(drained)
        #expect(editor.pipelinePhaseRunCoordinator.holdsMutation(projectRoot: dataRoot, id: lease))
        #expect(!coordinator.hasCloseWork)
    }

    @Test func acceptedHTTPFixtureReceiptAfterCloseIsDurableWithoutProjectByteChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-close-receipt-\(UUID()).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        defer { cleanup(root) }
        let editor = EditorViewModel()
        editor.projectURL = root
        let endpoint = "fal-ai/gemini-25-flash-image/edit"
        let (generation, package) = try await GenerationPackageFixture.prepare(editor: editor, endpoint: endpoint)
        try await GenerationPackageInputs.persist(package: package, snapshot: try #require(generation.references), editor: editor)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey,
            phase: nil, items: [.init(id: UUID().uuidString, purpose: "HTTP acceptance fixture only", package: package)]))
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot), item = batch.payload.items[0], transaction = UUID().uuidString
        let target = package.payload.target
        let reservation = GenerationSpendEvent(transactionId: transaction, kind: .reserved, model: target.modelId,
            provider: target.provider, transport: target.transport, endpoint: target.endpoint, money: package.payload.estimate)
        let submitting = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
        }
        let authorization = GenerationAuthorization(transactionId: transaction, target: target, estimate: package.payload.estimate,
            projectMutationScope: try GenerationProjectMutationScope(projectHome: home, editor: editor), generationPackage: package,
            batchItem: .init(batchID: batch.id, itemID: item.id))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AcceptedRequestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let requestID = try await FalClient(apiKey: "unit-no-key", session: session).submit(endpoint: endpoint,
            inputBody: JSONSerialization.data(withJSONObject: ["prompt": package.payload.generationInput.prompt]))
        let lifetime = GenerationBatchExecutionLifetime()
        lifetime.abandon()
        func projectBytes() throws -> [String: Data] {
            let files = try #require(FileManager.default.enumerator(at: home, includingPropertiesForKeys: [.isRegularFileKey]))
            var result: [String: Data] = [:]
            for case let file as URL in files where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[file.path] = try Data(contentsOf: file)
            }
            return result
        }
        let before = try projectBytes()
        let beforeLog = editor.generationLog
        let recorded = GenerationBatchExecutionLifetime.$current.withValue(lifetime) {
            editor.generationService.markSubmitted(authorization: authorization, providerRequestId: requestID, resumable: true, editor: editor)
        }
        #expect(recorded)
        #expect(editor.generationLog == beforeLog)
        #expect(try projectBytes() == before)
        let projectJournal = home.appendingPathComponent("generation-batches/\(batch.id)/journal.json")
        #expect(try JSONDecoder().decode(GenerationBatchJournal.self, from: Data(contentsOf: projectJournal)) == submitting.journal)
        let authority = try GenerationExecutionAuthorityStore.live().load(projectKey: batch.payload.projectKey, batchID: batch.id)
        #expect(authority.journal.executions[0].state == .running)
        #expect(authority.journal.executions[0].providerRequestID == requestID)
        #expect(authority.spendEvents.filter { $0.kind == .submitted }.map(\.providerRequestId) == [requestID])
        let idempotent = GenerationBatchExecutionLifetime.$current.withValue(lifetime) {
            editor.generationService.markSubmitted(authorization: authorization, providerRequestId: requestID, resumable: true, editor: editor)
        }
        #expect(idempotent)
        #expect(try projectBytes() == before)
        #expect(try GenerationExecutionAuthorityStore.live().load(projectKey: batch.payload.projectKey, batchID: batch.id) == authority)
    }

    @Test func explicitContinuationRechecksCancellationAndHostAuthority() async throws {
        let (root, editor, batch) = try await fixture(budget: 100)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let coordinator = editor.generationBatchCoordinator
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        #expect(coordinator.continuation(for: approved) == .queuedRequests)
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        coordinator.continueBatch(batchID: batch.id, editor: editor)
        #expect(coordinator.activeBatchID == nil)
        let canceled = try GenerationBatchStore.load(id: batch.id, home: home)
        #expect(canceled.journal.executions.allSatisfy { $0.state == .canceled })
        #expect(coordinator.continuation(for: canceled) == nil)
        let second = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: batch.payload.projectKey,
            phase: nil, items: batch.payload.items))
        let secondApproved = try await GenerationBatchStore.approve(second, editor: editor)
        #expect(coordinator.canContinue(secondApproved, editor: editor))
        let authority = try GenerationExecutionAuthorityStore.live()
        try authority.removeForTesting(projectKey: batch.payload.projectKey, batchID: second.id)
        coordinator.continueBatch(batchID: second.id, editor: editor)
        #expect(coordinator.activeBatchID == nil)
        let historyOnly = try GenerationBatchStore.load(id: second.id, home: home)
        #expect(!historyOnly.authorityAvailable)
        #expect(coordinator.continuation(for: historyOnly) == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
    }

    @Test func ambiguousSubmissionIsNotOfferedAsAnUnsentRequest() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0]
        let submitting = try GenerationBatchStore.update(approved, editor: editor) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: "uncertain",
                placeholders: placeholders(item, transaction: "uncertain"), batch: batch)
            $0.cancelRemaining()
        }
        let coordinator = editor.generationBatchCoordinator
        #expect(coordinator.continuation(for: submitting) == nil)
        coordinator.continueBatch(batchID: batch.id, editor: editor)
        #expect(coordinator.activeBatchID == nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == submitting)
        let blocked = try GenerationBatchStore.update(submitting, editor: editor) {
            try $0.stop(itemID: item.id, state: .blocked, detail: "No provider receipt was saved")
        }
        #expect(coordinator.continuation(for: blocked) == nil)
        coordinator.continueBatch(batchID: batch.id, editor: editor)
        #expect(coordinator.activeBatchID == nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == blocked)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    /// A one-item batch whose provider job is recorded and running.
    private func runningJob(_ requestID: String, outputs: Int = 1) async throws -> (root: URL, editor: EditorViewModel, authorization: GenerationAuthorization) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-running-\(UUID()).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        let editor = EditorViewModel()
        editor.projectURL = root
        let (generation, single) = try await GenerationPackageFixture.prepare(editor: editor, endpoint: "fal-ai/gemini-25-flash-image/edit")
        var fields = try #require(JSONSerialization.jsonObject(with: GenerationPackageV1.canonicalData(single.payload)) as? [String: Any])
        fields["outputCount"] = outputs
        var parameters = try #require(JSONSerialization.jsonObject(with: Data(single.payload.requestParametersJSON.utf8)) as? [String: Any])
        parameters["numImages"] = outputs
        fields["requestParametersJSON"] = String(decoding: try JSONSerialization.data(withJSONObject: parameters,
            options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        let package = try GenerationPackageV1(payload: JSONDecoder().decode(GenerationPackageV1.Payload.self,
            from: JSONSerialization.data(withJSONObject: fields)))
        try await GenerationPackageInputs.persist(package: package, snapshot: try #require(generation.references), editor: editor)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey,
            phase: nil, items: [.init(id: UUID().uuidString, purpose: "Recorded job", package: package)]))
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0], batchItem = GenerationBatchAuthorization(batchID: batch.id, itemID: batch.payload.items[0].id)
        let ceiling = try #require(package.payload.estimate)
        let reserved = try await GenerationBudgetGuard.authorize(input: package.pricingInput(), target: package.payload.target,
            editor: editor, approvedPackage: package, requiresVerifiedCeiling: true, batchItem: batchItem, quoteLoader: { _, _ in ceiling })
        let transaction = try #require(reserved.transactionId)
        let reservation = try #require(editor.generationLog.spendEvents.first { $0.transactionId == transaction })
        _ = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
        }
        let authorization = GenerationAuthorization(transactionId: transaction, target: reserved.target, estimate: reserved.estimate,
            projectMutationScope: reserved.projectMutationScope, generationPackage: package, batchItem: batchItem)
        #expect(editor.generationService.markSubmitted(authorization: authorization, providerRequestId: requestID, resumable: true, editor: editor))
        return (root, editor, authorization)
    }

    private func stored(_ authorization: GenerationAuthorization, _ editor: EditorViewModel) throws -> GenerationBatchStore.Snapshot {
        try GenerationBatchStore.load(id: #require(authorization.batchItem).batchID, home: #require(editor.workingRoot))
    }

    @Test("only a confirmed end closes a job; an unread result stays resumable",
          arguments: [("confirmed", GenerationBatchJournal.State.failed), ("unread", .blocked), ("unclear", .blocked)])
    func aFailedJobIsClosedAtOnce(outcome: String, expected: GenerationBatchJournal.State) async throws {
        let (root, editor, authorization) = try await runningJob("job-" + outcome)
        defer { cleanup(root) }
        let error: any Error = switch outcome {
        case "confirmed": ProviderRunEndedError(message: "provider stopped")
        case "unread": ProviderRunEndedError(message: "result not readable", resultUnread: true)
        default: URLError(.timedOut)
        }
        editor.generationService.failSubmittedJob([], error.localizedDescription, after: error, authorization: authorization,
            editor: editor, onFailure: nil)
        try await #require(authorization.batchItem).settle(editor: editor)
        let ended = try stored(authorization, editor)
        #expect(ended.journal.executions[0].state == expected)
        #expect(editor.generationBatchCoordinator.continuation(for: ended) == (expected == .blocked ? .recordedJobs : nil))
        let shown = GenerationBatchPresentation(snapshot: ended, facts: nil, progresses: false, library: [])
        #expect((shown.waiting == nil) == (expected == .failed))
    }

    @Test("a partly refused request stays open until the provider confirms the end of its other jobs", arguments: [true, false])
    func aPartRefusalKeepsTheRunOpen(ended: Bool) async throws {
        let (root, editor, authorization) = try await runningJob("job-one")
        defer { cleanup(root) }
        let transaction = try #require(authorization.transactionId)
        editor.generationService.refusedTransactions.insert(transaction)
        if ended { editor.generationService.markFinished(authorization: authorization, editor: editor) }
        try await #require(authorization.batchItem).settle(editor: editor)
        let execution = try stored(authorization, editor).journal.executions[0]
        #expect(execution.state == (ended ? .failed : .blocked))
        #expect(execution.refusal == .refused)
    }

    @Test("a request that started several jobs keeps every job ID")
    func everyAcceptedJobIsKept() async throws {
        let (root, _, batch) = try await fixture()
        defer { cleanup(root) }
        let item = batch.payload.items[0]
        func journal(_ jobIDs: [String]) throws -> GenerationBatchJournal {
            var journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
            try journal.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: "one",
                placeholders: placeholders(item, transaction: "one"), batch: batch)
            try journal.recordProviderRequest(itemID: item.id, transactionID: "one", requestID: "job-a", jobIDs: jobIDs)
            return journal
        }
        let several = try journal(["job-a", "job-b"])
        try several.validate(batch: batch)
        #expect(several.executions[0].providerJobIDs == ["job-a", "job-b"])
        // A single job writes no new field, so older journals keep their bytes.
        let single = try GenerationPackageV1.canonicalData(try journal(["job-a"]))
        #expect(!String(decoding: single, as: UTF8.self).contains("providerJobIDs"))
        let foreign = try journal(["job-b", "job-c"])
        #expect(throws: (any Error).self) { try foreign.validate(batch: batch) }
    }

    @Test("a resumed job takes the provider's final answer into the journal",
          arguments: [("job-failed", GenerationBatchJournal.State.failed), ("job-rejected", .failed), ("job-empty", .failed), ("job-unread", .blocked)])
    func aResumedJobThatEndedIsNotAskedAgain(requestID: String, expected: GenerationBatchJournal.State) async throws {
        let (root, editor, authorization) = try await runningJob(requestID)
        defer { cleanup(root) }
        let batchItem = try #require(authorization.batchItem)
        _ = try GenerationBatchStore.update(stored(authorization, editor), editor: editor) {
            try $0.stop(itemID: batchItem.itemID, state: .blocked, detail: "The status could not be read.")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordedJobURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "unit-no-key" },
            falCharge: { _, _, _ in nil })
        try await editor.generationService.resumeBatchJob(batchItem, editor: editor)
        let ended = try stored(authorization, editor)
        #expect(ended.journal.executions[0].state == expected)
        #expect(editor.generationBatchCoordinator.continuation(for: ended) == (expected == .blocked ? .recordedJobs : nil))
    }

    @Test func aFailedResumeKeepsTheResultAlreadyDelivered() async throws {
        let (root, editor, authorization) = try await runningJob("job-failed", outputs: 2)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot), batchItem = try #require(authorization.batchItem)
        let planned = try stored(authorization, editor).journal.executions[0].placeholders
        guard case .project(let path) = planned[0].source else { Issue.record("Expected a project output"); return }
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("delivered picture".utf8).write(to: url)
        let delivered = MediaAsset(entry: planned[0], resolvedURL: url)
        editor.mediaAssets.append(delivered)
        try await GenerationBatchOutput.record(asset: delivered, authorization: batchItem, editor: editor)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordedJobURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "unit-no-key" },
            falCharge: { _, _, _ in nil })

        try await editor.generationService.resumeBatchJob(batchItem, editor: editor)
        #expect(delivered.generationStatus == .none)
        let missing = try #require(editor.mediaAssets.first { $0.id == planned[1].id })
        #expect(missing.generationStatus.isFailed)
    }

    @Test func aFailedDownloadIsRecordedAsAnExistingResult() async throws {
        let (root, editor, authorization) = try await runningJob("job-download")
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        for entry in try stored(authorization, editor).journal.executions[0].placeholders {
            let asset = MediaAsset(entry: entry, resolvedURL: home.appendingPathComponent("missing.png"))
            asset.pendingDownloadURL = URL(string: "https://output.invalid/result.png")
            asset.generationStatus = .failed("The connection was lost.")
            editor.mediaAssets.append(asset)
        }
        try await #require(authorization.batchItem).settle(editor: editor)
        let execution = try stored(authorization, editor).journal.executions[0]
        #expect(execution.state == .blocked)
        #expect(execution.detail == "The result exists; only its download failed: The connection was lost.")
    }

    @Test("a delivered result survives failed downloads and reopening, and is saved once it arrives")
    func aDeliveredResultIsNeverLost() async throws {
        let (root, editor, authorization) = try await runningJob("job-delivered")
        let projectKey = try #require(editor.projectId), home = try #require(editor.workingRoot)
        let addresses = AppPaths.pendingGenerationDownloads.appendingPathComponent(projectKey)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordedJobURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: addresses)
            cleanup(root)
        }
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "unit-no-key" },
            falCharge: { _, _, _ in nil })
        let batchItem = try #require(authorization.batchItem)
        let page = Data("<html>Service unavailable</html>".utf8)
        RecordedJobURLProtocol.download.answer = (503, page)
        try await editor.generationService.resumeBatchJob(batchItem, editor: editor)
        let placeholder = try stored(authorization, editor).journal.executions[0].placeholders[0]
        guard case .project(let path) = placeholder.source else { Issue.record("Expected a project output"); return }
        let destination = home.appendingPathComponent(path)

        func asset() throws -> MediaAsset { try #require(editor.mediaAssets.first { $0.id == placeholder.id }) }
        #expect(try asset().hasFailedDownload)
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        // Reopened: the media manifest holds finished items only.
        editor.mediaAssets.removeAll()
        GenerationPendingDownload.restore([try stored(authorization, editor)], editor: editor)
        #expect(try asset().hasFailedDownload)
        #expect(try asset().url.standardizedFileURL == destination.standardizedFileURL)
        let kept = try FileManager.default.contentsOfDirectory(at: addresses, includingPropertiesForKeys: nil)
        #expect(kept.count == 1)
        #expect(try FileManager.default.attributesOfItem(atPath: kept[0].path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: addresses.path)[.posixPermissions] as? Int == 0o700)

        // An error page that calls itself a success is no picture either.
        RecordedJobURLProtocol.download.answer = (200, page)
        editor.generationService.retryDownloads([try asset()], editor: editor)
        #expect(await waitUntil { (try? asset().hasFailedDownload) == true })
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        let picture = root.deletingLastPathComponent().appendingPathComponent("ngv-picture-\(UUID()).png")
        try ProductionFramesFixture.writeImage(width: 320, to: picture)
        defer { try? FileManager.default.removeItem(at: picture) }
        let bytes = try Data(contentsOf: picture)
        RecordedJobURLProtocol.download.answer = (200, bytes)
        editor.generationService.retryDownloads([try asset()], editor: editor)
        #expect(await waitUntil { (try? GenerationBatchStore.recordedState(of: batchItem, editor: editor)) == .complete })
        #expect(try asset().generationStatus == .none)
        #expect(try Data(contentsOf: asset().url) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: addresses.path).isEmpty)
    }

    @Test("a job finished with fewer results keeps them, counts the rest as failed and is closed",
          arguments: [(false, false), (true, false), (true, true)])
    func aPartlyDeliveredJobIsClosed(firstDownloadFails: Bool, reopened: Bool) async throws {
        let (root, editor, authorization) = try await runningJob("job-delivered", outputs: 2)
        let home = try #require(editor.workingRoot)
        let addresses = AppPaths.pendingGenerationDownloads.appendingPathComponent(try #require(editor.projectId))
        let picture = root.deletingLastPathComponent().appendingPathComponent("ngv-picture-\(UUID()).png")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordedJobURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: addresses)
            try? FileManager.default.removeItem(at: picture)
            cleanup(root)
        }
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "unit-no-key" },
            falCharge: { _, _, _ in nil })
        try ProductionFramesFixture.writeImage(width: 320, to: picture)
        let bytes = try Data(contentsOf: picture)
        let batchItem = try #require(authorization.batchItem)
        let planned = try stored(authorization, editor).journal.executions[0].placeholders.map(\.id)
        func asset(_ index: Int) throws -> MediaAsset { try #require(editor.mediaAssets.first { $0.id == planned[index] }) }

        RecordedJobURLProtocol.download.answer = firstDownloadFails ? (503, Data()) : (200, bytes)
        try await editor.generationService.resumeBatchJob(batchItem, editor: editor)
        if firstDownloadFails {
            // The paid result still exists at the provider, so the job stays open.
            let open = try stored(authorization, editor).journal.executions[0]
            #expect(open.state == .blocked && open.outputAssetIDs.isEmpty)
            #expect(open.detail?.hasPrefix("The result exists; only its download failed") == true)
            #expect(open.undeliveredAssetIDs == [planned[1]])
            if reopened {
                // The media manifest holds finished items only.
                editor.mediaAssets.removeAll()
                GenerationPendingDownload.restore([try stored(authorization, editor)], editor: editor)
            }
            RecordedJobURLProtocol.download.answer = (200, bytes)
            editor.generationService.retryDownloads([try asset(0)], editor: editor)
            #expect(await waitUntil { (try? GenerationBatchStore.recordedState(of: batchItem, editor: editor)) == .complete })
        }
        let ended = try stored(authorization, editor)
        let execution = ended.journal.executions[0]
        #expect(execution.state == .complete)
        #expect(execution.outputAssetIDs == [planned[0]])
        #expect(execution.detail == "The provider delivered 1 of 2 results. The others failed.")
        #expect(editor.generationBatchCoordinator.continuation(for: ended) == nil)
        #expect(try Data(contentsOf: asset(0).url) == bytes)
        if !reopened { #expect(try asset(1).generationStatus.isFailed && !asset(1).hasFailedDownload) }
        #expect(try GenerationBatchStore.all(home: home).first?.journal == ended.journal)
        let shown = GenerationBatchPresentation(snapshot: ended, facts: nil, progresses: false, library: Set(planned))
        #expect(shown.waiting == nil)
        #expect(shown.tiles[0].outputs == [planned[0]])
        #expect(shown.tiles[0].stateLabel == "1 of 2 results delivered")
        await #expect(throws: (any Error).self) { try await editor.generationService.resumeBatchJob(batchItem, editor: editor) }
    }

    @Test("a delivered result deleted by the user does not come back; undo brings its address back")
    func aDeletedResultStaysDeleted() async throws {
        let (root, editor, authorization) = try await runningJob("job-deleted")
        let addresses = AppPaths.pendingGenerationDownloads.appendingPathComponent(try #require(editor.projectId))
        defer {
            try? FileManager.default.removeItem(at: addresses)
            cleanup(root)
        }
        let home = try #require(editor.workingRoot), url = try #require(URL(string: "https://output.invalid/result.png"))
        let entry = try stored(authorization, editor).journal.executions[0].placeholders[0]
        let asset = MediaAsset(entry: entry, resolvedURL: home.appendingPathComponent(Project.mediaDirectoryName + "/result.png"))
        asset.pendingDownloadURL = url
        asset.generationStatus = .failed("The connection was lost.")
        editor.mediaAssets.append(asset)
        GenerationPendingDownload.keep(asset, at: url, editor: editor)
        let before = editor.mediaLibraryUndoSnapshot()
        editor.deleteMediaAssets(ids: [asset.id])
        GenerationPendingDownload.restore([try stored(authorization, editor)], editor: editor)
        #expect(!editor.mediaAssets.contains { $0.id == asset.id })
        editor.applyMediaLibrarySnapshot(before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: addresses.path).count == 1)
    }

    @Test("recording a failure reads none of the finished files of its batch")
    func aFailureDoesNotVerifyFinishedOutputs() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot)
        let finished = batch.payload.items[0], failing = batch.payload.items[1]
        let entries = placeholders(finished, transaction: "finished")
        _ = try GenerationBatchStore.update(approved, editor: editor) {
            try $0.beginSubmission(itemID: finished.id, packageID: finished.package.id, transactionID: "finished", placeholders: entries, batch: batch)
            try $0.recordProviderRequest(itemID: finished.id, transactionID: "finished", requestID: "job-finished", resumable: true)
            try $0.beginSubmission(itemID: failing.id, packageID: failing.package.id, transactionID: "failing",
                placeholders: placeholders(failing, transaction: "failing"), batch: batch)
            try $0.recordProviderRequest(itemID: failing.id, transactionID: "failing", requestID: "job-failing", resumable: true)
        }
        guard case .project(let path) = entries[0].source else { Issue.record("Expected a project output"); return }
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("finished output".utf8).write(to: url)
        let asset = MediaAsset(entry: entries[0], resolvedURL: url)
        editor.mediaAssets.append(asset)
        try await GenerationBatchOutput.record(asset: asset, authorization: .init(batchID: batch.id, itemID: finished.id), editor: editor)
        // Any check of this file would refuse it.
        try Data("replaced".utf8).write(to: url)

        let item = GenerationBatchAuthorization(batchID: batch.id, itemID: failing.id)
        try item.recordFailure(detail: "The provider refused this request.", editor: editor)
        try await item.settle(editor: editor)
        let shown = try #require(editor.generationBatchCoordinator.snapshots.first { $0.batch.id == batch.id })
        #expect(shown.journal.executions.map(\.state) == [.running, .failed, .queued])
        let journal = home.appendingPathComponent("generation-batches/\(batch.id)/journal.json")
        #expect(try JSONDecoder().decode(GenerationBatchJournal.self, from: Data(contentsOf: journal)) == shown.journal)
    }

    @Test func recordedSubmissionReceiptOffersOnlyStatusContinuation() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0]
        let batchItem = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
        let ceiling = try #require(item.package.payload.estimate)
        let reserved = try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
            target: item.package.payload.target, editor: editor, approvedPackage: item.package,
            requiresVerifiedCeiling: true, batchItem: batchItem, quoteLoader: { _, _ in ceiling })
        let transaction = try #require(reserved.transactionId)
        let reservation = try #require(editor.generationLog.spendEvents.first { $0.transactionId == transaction })
        let submitting = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
            $0.cancelRemaining()
        }
        #expect(editor.generationBatchCoordinator.continuation(for: submitting, editor: editor) == nil)
        let authorization = GenerationAuthorization(transactionId: transaction, target: reserved.target,
            estimate: reserved.estimate, projectMutationScope: reserved.projectMutationScope,
            generationPackage: item.package, batchItem: batchItem)
        try editor.recordSpendEvent(authorization: authorization, kind: .submitted,
            providerRequestId: "recorded-provider-job", providerRequestResumable: true, money: ceiling)
        #expect(editor.generationBatchCoordinator.continuation(for: submitting, editor: editor) == .recordedJobs)
        #expect(editor.generationBatchCoordinator.continuation(for: submitting) == nil)
        #expect(editor.generationBatchCoordinator.activeBatchID == nil)
    }

    @Test func reviewProjectionGroupsAndNumbersOneThirteenAndFiftyItems() async throws {
        let (root, _, fixtureBatch) = try await fixture()
        defer { cleanup(root) }
        let package = fixtureBatch.payload.items[0].package
        let thirteenPurposes = [
            "Character Mara — front",
            "Character Mara — profile",
            "Ensemble Band — wide",
            "Location Rooftop — dusk",
            "Location Stairwell — landing",
            "Prop Microphone — hero",
            "Prop Cassette recorder — continuity",
            "Look Lighting anchor",
            "Character Drummer — front",
            "Character Guitarist — front",
            "Location Corridor — long lens",
            "Prop Silver lighter — insert",
            "Unclassified texture study",
        ]
        for count in [1, 13, 50] {
            let purposes = (0..<count).map { thirteenPurposes[$0 % thirteenPurposes.count] }
            let batch = try GenerationBatch(payload: .init(
                nonce: UUID(),
                projectKey: package.payload.binding.projectKey,
                phase: nil,
                items: purposes.map {
                    .init(id: UUID().uuidString, purpose: $0, package: package)
                }
            ))
            let projection = GenerationBatchReviewProjection(
                batch: batch,
                modelName: { _ in "Fixture image" }
            )
            #expect(projection.itemCount == count)
            #expect(projection.sections.flatMap(\.items).count == count)
            #expect(projection.sections.flatMap(\.items).map(\.manifestIndex).sorted() == Array(0..<count))
            #expect(projection.routes == [
                .init(id: projection.routes[0].id, label: "Fixture image · fal.ai API", count: count),
            ])
            #expect(projection.commonOutputCount == 1)
            #expect(projection.commonDestinationLabel == "Media library")
            #expect(projection.totalEUR == batch.totalEUR)
            #expect(projection.unknownPriceCount == 0)
        }
        let thirteen = try GenerationBatch(payload: .init(
            nonce: UUID(),
            projectKey: package.payload.binding.projectKey,
            phase: nil,
            items: thirteenPurposes.map {
                .init(id: UUID().uuidString, purpose: $0, package: package)
            }
        ))
        let projection = GenerationBatchReviewProjection(
            batch: thirteen,
            modelName: { _ in "Fixture image" }
        )
        #expect(projection.sections.map(\.group) == [.character, .ensemble, .location, .prop, .look, .other])
        #expect(projection.sections.first(where: { $0.group == .character })?.items.map(\.manifestIndex) == [0, 1, 8, 9])
        #expect(try GenerationBatch(payload: thirteen.payload) == thirteen)
    }

    @Test func recoveryBlocksApprovalButNeverRemoveOrDecline() {
        let controls = GenerationBatchReviewControls(
            hasVerifiedTotal: true,
            hasRetryablePricingFailure: true,
            isCommitting: false,
            isRecovering: true
        )
        #expect(controls.canEdit)
        #expect(!controls.canRetryPricing)
        #expect(!controls.canApprove)
        #expect(!controls.canApproveWithoutEstimate)
        let committing = GenerationBatchReviewControls(
            hasVerifiedTotal: true,
            hasRetryablePricingFailure: false,
            isCommitting: true,
            isRecovering: false
        )
        #expect(!committing.canEdit)
        #expect(!committing.canApprove)
    }

    @Test func unresolvedInputsBlockBothApprovalPathsRegardlessOfPrice() {
        for priced in [false, true] {
            let controls = GenerationBatchReviewControls(hasVerifiedTotal: priced,
                hasRetryablePricingFailure: false, isCommitting: false,
                isRecovering: false, referencesReady: false)
            #expect(!controls.canApprove)
            #expect(!controls.canApproveWithoutEstimate)
            #expect(controls.canEdit)
        }
    }

    @Test func removingARecoveringUnknownItemKeepsThePricedRemainderAtomic() async throws {
        let (root, editor, pricedBatch) = try await fixture()
        defer { cleanup(root) }
        let first = pricedBatch.payload.items[0]
        let unpriced = try first.package.replacingPricing(
            estimate: nil,
            failure: .init(
                reason: .priceQueryUnavailable,
                provider: first.package.payload.target.provider,
                endpoint: first.package.payload.target.endpoint,
                detail: "fixture pricing outage"
            )
        )
        let snapshot = try await GenerationPackageInputs.restore(package: first.package, editor: editor)
        try await GenerationPackageInputs.persist(package: unpriced, snapshot: snapshot, editor: editor)
        let batch = try pricedBatch.replacingPackage(itemID: first.id, with: unpriced)
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        try editor.generationBatchCoordinator.present(batch, recoveries: recoveries)
        let quote = PendingQuoteFixture()
        let retry = Task { @MainActor in
            await editor.generationBatchCoordinator.retryPricing(
                editor: editor,
                quoteLoader: quote.quote
            )
        }
        try #require(await waitUntil { quote.didStart })
        #expect(editor.generationBatchCoordinator.recoveringItemIDs.contains(first.id))
        editor.generationBatchCoordinator.remove(itemID: first.id, editor: editor)
        let reduced = try #require(editor.generationBatchCoordinator.pending)
        #expect(reduced.id != batch.id)
        #expect(reduced.payload.items.count == 2)
        #expect(reduced.totalEUR == 0.50)
        #expect(!editor.generationBatchCoordinator.recoveringItemIDs.contains(first.id))
        quote.finish()
        await retry.value
        #expect(editor.generationBatchCoordinator.pending == reduced)
        #expect(editor.generationBatchCoordinator.error == nil)
        #expect(!editor.generationBatchCoordinator.isRecovering)
    }

    @Test func removingTheLastItemResolvesWithoutAnEmptyManifest() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let item = batch.payload.items[0]
        let single = try GenerationBatch(payload: .init(
            nonce: batch.payload.nonce,
            projectKey: batch.payload.projectKey,
            phase: batch.payload.phase,
            items: [item],
            requestSHA256: batch.payload.requestSHA256
        ))
        let recovery = GenerationBatchRecovery(options: []) { _, _ in item.package }
        try editor.generationBatchCoordinator.present(single, recoveries: [item.id: recovery])
        editor.generationBatchCoordinator.remove(itemID: item.id, editor: editor)
        #expect(editor.generationBatchCoordinator.pending == nil)
        #expect(!editor.generationBatchCoordinator.isRecovering)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test(arguments: [false, true])
    func declineResolvesImmediatelyWhilePricingRecoveryFinishesInTheBackground(requestsRevision: Bool) async throws {
        let (root, editor, pricedBatch) = try await fixture()
        defer { cleanup(root) }
        let first = pricedBatch.payload.items[0]
        let unpriced = try first.package.replacingPricing(
            estimate: nil,
            failure: .init(
                reason: .priceQueryUnavailable,
                provider: first.package.payload.target.provider,
                endpoint: first.package.payload.target.endpoint,
                detail: "fixture pricing outage"
            )
        )
        let snapshot = try await GenerationPackageInputs.restore(package: first.package, editor: editor)
        try await GenerationPackageInputs.persist(package: unpriced, snapshot: snapshot, editor: editor)
        let batch = try pricedBatch.replacingPackage(itemID: first.id, with: unpriced)
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        try editor.generationBatchCoordinator.present(batch, recoveries: recoveries)
        let quote = PendingQuoteFixture()
        let retry = Task { @MainActor in
            await editor.generationBatchCoordinator.retryPricing(
                editor: editor,
                quoteLoader: quote.quote
            )
        }
        try #require(await waitUntil { quote.didStart })
        if requestsRevision { editor.generationBatchCoordinator.requestRevision(editor: editor) }
        else { editor.generationBatchCoordinator.decline(editor: editor) }
        #expect(editor.generationBatchCoordinator.pending == nil)
        #expect(!editor.generationBatchCoordinator.isRecovering)
        #expect(editor.generationBatchCoordinator.error == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
        quote.finish()
        await retry.value
        #expect(editor.generationBatchCoordinator.pending == nil)
        #expect(editor.generationBatchCoordinator.error == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func changedManifestAndDeclineStayBoundToTheOriginConversation() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let service = editor.agentService
        service.newChat()
        let originSessionID = try #require(service.currentSessionId)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: originSessionID,
            runtimeGenerationID: UUID()
        )
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        let suspended = try service.presentGenerationBatch(
            batch,
            recoveries: recoveries,
            origin: origin,
            editor: editor
        )
        let marker = try #require(suspended.content.compactMap { block -> String? in
            guard case .text(let value) = block else { return nil }
            return value
        }.first)
        service.messages = [AgentMessage(role: .user, blocks: [
            .toolResult(toolUseId: "batch-tool", content: [.text(marker)], isError: false),
        ])]
        service.newChat()
        let otherSessionID = try #require(service.currentSessionId)
        editor.generationBatchCoordinator.remove(
            itemID: batch.payload.items[1].id,
            editor: editor
        )
        let changed = try #require(editor.generationBatchCoordinator.pending)
        #expect(changed.id != batch.id)
        editor.generationBatchCoordinator.decline(editor: editor)
        #expect(service.currentSessionId == otherSessionID)
        let originSession = try #require(service.sessions.first { $0.id == originSessionID })
        let result = originSession.messages.flatMap(\.blocks).compactMap { block -> [ToolResult.Block]? in
            guard case .toolResult(let id, let content, let isError) = block,
                  id == "batch-tool", !isError else { return nil }
            return content
        }.first
        #expect(result?.contains(where: { block in
            guard case .text(let text) = block else { return false }
            return text == "The user declined the generation batch. No batch item was submitted."
        }) == true)
        #expect(service.sessionAttention(for: originSessionID) == .unreadResult)
    }

    @Test func duplicateSubmissionsCannotReuseAnItemOrAnotherItemsReservation() async throws {
        let (root, _, batch) = try await fixture()
        defer { cleanup(root) }
        var journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
        let first = batch.payload.items[0], second = batch.payload.items[1]
        try journal.beginSubmission(itemID: first.id, packageID: first.package.id, transactionID: "one", placeholders: placeholders(first, transaction: "one"), batch: batch)
        #expect(throws: (any Error).self) {
            try journal.beginSubmission(itemID: first.id, packageID: first.package.id, transactionID: "two", placeholders: placeholders(first, transaction: "two"), batch: batch)
        }
        #expect(throws: (any Error).self) {
            try journal.beginSubmission(itemID: second.id, packageID: second.package.id, transactionID: "one", placeholders: placeholders(second, transaction: "one"), batch: batch)
        }
        try journal.recordProviderRequest(itemID: first.id, transactionID: "one", requestID: "provider-one")
        let revision = journal.revision
        try journal.recordProviderRequest(itemID: first.id, transactionID: "one", requestID: "provider-one")
        #expect(journal.revision == revision)
        try journal.finish(itemID: first.id, outputAssetIDs: placeholders(first, transaction: "one").map(\.id), batch: batch)
        #expect(throws: (any Error).self) {
            try journal.beginSubmission(itemID: first.id, packageID: first.package.id, transactionID: "three", placeholders: placeholders(first, transaction: "three"), batch: batch)
        }
        try journal.validate(batch: batch)
    }

    @Test func batchPreparationCannotDispatchEvenWhenTheSingleRequestWouldAutoApprove() async throws {
        let (root, editor, _) = try await fixture()
        defer { cleanup(root) }
        let (generation, package) = try await GenerationPackageFixture.prepare(editor: editor)
        let suite = "ngv-batch-auto-approve-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(200, forKey: CostGuard.autoApproveKey)
        #expect(!CostGuard.needsApproval(estimate: package.payload.estimate,
            limitCents: CostGuard.autoApproveLimitCents(defaults: defaults)))
        let collector = GenerationBatchPreparation()
        let executor = ToolExecutor(editor: editor, enforceHardGates: false, spendApprovalDefaults: defaults)
        try await executor.awaitModelIndex()
        let option = SpendOption(modelId: package.payload.target.modelId, modelName: "Fixture", target: package.payload.target,
            requiresCatalogAvailability: false)
        var dispatches = 0
        _ = try await GenerationBatchPreparation.$current.withValue(collector) {
            try await executor.withSpendApproval(editor, currentModelId: option.modelId, currentModelName: option.modelName,
                actionLabel: "Generate", selectionScope: .image, pipelineTool: .generateImage,
                origin: .direct, alternatives: { [] }, exactOptions: { [option] }, recommendedTarget: option.target,
                prepare: { _, _ in
                    AgentPreparedGeneration(package: package, generation: generation) {
                        dispatches += 1
                        return .ok("unexpected paid submission")
                    }
                })
        }
        #expect(dispatches == 0)
        #expect(collector.entries.map { $0.package } == [package])
        #expect(editor.mediaAssets.isEmpty)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.agentService.pendingSpendApproval == nil)
    }

    @Test func cancellationKeepsSubmittedWorkAndFailureDoesNotConsumeOtherItems() async throws {
        let (root, _, batch) = try await fixture()
        defer { cleanup(root) }
        var journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
        let first = batch.payload.items[0], second = batch.payload.items[1]
        try journal.beginSubmission(itemID: first.id, packageID: first.package.id, transactionID: "one", placeholders: placeholders(first, transaction: "one"), batch: batch)
        try journal.stop(itemID: second.id, state: .blocked, detail: "The exact route is unavailable.")
        #expect(journal.executions[2].state == .queued)
        journal.cancelRemaining()
        #expect(journal.executions.map(\.state) == [.submitting, .blocked, .canceled])
        try journal.recordProviderRequest(itemID: first.id, transactionID: "one", requestID: "provider-one")
        try journal.finish(itemID: first.id, outputAssetIDs: placeholders(first, transaction: "one").map(\.id), batch: batch)
        try journal.validate(batch: batch)
    }

    @Test func onlyAJobThatCanStillDeliverStaysOpen() async throws {
        let (root, _, batch) = try await fixture()
        defer { cleanup(root) }
        var journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
        let first = batch.payload.items[0], second = batch.payload.items[1]
        for (item, transaction, resumable) in [(first, "one", true), (second, "two", false)] {
            try journal.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                                        placeholders: placeholders(item, transaction: transaction), batch: batch)
            try journal.recordProviderRequest(itemID: item.id, transactionID: transaction,
                                              requestID: "provider-\(transaction)", resumable: resumable)
            try journal.stop(itemID: item.id, state: .blocked, detail: "The provider did not answer.")
        }
        #expect(GenerationBatchCoordinator.openItemIDs(journal) == [first.id])
        #expect(GenerationBatchCoordinator.completedItemIDs(journal).isEmpty)
        try journal.finish(itemID: first.id, outputAssetIDs: placeholders(first, transaction: "one").map(\.id), batch: batch)
        #expect(GenerationBatchCoordinator.openItemIDs(journal).isEmpty)
        #expect(GenerationBatchCoordinator.completedItemIDs(journal) == [first.id])
    }

    @Test func completionReadsTheRecordedJournalInsteadOfTheStoredBatch() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let coordinator = GenerationBatchCoordinator()
        #expect(throws: GenerationRequestError.self) { try coordinator.recordedJournal(batchID: batch.id) }
        coordinator.record(approved)
        let stored = try GenerationBatchStore.update(approved, editor: editor) { $0.cancelRemaining() }
        #expect(stored.journal != approved.journal)
        #expect(try coordinator.recordedJournal(batchID: batch.id) == approved.journal)
    }

    @Test func reopeningKeepsConsumptionAndStaleWritersCannotRewindIt() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let initial = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot)
        let manifestURL = home.appendingPathComponent("generation-batches/\(batch.id)/manifest.json")
        let immutableManifest = try Data(contentsOf: manifestURL)
        let item = batch.payload.items[0]
        let submitting = try GenerationBatchStore.update(initial, editor: editor) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: "one", placeholders: placeholders(item, transaction: "one"), batch: batch)
        }
        #expect(try Data(contentsOf: manifestURL) == immutableManifest)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == submitting)
        #expect(try await GenerationBatchStore.approve(batch, editor: editor) == submitting)
        #expect(throws: (any Error).self) {
            try GenerationBatchStore.update(initial, editor: editor) { $0.cancelRemaining() }
        }
        let resumed = try GenerationBatchStore.update(submitting, editor: editor) {
            try $0.recordProviderRequest(itemID: item.id, transactionID: "one", requestID: "provider-one")
        }
        #expect(resumed.journal.executions[0].state == .running)
        #expect(try GenerationBatchStore.all(home: home).count == 1)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func removalChangesTheApprovalIdentity() async throws {
        let (root, _, batch) = try await fixture()
        defer { cleanup(root) }
        let changed = try batch.removing(itemIDs: [batch.payload.items[0].id])
        #expect(changed.id != batch.id)
        #expect(changed.payload.items.count == 2)
        #expect(changed.totalEUR == 0.5)
        let journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
        #expect(throws: (any Error).self) { try journal.validate(batch: changed) }
    }

    @Test func cancelingQueuedItemsDoesNotInvalidateAnotherItemsCompletion() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let initial = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot)
        let first = batch.payload.items[0]
        let outputs = placeholders(first, transaction: "running")
        #expect(throws: (any Error).self) {
            try GenerationBatchStore.updateExecution(initial, itemID: first.id, editor: editor) { $0.cancelRemaining() }
        }
        #expect(try GenerationBatchStore.load(id: batch.id, home: home) == initial)
        let running = try GenerationBatchStore.update(initial, editor: editor) {
            try $0.beginSubmission(itemID: first.id, packageID: first.package.id,
                transactionID: "running", placeholders: outputs, batch: batch)
            try $0.recordProviderRequest(itemID: first.id, transactionID: "running", requestID: "provider-job")
        }
        _ = try GenerationBatchStore.update(running, editor: editor) { $0.cancelRemaining() }
        let completed = try GenerationBatchStore.updateExecution(running, itemID: first.id, editor: editor) {
            try $0.finish(itemID: first.id, outputAssetIDs: outputs.map(\.id), batch: batch)
        }
        #expect(completed.journal.executions.map(\.state) == [.complete, .canceled, .canceled])
        #expect(throws: (any Error).self) {
            try GenerationBatchStore.updateExecution(running, itemID: first.id, editor: editor) {
                try $0.stop(itemID: first.id, state: .blocked, detail: "stale completion")
            }
        }
        #expect(throws: (any Error).self) {
            try GenerationBatchStore.updateExecution(initial, itemID: first.id, editor: editor) { $0.cancelRemaining() }
        }
    }

    @Test func partialOutputsRetainExactBytesAcrossInterruptedJobs() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let initial = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot)
        let item = batch.payload.items[0]
        let entries = placeholders(item, transaction: "partial")
        let submitted = try GenerationBatchStore.update(initial, editor: editor) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id,
                transactionID: "partial", placeholders: entries, batch: batch)
            try $0.recordProviderRequest(itemID: item.id, transactionID: "partial",
                requestID: "recorded-job", resumable: true)
        }
        let entry = try #require(entries.first)
        guard case .project(let path) = entry.source else { Issue.record("Expected a project output"); return }
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("completed provider output".utf8).write(to: url)
        let asset = MediaAsset(entry: entry, resolvedURL: url)
        editor.mediaAssets.append(asset)
        let authorization = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
        try await GenerationBatchOutput.record(asset: asset, authorization: authorization, editor: editor)
        let receipt = try #require(try GenerationBatchOutput.load(
            authorization: authorization,
            assetID: entry.id,
            home: home
        ))
        try await GenerationBatchOutput.record(asset: asset, authorization: authorization, editor: editor)
        _ = try GenerationBatchStore.update(submitted, editor: editor) {
            try $0.stop(itemID: item.id, state: .blocked, detail: "Connection interrupted after download")
        }
        // The stopped job keeps the result it delivered, so the inspector shows its file.
        #expect(editor.mediaInspectorFacts(asset).execution?.hasVerifiedOutput == true)
        #expect(MediaInspectorState.resolve(editor.mediaInspectorFacts(asset)) == .ready)
        let restored = try await Task.detached {
            try GenerationBatchOutput.load(authorization: authorization, assetID: entry.id, home: home)
        }.value
        #expect(restored == receipt)
        #expect(try GenerationBatchOutput.load(authorization: authorization, assetID: "another-output", home: home) == nil)
        let substitute = home.appendingPathComponent(Project.mediaDirectoryName + "/substitute.png")
        try Data("another output".utf8).write(to: substitute)
        asset.url = substitute
        await #expect(throws: (any Error).self) { try await authorization.settle(editor: editor) }
        asset.url = url
        try await authorization.settle(editor: editor)
        let settled = try GenerationBatchStore.load(id: batch.id, home: home)
        #expect(settled.journal.executions[0].state == .complete)
        #expect(settled.journal.executions[0].detail == nil)
        #expect(settled.journal.executions.dropFirst().allSatisfy { $0.state == .queued })
        try Data("replaced bytes".utf8).write(to: url, options: .atomic)
        #expect(throws: (any Error).self) {
            try GenerationBatchOutput.load(authorization: authorization, assetID: entry.id, home: home)
        }
    }

    @Test func unknownPricingCannotCreateAnUnattendedAuthorization() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let original = batch.payload.items[0].package
        var payloadJSON = try #require(JSONSerialization.jsonObject(with: GenerationPackageV1.canonicalData(original.payload)) as? [String: Any])
        payloadJSON.removeValue(forKey: "estimate")
        let payload = try JSONDecoder().decode(GenerationPackageV1.Payload.self, from: JSONSerialization.data(withJSONObject: payloadJSON))
        let unpriced = try GenerationPackageV1(payload: payload)
        let pricedID = UUID().uuidString
        let unpricedID = UUID().uuidString
        let manifest = try GenerationBatch(payload: .init(
            nonce: UUID(),
            projectKey: batch.payload.projectKey,
            phase: nil,
            items: [
                .init(
                    id: pricedID,
                    purpose: "Priced generation",
                    package: original
                ),
                .init(
                    id: unpricedID,
                    purpose: "Unpriced generation",
                    package: unpriced
                ),
            ]
        ))
        #expect(manifest.totalEUR == nil)
        #expect(throws: (any Error).self) { try GenerationBatchJournal(approving: manifest, authorityID: "test-authority") }
        let recoveries = Dictionary(uniqueKeysWithValues: manifest.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        #expect(throws: (any Error).self) {
            try editor.agentService.presentGenerationBatch(
                manifest,
                recoveries: recoveries.filter { $0.key == pricedID },
                origin: .direct,
                editor: editor
            )
        }
        #expect(editor.generationBatchCoordinator.pending == nil)
        let result = try editor.agentService.presentGenerationBatch(
            manifest,
            recoveries: recoveries,
            origin: .direct,
            editor: editor
        )
        #expect(!result.isError)
        #expect(result.turnDisposition == .suspendTurn)
        #expect(editor.generationBatchCoordinator.pending?.id == manifest.id)
        let controls = GenerationBatchReviewControls(
            hasVerifiedTotal: manifest.totalEUR != nil,
            hasRetryablePricingFailure: editor.generationBatchCoordinator.canRetryPricing,
            isCommitting: false,
            isRecovering: false
        )
        #expect(!controls.canApprove)
        #expect(controls.canApproveWithoutEstimate)
    }

    private func unpricedBatch(_ original: GenerationBatch, editor: EditorViewModel) async throws -> GenerationBatch {
        let item = original.payload.items[0]
        let package = try item.package.replacingPricing(estimate: nil, failure: .init(
            reason: .unsupportedCombination, provider: item.package.payload.target.provider,
            endpoint: item.package.payload.target.endpoint, detail: "No supported estimate"))
        let inputs = try await GenerationPackageInputs.restore(package: item.package, editor: editor)
        try await GenerationPackageInputs.persist(package: package, snapshot: inputs, editor: editor)
        return try original.replacingPackage(itemID: item.id, with: package)
    }

    @Test func unpricedBatchTellsTheAgentAndRecordsWaitingTime() async throws {
        let (root, editor, original) = try await fixture()
        defer { cleanup(root) }
        let batch = try await unpricedBatch(original, editor: editor)
        editor.agentService.newChat()
        let session = try #require(editor.agentService.currentSessionId)
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        let result = try editor.agentService.presentGenerationBatch(
            batch, recoveries: recoveries, origin: .inAppChat(sessionID: session), editor: editor)
        let text = result.content.compactMap { block -> String? in
            if case .text(let value) = block { return value }
            return nil
        }.joined()
        #expect(text.contains("1 of 3 items have no cost estimate"))
        #expect(text.contains("Do not describe it as priced"))
        editor.generationBatchCoordinator.decline(editor: editor)
        #expect(editor.agentService.currentWorkTime?.waitingSeconds != nil)
        #expect(editor.agentService.currentWorkTime?.providerSeconds == 0)
    }

    @Test func unknownCostApprovalPersistsExactItemsAndCannotMoveToAnotherManifest() async throws {
        let (root, editor, original) = try await fixture()
        defer { cleanup(root) }
        let batch = try await unpricedBatch(original, editor: editor)
        await #expect(throws: (any Error).self) {
            try await GenerationBatchStore.approve(batch, editor: editor)
        }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor, approval: .acceptUnknownPrices)
        #expect(approved.journal.pricingOverrideItemIDs == [batch.payload.items[0].id])
        #expect(approved.batch.totalEUR == nil)
        #expect(approved.batch.payload.items[0].package.payload.estimate == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
        let reopened = try GenerationBatchStore.load(id: batch.id, home: #require(editor.workingRoot))
        #expect(reopened == approved)
        let restored = try JSONDecoder().decode(GenerationBatchJournal.self,
            from: GenerationPackageV1.canonicalData(approved.journal))
        try restored.validate(batch: batch)
        #expect(throws: (any Error).self) { try restored.validate(batch: original) }
        let changed = try batch.removing(itemIDs: [batch.payload.items[2].id])
        #expect(throws: (any Error).self) { try restored.validate(batch: changed) }
        var json = try #require(JSONSerialization.jsonObject(with: GenerationPackageV1.canonicalData(restored)) as? [String: Any])
        json["pricingOverrideItemIDs"] = [batch.payload.items[1].id]
        let tampered = try JSONDecoder().decode(GenerationBatchJournal.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: (any Error).self) { try tampered.validate(batch: batch) }
        let legacy = try GenerationBatchJournal(approving: original, authorityID: "legacy")
        let legacyData = try GenerationPackageV1.canonicalData(legacy)
        #expect(!String(decoding: legacyData, as: UTF8.self).contains("pricingOverrideItemIDs"))
        try JSONDecoder().decode(GenerationBatchJournal.self, from: legacyData).validate(batch: original)
    }

    @Test func unknownCostReservationsNeverLockLaterWorkEvenAboveAStoredStop() async throws {
        let (root, editor, original) = try await fixture(budget: 0.6)
        defer { cleanup(root) }
        let batch = try await unpricedBatch(original, editor: editor)
        _ = try await GenerationBatchStore.approve(batch, editor: editor, approval: .acceptUnknownPrices)
        let item = batch.payload.items[0]
        let authorization = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
        let reserved = try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
            target: item.package.payload.target, editor: editor, approvedPackage: item.package,
            requiresVerifiedCeiling: true, batchItem: authorization, quoteLoader: { _, _ in
                throw GenerationBudgetError.blocked("Pricing unavailable")
            })
        #expect(reserved.transactionId != nil)
        #expect(reserved.estimate == nil)
        let event = try #require(editor.generationLog.spendEvents.first)
        #expect(event.kind == .reserved && event.money == nil)
        #expect(event.note?.contains("explicitly approved") == true)
        #expect(editor.mediaAssets.isEmpty)
        let known = batch.payload.items[1]
        let sibling = GenerationBatchAuthorization(batchID: batch.id, itemID: known.id)
        _ = try await GenerationBudgetGuard.authorize(input: known.package.pricingInput(),
            target: known.package.payload.target, editor: editor, approvedPackage: known.package,
            requiresVerifiedCeiling: true, batchItem: sibling,
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        await #expect(throws: (any Error).self) {
            try await GenerationBudgetGuard.authorize(input: known.package.pricingInput(),
                target: known.package.payload.target, editor: editor, approvedPackage: known.package,
                requiresVerifiedCeiling: true, batchItem: sibling,
                quoteLoader: { _, _ in GenerationPackageFixture.money(0.50) })
        }
        let laterUnknown = try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
            target: item.package.payload.target, editor: editor, approvedPackage: item.package,
            quoteLoader: { _, _ in throw GenerationBudgetError.blocked("Pricing unavailable") })
        #expect(laterUnknown.estimate == nil)
        _ = try await GenerationBudgetGuard.authorize(input: known.package.pricingInput(),
            target: known.package.payload.target, editor: editor, approvedPackage: known.package,
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        #expect(editor.generationLog.spendEvents.count == 4)
        _ = try await GenerationBudgetGuard.authorize(input: known.package.pricingInput(),
            target: known.package.payload.target, editor: editor, approvedPackage: known.package,
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        #expect(editor.generationLog.spendEvents.count == 5)
        await #expect(throws: CancellationError.self) {
            try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
                target: item.package.payload.target, editor: editor, approvedPackage: item.package,
                requiresVerifiedCeiling: true, batchItem: authorization,
                quoteLoader: { _, _ in throw CancellationError() })
        }
        #expect(editor.generationLog.spendEvents.count == 5)
        let home = try #require(editor.workingRoot)
        let current = try GenerationBatchStore.load(id: batch.id, home: home)
        let transaction = try #require(reserved.transactionId)
        let outputEntries = placeholders(item, transaction: transaction)
        let consumed = try GenerationBatchStore.update(current, editor: editor, addingSpendEvents: [event]) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                placeholders: outputEntries, batch: batch)
        }
        let reloaded = try GenerationBatchStore.load(id: batch.id, home: home)
        #expect(reloaded == consumed)
        #expect(reloaded.authoritySpendEvents.first?.money == nil)
        #expect(reloaded.journal.executions[0].state == .submitting)
        #expect(throws: (any Error).self) {
            try GenerationBatchStore.update(reloaded, editor: editor) {
                try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                    placeholders: outputEntries, batch: batch)
            }
        }
    }

    @Test func aReviewedRunWhosePriceBecomesUnavailableStillRuns() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0]
        let batchItem = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
        let reserved = try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
            target: item.package.payload.target, editor: editor, approvedPackage: item.package,
            requiresVerifiedCeiling: true, batchItem: batchItem,
            quoteLoader: { _, _ in throw GenerationBudgetError.blocked("Pricing outage") })
        #expect(reserved.transactionId != nil)
        #expect(reserved.estimate == nil)
        #expect(editor.generationLog.spendEvents.first?.money == nil)
        await #expect(throws: (any Error).self) {
            try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
                target: item.package.payload.target, editor: editor, approvedPackage: item.package,
                requiresVerifiedCeiling: true, batchItem: batchItem,
                quoteLoader: { _, _ in GenerationPackageFixture.money(0.50) })
        }
        #expect(editor.generationLog.spendEvents.count == 1)
    }

    @Test func actualChargeAboveTheReviewedCeilingIsRecordedAndReloads() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0]
        let batchItem = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
        let ceiling = try #require(item.package.payload.estimate)
        let reserved = try await GenerationBudgetGuard.authorize(input: item.package.pricingInput(),
            target: item.package.payload.target, editor: editor, approvedPackage: item.package,
            requiresVerifiedCeiling: true, batchItem: batchItem, quoteLoader: { _, _ in ceiling })
        let transaction = try #require(reserved.transactionId)
        let reservation = try #require(editor.generationLog.spendEvents.first(where: { $0.transactionId == transaction }))
        let submitting = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
        }
        _ = try GenerationBatchStore.update(submitting, editor: editor) {
            try $0.recordProviderRequest(itemID: item.id, transactionID: transaction, requestID: "provider-job", resumable: true)
        }
        let authorization = GenerationAuthorization(transactionId: transaction, target: reserved.target,
            estimate: reserved.estimate, projectMutationScope: reserved.projectMutationScope,
            generationPackage: item.package, batchItem: batchItem)
        try editor.recordSpendEvent(authorization: authorization, kind: .submitted,
            providerRequestId: "provider-job", providerRequestResumable: true, money: ceiling)

        let authority = try GenerationExecutionAuthorityStore.live()
        let recordURL = authority.root.appendingPathComponent(authority.hostID, isDirectory: true)
            .appendingPathComponent(batch.payload.projectKey, isDirectory: true)
            .appendingPathComponent(batch.id, isDirectory: true)
            .appendingPathComponent("record.json")
        let priorBytes = try Data(contentsOf: recordURL)
        let prior = try authority.load(projectKey: batch.payload.projectKey, batchID: batch.id)
        #expect(try GenerationPackageV1.canonicalData(prior) == priorBytes)

        let drifted = GenerationMoney(nativeAmount: 0.44, nativeCurrency: "USD", eurAmount: 0.40,
            eurPerNativeUnit: 0.40 / 0.44, exchangeRateDate: "2026-10-16",
            pricingSource: "https://api.fal.ai/v1/models/billing-events?request_id=provider-job",
            exchangeRateSource: "https://www.ecb.europa.eu/")
        let target = item.package.payload.target
        for kind in [GenerationSpendEvent.Kind.reserved, .submitted] {
            let overCeiling = GenerationSpendEvent(transactionId: transaction, kind: kind, model: target.modelId,
                provider: target.provider, transport: target.transport, endpoint: target.endpoint,
                providerRequestId: kind == .submitted ? "provider-job" : nil, money: drifted)
            #expect(throws: (any Error).self) { try authority.recordSpendEvent(overCeiling, authorization: batchItem) }
        }
        try editor.recordSpendEvent(authorization: authorization, kind: .charged, money: drifted)

        let charge = try #require(editor.generationLog.spendEvents.last)
        #expect(charge.kind == .charged)
        #expect(charge.money == drifted)
        let reloaded = try authority.load(projectKey: batch.payload.projectKey, batchID: batch.id)
        #expect(reloaded.spendEvents.last == charge)
        #expect(Array(reloaded.spendEvents.prefix(prior.spendEvents.count)) == prior.spendEvents)
        #expect(try GenerationPackageV1.canonicalData(reloaded) == Data(contentsOf: recordURL))
        let home = try #require(editor.workingRoot)
        let persisted = try JSONDecoder().decode(GenerationLog.self,
            from: Data(contentsOf: home.appendingPathComponent(Project.generationLogFilename)))
        #expect(persisted.spendEvents.contains(charge))
        #expect(try GenerationBudgetGuard.spendSnapshot(log: persisted, generatedInputs: []).verifiedEur == drifted.eurAmount)
        let snapshot = try GenerationBatchStore.load(id: batch.id, home: home)
        #expect(snapshot.authoritySpendEvents.contains(charge))
    }

    @Test func overrideDoesNotReuseCanceledExecutionOrAChangedReview() async throws {
        let (root, editor, original) = try await fixture()
        defer { cleanup(root) }
        let batch = try await unpricedBatch(original, editor: editor)
        let stored = try await GenerationBatchStore.approve(batch, editor: editor, approval: .acceptUnknownPrices)
        _ = try GenerationBatchStore.update(stored, editor: editor) { $0.cancelRemaining() }
        let item = batch.payload.items[0]
        #expect(throws: (any Error).self) {
            try GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
                .pricingOverride(package: item.package, editor: editor)
        }
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        try editor.generationBatchCoordinator.present(batch, recoveries: recoveries)
        await editor.generationBatchCoordinator.approve(editor: editor,
            expectedBatchID: original.id, approval: .acceptUnknownPrices)
        #expect(editor.generationBatchCoordinator.pending == batch)
        editor.generationBatchCoordinator.requestRevision(editor: editor)
        #expect(editor.generationBatchCoordinator.pending == nil)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
    }

    @Test func injectedActivationCannotAuthorizeAnUnlistedBatchRoute() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        let catalog = ModelCatalog()
        catalog.load(entries: ModelCatalog.launchEntries)
        editor.generationBatchCoordinator.modelCatalog = catalog
        let item = batch.payload.items[0]
        let authorization = GenerationBatchAuthorization(batchID: batch.id, itemID: item.id)
        for active in [ProviderActivation(), ProviderActivation(active: [.init(provider: .fal, transport: .api)])] {
            editor.generationBatchCoordinator.providerActivation = { active }
            await catalog.currentIndex(activation: active)
            #expect(throws: (any Error).self) { try authorization.requireQueued(package: item.package, editor: editor) }
        }
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
        #expect(try GenerationBatchStore.load(id: batch.id, home: root).journal.executions.allSatisfy { $0.state == .queued })
    }

    @Test func thirteenGeminiRequestsHaveOneExactReviewTotalAndApproval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-gemini-batch-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        defer { cleanup(root) }
        let editor = EditorViewModel()
        editor.projectURL = root
        let (generation, package) = try await GenerationPackageFixture.prepare(
            editor: editor,
            model: "runway/gemini_image3_pro",
            provider: .runway,
            endpoint: "runway/gemini_image3_pro"
        )
        let input = try package.pricingInput()
        #expect(LiveGenerationPricing.runwayCredits(endpoint: package.payload.target.endpoint, input: input) == 20)
        let unsupported4K = GenerationPricingInput(
            modelId: input.modelId,
            modality: input.modality,
            durationSeconds: input.durationSeconds,
            outputCount: input.outputCount,
            resolution: "4K",
            quality: input.quality,
            promptCharacterCount: input.promptCharacterCount,
            generateAudio: input.generateAudio,
            referenceCount: input.referenceCount
        )
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: package.payload.target.endpoint,
            input: unsupported4K
        ) == nil)
        let verifiedPackage = try package.replacingPricing(
            estimate: .init(
                nativeAmount: 0.20,
                nativeCurrency: "USD",
                eurAmount: 0.18,
                eurPerNativeUnit: 0.90,
                exchangeRateDate: "2026-09-21",
                pricingSource: "https://docs.dev.runwayml.com/guides/pricing/",
                exchangeRateSource: "fixture://ecb"
            ),
            failure: nil
        )
        let references = try #require(generation.references)
        try await GenerationPackageInputs.persist(package: verifiedPackage, snapshot: references, editor: editor)
        let items = (0..<13).map {
            GenerationBatch.Item(id: UUID().uuidString, purpose: "Bible view \($0 + 1)", package: verifiedPackage)
        }
        let batch = try GenerationBatch(payload: .init(
            nonce: UUID(),
            projectKey: verifiedPackage.payload.binding.projectKey,
            phase: "bible",
            items: items
        ))
        #expect(batch.payload.items.allSatisfy { $0.package.payload.estimate?.eurAmount == 0.18 })
        #expect(abs((batch.totalEUR ?? 0) - 2.34) < 0.000_001)
        let journal = try GenerationBatchJournal(approving: batch, authorityID: "one-user-approval")
        try journal.validate(batch: batch)
        #expect(journal.executions.count == 13)
        #expect(journal.executions.allSatisfy { $0.state == .queued })
    }

    @Test func officialRunwayImagePricesCoverExactExecutableOptions() {
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/gen4_image_turbo",
            input: runwayInput("gen4_image_turbo")
        ) == 2)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/gen4_image",
            input: runwayInput("gen4_image")
        ) == 8)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/gpt_image_2",
            input: runwayInput("gpt_image_2", count: 4, quality: "high")
        ) == 80)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/seedream5_pro",
            input: runwayInput("seedream5_pro", count: 4)
        ) == 20)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/seedream5_lite",
            input: runwayInput("seedream5_lite", count: 4)
        ) == 16)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/grok_imagine_image_2",
            input: runwayInput("grok_imagine_image_2", count: 4, quality: "medium", references: 2)
        ) == 26)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/grok_imagine_image_2",
            input: runwayInput("grok_imagine_image_2", quality: "low")
        ) == 6)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/gemini_image3_pro",
            input: runwayInput("gemini_image3_pro")
        ) == 20)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/gemini_2.5_flash",
            input: runwayInput("gemini_2.5_flash")
        ) == 5)
        #expect(LiveGenerationPricing.runwayCredits(
            endpoint: "runway/gemini_image3.1_flash",
            input: runwayInput("gemini_image3.1_flash")
        ) == nil)
    }

    @Test func unpricedItemsCanBeRemovedAndTheBatchCanStillBeDeclined() async throws {
        let (root, editor, original) = try await fixture()
        defer { cleanup(root) }
        let unpriced = try original.payload.items[0].package.replacingPricing(
            estimate: nil,
            failure: .init(
                reason: .unsupportedCombination,
                provider: original.payload.items[0].package.payload.target.provider,
                endpoint: original.payload.items[0].package.payload.target.endpoint,
                detail: "fixture unsupported options"
            )
        )
        let batch = try original.replacingPackage(
            itemID: original.payload.items[0].id,
            with: unpriced
        )
        let recoveries = Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        })
        try editor.generationBatchCoordinator.present(batch, recoveries: recoveries)
        #expect(editor.generationBatchCoordinator.pending?.totalEUR == nil)
        editor.generationBatchCoordinator.remove(
            itemID: batch.payload.items[0].id,
            editor: editor
        )
        let reduced = try #require(editor.generationBatchCoordinator.pending)
        #expect(reduced.id != batch.id)
        #expect(reduced.payload.items.count == 2)
        #expect(reduced.totalEUR == 0.50)
        editor.generationBatchCoordinator.decline(editor: editor)
        #expect(editor.generationBatchCoordinator.pending == nil)
        #expect(!editor.generationBatchCoordinator.isRecovering)
    }

    @Test func pricingRetryRebindsPackageAndManifestWithoutDispatch() async throws {
        let (root, editor, pricedBatch) = try await fixture()
        defer { cleanup(root) }
        let originalItem = pricedBatch.payload.items[0]
        let unpricedPackage = try originalItem.package.replacingPricing(
            estimate: nil,
            failure: .init(
                reason: .exchangeRateUnavailable,
                provider: nil,
                endpoint: "fixture://ecb",
                detail: "fixture exchange outage"
            )
        )
        let snapshot = try await GenerationPackageInputs.restore(package: originalItem.package, editor: editor)
        try await GenerationPackageInputs.persist(package: unpricedPackage, snapshot: snapshot, editor: editor)
        let item = GenerationBatch.Item(id: originalItem.id, purpose: originalItem.purpose, package: unpricedPackage)
        let batch = try GenerationBatch(payload: .init(
            nonce: pricedBatch.payload.nonce,
            projectKey: pricedBatch.payload.projectKey,
            phase: pricedBatch.payload.phase,
            items: [item],
            requestSHA256: pricedBatch.payload.requestSHA256
        ))
        var routePreparations = 0
        let recovery = GenerationBatchRecovery(options: []) { _, _ in
            routePreparations += 1
            return unpricedPackage
        }
        try editor.generationBatchCoordinator.present(batch, recoveries: [item.id: recovery])
        await editor.generationBatchCoordinator.retryPricing(
            editor: editor,
            quoteLoader: { _, _ in GenerationPackageFixture.money(0.40) }
        )
        let rebound = try #require(editor.generationBatchCoordinator.pending)
        #expect(rebound.id != batch.id)
        #expect(rebound.payload.items[0].package.id != unpricedPackage.id)
        #expect(rebound.payload.items[0].package.payload.estimate?.eurAmount == 0.40)
        #expect(rebound.payload.items[0].package.payload.pricingFailure == nil)
        #expect(rebound.payload.items[0].package.payload.requestParametersJSON
            == unpricedPackage.payload.requestParametersJSON)
        #expect(rebound.payload.items[0].package.payload.references
            == unpricedPackage.payload.references)
        #expect(rebound.payload.requestSHA256 == batch.payload.requestSHA256)
        #expect(routePreparations == 0)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
        let oldApprovedBatch = try batch.replacingPackage(
            itemID: item.id,
            with: originalItem.package
        )
        let oldJournal = try GenerationBatchJournal(
            approving: oldApprovedBatch,
            authorityID: "old-review"
        )
        #expect(throws: (any Error).self) { try oldJournal.validate(batch: rebound) }
    }

    @Test func explicitRouteChangeRepreparesAndRebindsWithoutDispatch() async throws {
        let (root, editor, pricedBatch) = try await fixture()
        defer { cleanup(root) }
        let originalItem = pricedBatch.payload.items[0]
        let unpricedPackage = try originalItem.package.replacingPricing(
            estimate: nil,
            failure: .init(
                reason: .unsupportedCombination,
                provider: originalItem.package.payload.target.provider,
                endpoint: originalItem.package.payload.target.endpoint,
                detail: "fixture unsupported options"
            )
        )
        let originalSnapshot = try await GenerationPackageInputs.restore(
            package: originalItem.package,
            editor: editor
        )
        try await GenerationPackageInputs.persist(
            package: unpricedPackage,
            snapshot: originalSnapshot,
            editor: editor
        )
        let (replacementGeneration, replacementPackage) = try await GenerationPackageFixture.prepare(
            editor: editor,
            model: "alternate-image",
            provider: .runway,
            endpoint: "runway/gen4_image"
        )
        let option = SpendOption(
            modelId: replacementPackage.payload.target.modelId,
            modelName: "Alternate image",
            target: replacementPackage.payload.target,
            requiresCatalogAvailability: false
        )
        var preparations = 0
        let recovery = GenerationBatchRecovery(options: [option]) { editor, selected in
            #expect(selected.id == option.id)
            preparations += 1
            try await GenerationPackageInputs.persist(
                package: replacementPackage,
                snapshot: #require(replacementGeneration.references),
                editor: editor
            )
            return replacementPackage
        }
        let item = GenerationBatch.Item(
            id: originalItem.id,
            purpose: originalItem.purpose,
            package: unpricedPackage
        )
        let batch = try GenerationBatch(payload: .init(
            nonce: pricedBatch.payload.nonce,
            projectKey: pricedBatch.payload.projectKey,
            phase: pricedBatch.payload.phase,
            items: [item],
            requestSHA256: pricedBatch.payload.requestSHA256
        ))
        try editor.generationBatchCoordinator.present(batch, recoveries: [item.id: recovery])
        await editor.generationBatchCoordinator.changeRoute(itemID: item.id, option: option, editor: editor)
        let rebound = try #require(editor.generationBatchCoordinator.pending)
        #expect(preparations == 1)
        #expect(rebound.id != batch.id)
        #expect(rebound.payload.items[0].package.id == replacementPackage.id)
        #expect(rebound.payload.items[0].package.payload.target == option.target)
        #expect(rebound.payload.items[0].package.payload.requestParametersJSON
            == replacementPackage.payload.requestParametersJSON)
        #expect(rebound.payload.requestSHA256 == batch.payload.requestSHA256)
        #expect(rebound.totalEUR == replacementPackage.payload.estimate?.eurAmount)
        #expect(editor.generationLog.spendEvents.isEmpty)
        #expect(editor.mediaAssets.isEmpty)
    }

    @Test func changedArchivedInputsCannotResumeUnderTheOriginalPackage() async throws {
        let (root, editor, _) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let media = home.appendingPathComponent(Project.mediaDirectoryName)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let source = media.appendingPathComponent("reference.png")
        try Data("original reference bytes".utf8).write(to: source)
        let reference = MediaAsset(id: "reference", url: source, type: .image, name: "Reference", duration: 1)
        editor.mediaAssets.append(reference)
        let target = ResolvedGenerationTarget(modelId: "fixture-image", provider: .fal, endpoint: "fixture-image", binding: nil)
        let request = GenerationRequest(modality: .image, modelId: target.modelId, intent: "", aspectRatio: "1:1",
            placement: .mediaLibrary(folderId: nil), origin: .panel, target: target, submission: .image { prompt in
                ImageGenerationSubmission(genInput: .init(prompt: prompt, model: target.modelId, duration: 0, aspectRatio: "1:1"),
                    references: [reference], name: "View", numImages: 1, folderId: nil,
                    buildParams: {
                        .image(.init(
                            prompt: prompt,
                            aspectRatio: "1:1",
                            resolution: nil,
                            quality: nil,
                            imageURLs: $0,
                            numImages: 1
                        ))
                    })
            })
        let generation = try await GenerationController.prepare(request, editor: editor).get()
        let package = try await GenerationController.prepareReviewPackage(generation, editor: editor,
            quoteLoader: { _, _ in GenerationPackageFixture.money() })
        try await GenerationPackageInputs.persist(package: package, snapshot: #require(generation.references), editor: editor)
        let restored = try await GenerationPackageInputs.restore(package: package, editor: editor)
        #expect(restored.receipts == package.payload.references)
        let parameters = try package.restoreParameters()
        #expect(try GenerationPackageV1.requestJSON(parameters: parameters, references: restored.receipts) == package.payload.requestParametersJSON)
        let archived = media.appendingPathComponent("generation-inputs/\(package.id)/0.png")
        try Data("changed archived bytes".utf8).write(to: archived, options: .atomic)
        await #expect(throws: (any Error).self) { try await GenerationPackageInputs.restore(package: package, editor: editor) }
        #expect(editor.generationLog.spendEvents.isEmpty)
    }

    @Test func missingProjectProjectionCannotTurnAnAuthorizedBatchIntoAnUnscopedRunOrBill() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0]
        let transaction = UUID().uuidString
        let target = item.package.payload.target
        #expect(target.provider == .fal && target.transport == .api)
        let reservation = GenerationSpendEvent(transactionId: transaction, kind: .reserved,
            model: target.modelId, provider: target.provider, transport: target.transport,
            endpoint: target.endpoint, money: item.package.payload.estimate)
        let submitting = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
        }
        let receipt = GenerationSpendEvent(transactionId: transaction, kind: .submitted,
            model: target.modelId, provider: target.provider, transport: target.transport,
            endpoint: target.endpoint, providerRequestId: "known-provider-job", providerRequestResumable: true)
        _ = try GenerationBatchStore.update(submitting, editor: editor, addingSpendEvents: [receipt]) {
            try $0.recordProviderRequest(itemID: item.id, transactionID: transaction,
                requestID: "known-provider-job", resumable: true)
        }
        let initial = try GenerationBatchStore.reconciliationOwnership(home: home)
        #expect(initial[transaction] == GenerationBatchAuthorization(batchID: batch.id, itemID: item.id))
        #expect(initial.permitsLateBill(transaction))
        let directory = home.appendingPathComponent("generation-batches")
        try FileManager.default.moveItem(at: directory, to: home.appendingPathComponent("saved-batch-projection"))
        let missing = try GenerationBatchStore.reconciliationOwnership(home: home)
        #expect(missing[transaction] == initial[transaction])
        #expect(!missing.permitsLateBill(transaction))
        #expect(missing["unrelated-single-run"] == nil)
        #expect(missing.permitsLateBill("unrelated-single-run"))
        let probe = ReconciliationProbe()
        editor.generationService.reconciliation = ProviderRunReconciliation(minimumInterval: 0,
            providerKey: { _ in probe.record(); return nil }, falCharge: { _, _, _ in probe.record(); return nil })
        editor.generationLog.spendEvents = [reservation, receipt]
        let now = Date()
        #expect(await editor.generationService.reconcileOpenRuns(editor: editor, now: now) == 0)
        #expect(probe.count == 0)
        #expect(editor.generationLog.spendEvents == [reservation, receipt])
        editor.generationLog.spendEvents.append(GenerationSpendEvent(transactionId: transaction, kind: .settled,
            model: target.modelId, provider: target.provider, transport: target.transport, endpoint: target.endpoint))
        let settled = editor.generationLog.spendEvents
        #expect(await editor.generationService.reconcileOpenRuns(editor: editor, now: now.addingTimeInterval(1)) == 0)
        #expect(probe.count == 0)
        #expect(editor.generationLog.spendEvents == settled)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    private func lateBillBatchFixture(hostKind: GenerationSpendEvent.Kind = .settled) async throws -> (URL, EditorViewModel, GenerationBatchAuthorization, [GenerationSpendEvent]) {
        let (root, editor, batch) = try await fixture()
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let item = batch.payload.items[0]
        let target = item.package.payload.target
        #expect(target.provider == .fal && target.transport == .api)
        let transaction = UUID().uuidString
        let reservation = GenerationSpendEvent(transactionId: transaction, kind: .reserved,
            model: target.modelId, provider: target.provider, transport: target.transport,
            endpoint: target.endpoint, money: item.package.payload.estimate)
        let submitting = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
        }
        let submitted = GenerationSpendEvent(transactionId: transaction, kind: .submitted,
            model: target.modelId, provider: target.provider, transport: target.transport, endpoint: target.endpoint,
            providerRequestId: "late-batch-job", providerRequestResumable: true, money: reservation.money)
        let settled = GenerationSpendEvent(transactionId: transaction, kind: .settled,
            model: target.modelId, provider: target.provider, transport: target.transport, endpoint: target.endpoint)
        if hostKind != .reserved {
            _ = try GenerationBatchStore.update(submitting, editor: editor,
                addingSpendEvents: hostKind == .submitted ? [submitted] : [submitted, settled]) {
                try $0.recordProviderRequest(itemID: item.id, transactionID: transaction, requestID: "late-batch-job", resumable: true)
            }
        }
        let events = [reservation, submitted, settled]
        editor.generationLog.spendEvents = events
        #expect(GenerationService.unbilledFalRuns(in: editor.generationLog, settledAfter: .distantPast).count == 1)
        return (root, editor, GenerationBatchAuthorization(batchID: batch.id, itemID: item.id), events)
    }

    @Test(arguments: [GenerationSpendEvent.Kind.charged, .settled])
    func hostRecordedMoneyPreventsAnotherLateBill(kind: GenerationSpendEvent.Kind) async throws {
        let (root, editor, authorization, events) = try await lateBillBatchFixture()
        defer { cleanup(root) }
        let transaction = events[0].transactionId
        let closing = GenerationSpendEvent(transactionId: transaction, kind: kind, model: events[0].model,
            provider: .fal, transport: .api, endpoint: events[0].endpoint, money: GenerationPackageFixture.money(0.4))
        try GenerationBatchStore.recordSpendEvent(closing, authorization: authorization, editor: editor)
        let authority = try GenerationExecutionAuthorityStore.live()
        let home = try #require(editor.workingRoot)
        let projectKey = try #require(ProjectIdentity.existingUUID(for: home))
        let before = try authority.load(projectKey: projectKey, batchID: authorization.batchID)
        let probe = ReconciliationProbe()
        let bill = GenerationPackageFixture.money(0.4)
        editor.generationService.reconciliation = ProviderRunReconciliation(minimumInterval: 0,
            providerKey: { _ in probe.record(); return "fixture-key" },
            falCharge: { _, _, _ in probe.record(); return bill })
        #expect(await editor.generationService.reconcileOpenRuns(editor: editor) == 0)
        #expect(probe.count == 0)
        #expect(editor.generationLog.spendEvents == events)
        #expect(try authority.load(projectKey: projectKey, batchID: authorization.batchID) == before)
    }

    @Test(arguments: [false, true])
    func lateBillRechecksHostMoneyAfterAwait(hostChargedDuringLookup: Bool) async throws {
        let (root, editor, authorization, events) = try await lateBillBatchFixture()
        defer { cleanup(root) }
        let gate = PendingQuoteFixture()
        let bill = GenerationPackageFixture.money(0.4)
        let target = ResolvedGenerationTarget(modelId: "fixture", provider: .fal, endpoint: "fixture", binding: nil)
        let pricing = GenerationPricingInput(modelId: "fixture", modality: .image, durationSeconds: nil,
            outputCount: 1, resolution: nil, quality: nil, promptCharacterCount: 1, generateAudio: nil, referenceCount: 0)
        editor.generationService.reconciliation = ProviderRunReconciliation(minimumInterval: 0,
            providerKey: { _ in "fixture-key" }, falCharge: { _, _, _ in await gate.quote(target, pricing) })
        let reconciling = Task { await editor.generationService.reconcileOpenRuns(editor: editor) }
        for _ in 0..<400 where !gate.didStart { try await Task.sleep(for: .milliseconds(5)) }
        guard gate.didStart else { reconciling.cancel(); gate.finish(); Issue.record("Expected the actual late-bill lookup"); return }
        defer { gate.finish(); reconciling.cancel() }
        if hostChargedDuringLookup {
            let charged = GenerationSpendEvent(transactionId: events[0].transactionId, kind: .charged,
                model: events[0].model, provider: .fal, transport: .api, endpoint: events[0].endpoint, money: bill)
            try GenerationBatchStore.recordSpendEvent(charged, authorization: authorization, editor: editor)
        }
        gate.finish()
        #expect(await reconciling.value == (hostChargedDuringLookup ? 0 : 1))
        let home = try #require(editor.workingRoot)
        let record = try GenerationExecutionAuthorityStore.live().load(
            projectKey: #require(ProjectIdentity.existingUUID(for: home)), batchID: authorization.batchID)
        #expect(record.spendEvents.filter { $0.kind == .charged }.count == 1)
        if hostChargedDuringLookup { #expect(editor.generationLog.spendEvents == events) }
        else { #expect(editor.generationLog.spendEvents.last?.money == bill) }
    }

    @Test func hostAuthorityRestoresAnOlderProjectWithoutReissuingApproval() async throws {
        let (root, editor, batch) = try await fixture()
        let authorityRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-authority-\(UUID().uuidString)")
        let authority = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        defer {
            cleanup(root)
            try? FileManager.default.removeItem(at: authorityRoot)
        }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor, authority: authority)
        let home = try #require(editor.workingRoot)
        let item = batch.payload.items[0]
        let reservation = GenerationSpendEvent(transactionId: "durable-transaction", kind: .reserved,
            model: item.package.payload.target.modelId, provider: item.package.payload.target.provider,
            transport: item.package.payload.target.transport, endpoint: item.package.payload.target.endpoint,
            money: item.package.payload.estimate)
        let submitting = try GenerationBatchStore.update(approved, editor: editor, authority: authority,
            addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id,
                transactionID: reservation.transactionId, placeholders: placeholders(item, transaction: reservation.transactionId),
                batch: batch)
        }
        let providerRecorded = try GenerationBatchStore.update(submitting, editor: editor, authority: authority) {
            try $0.recordProviderRequest(itemID: item.id, transactionID: reservation.transactionId,
                requestID: "provider-job", resumable: true)
        }
        try FileManager.default.removeItem(at: home.appendingPathComponent("generation-batches"))
        try FileManager.default.removeItem(at: home.appendingPathComponent("generation-packages"))
        let restored = try #require(try GenerationBatchStore.all(home: home, authority: authority).first)
        #expect(restored == providerRecorded)
        #expect(restored.authorityAvailable)
        #expect(restored.authoritySpendEvents == [reservation])
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(
            "generation-packages/\(item.package.id).json").path))
        try GenerationBatchStore.reconcileRuntime([restored], editor: editor)
        #expect(editor.generationLog.spendEvents.contains(reservation))
    }

    @Test func aCompletedBatchItemProvesItsRunFinished() async throws {
        let (root, editor, batch) = try await fixture()
        let authorityRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-authority-\(UUID().uuidString)")
        let authority = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        defer {
            cleanup(root)
            try? FileManager.default.removeItem(at: authorityRoot)
        }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor, authority: authority)
        let item = batch.payload.items[0]
        let entries = placeholders(item, transaction: "finished-transaction")
        _ = try GenerationBatchStore.update(approved, editor: editor, authority: authority) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id,
                transactionID: "finished-transaction", placeholders: entries, batch: batch)
            try $0.recordProviderRequest(itemID: item.id, transactionID: "finished-transaction",
                requestID: "provider-job", resumable: true)
            try $0.finish(itemID: item.id, outputAssetIDs: entries.map(\.id), batch: batch)
        }
        let home = try #require(editor.workingRoot)
        #expect(GenerationBatchStore.completedTransactionIDs(home: home) == ["finished-transaction"])
    }

    @Test func onlyAValidatedProjectLocalJournalProvesARunFinished() async throws {
        let (root, editor, batch) = try await fixture()
        let authorityRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-authority-\(UUID().uuidString)")
        let authority = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-outside-\(UUID().uuidString)")
        defer {
            cleanup(root)
            try? FileManager.default.removeItem(at: authorityRoot)
            try? FileManager.default.removeItem(at: outside)
        }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor, authority: authority)
        let item = batch.payload.items[0]
        let entries = placeholders(item, transaction: "finished-transaction")
        let finished = try GenerationBatchStore.update(approved, editor: editor, authority: authority) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id,
                transactionID: "finished-transaction", placeholders: entries, batch: batch)
            try $0.recordProviderRequest(itemID: item.id, transactionID: "finished-transaction",
                requestID: "provider-job", resumable: true)
            try $0.finish(itemID: item.id, outputAssetIDs: entries.map(\.id), batch: batch)
        }
        let home = try #require(editor.workingRoot)
        #expect(GenerationBatchStore.completedTransactionIDs(home: home) == ["finished-transaction"])

        let second = batch.payload.items[1]
        let forgedEntries = placeholders(second, transaction: "forged-transaction")
        var forged = finished.journal
        try forged.beginSubmission(itemID: second.id, packageID: second.package.id,
            transactionID: "forged-transaction", placeholders: forgedEntries, batch: batch)
        try forged.recordProviderRequest(itemID: second.id, transactionID: "forged-transaction",
            requestID: "forged-job", resumable: true)
        try forged.finish(itemID: second.id, outputAssetIDs: forgedEntries.map(\.id), batch: batch)
        let forgedBytes = try GenerationPackageV1.canonicalData(forged)

        let batchFolder = home.appendingPathComponent("generation-batches/\(batch.id)", isDirectory: true)
        let foreign = home.appendingPathComponent(
            "generation-batches/\(String(repeating: "a", count: 64))", isDirectory: true)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        try forgedBytes.write(to: foreign.appendingPathComponent("journal.json"))
        #expect(GenerationBatchStore.completedTransactionIDs(home: home) == ["finished-transaction"])
        try FileManager.default.copyItem(at: batchFolder.appendingPathComponent("manifest.json"),
            to: foreign.appendingPathComponent("manifest.json"))
        #expect(GenerationBatchStore.completedTransactionIDs(home: home) == ["finished-transaction"])
        try FileManager.default.removeItem(at: foreign)

        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideJournal = outside.appendingPathComponent("journal.json")
        try forgedBytes.write(to: outsideJournal)
        let journalURL = batchFolder.appendingPathComponent("journal.json")
        try FileManager.default.removeItem(at: journalURL)
        try FileManager.default.createSymbolicLink(at: journalURL, withDestinationURL: outsideJournal)
        #expect(GenerationBatchStore.completedTransactionIDs(home: home).isEmpty)
    }

    @Test func phaseApprovedBatchesGetTheSameManifestAndAuthorityAsManualApproval() async throws {
        let (root, editor, original) = try await fixture(budget: 1)
        defer { cleanup(root) }
        editor.generationBatchCoordinator.startsApprovedBatches = false
        let workingRoot = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: workingRoot))
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            Gates(project: "demo", gates: [
                "brief": Gate(approved: true, approvedAt: "2026-10-16T08:00:00Z"),
                "frames": Gate(),
            ]),
            to: PipelineLayout.gatesFile
        )
        let unpriced = try await unpricedBatch(original, editor: editor)
        func framesBatch(_ source: GenerationBatch) throws -> GenerationBatch {
            try GenerationBatch(payload: .init(nonce: UUID(), projectKey: source.payload.projectKey,
                phase: "frames", items: source.payload.items))
        }
        func recoveries(_ batch: GenerationBatch) -> [String: GenerationBatchRecovery] {
            Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
                (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
            })
        }
        let home = try #require(editor.workingRoot)
        let authority = try GenerationExecutionAuthorityStore.live()

        for source in [original, unpriced] {
            let manual = try framesBatch(source)
            try editor.generationBatchCoordinator.present(manual, recoveries: recoveries(manual))
            await editor.generationBatchCoordinator.approve(editor: editor, expectedBatchID: manual.id,
                approval: manual.totalEUR == nil ? .acceptUnknownPrices : .verifiedPrices)
            #expect(editor.generationBatchCoordinator.pending == nil)

            _ = try #require(editor.phaseSpendApproval.grant(phase: "frames", editor: editor,
                coversUnknownPrices: manual.totalEUR == nil))
            #expect(!editor.agentService.isComposerBlocked)
            let automatic = try framesBatch(source)
            let result = try editor.agentService.presentGenerationBatch(automatic, recoveries: recoveries(automatic),
                origin: .direct, editor: editor)
            #expect(result.turnDisposition == .suspendTurn)
            #expect(editor.generationBatchCoordinator.autoApprovingPhase == "frames")
            for _ in 0..<500 where editor.generationBatchCoordinator.autoApprovingPhase != nil {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            #expect(editor.generationBatchCoordinator.autoApprovingPhase == nil)
            #expect(editor.generationBatchCoordinator.pending == nil)
            #expect(editor.phaseSpendApproval.current?.runs.count == 1)

            let manualRecord = try authority.load(projectKey: manual.payload.projectKey, batchID: manual.id)
            let automaticRecord = try authority.load(projectKey: automatic.payload.projectKey, batchID: automatic.id)
            #expect(manualRecord.batch == manual)
            #expect(automaticRecord.batch == automatic)
            #expect(automaticRecord.schema == manualRecord.schema)
            #expect(automaticRecord.retainedFiles == manualRecord.retainedFiles)
            #expect(automaticRecord.spendEvents.isEmpty && manualRecord.spendEvents.isEmpty)
            #expect(automaticRecord.journal.pricingOverrideItemIDs == manualRecord.journal.pricingOverrideItemIDs)
            #expect(automaticRecord.journal.revision == manualRecord.journal.revision)
            #expect(automaticRecord.journal.executions.map(\.state) == manualRecord.journal.executions.map(\.state))
            #expect(try GenerationBatchStore.load(id: automatic.id, home: home).authorityAvailable)
            editor.phaseSpendApproval.withdraw(editor: editor)
        }
    }

    @Test func anEndedPhaseApprovalNeverGrantsBatchAuthority() async throws {
        let (root, editor, original) = try await fixture(budget: 1)
        defer { cleanup(root) }
        editor.generationBatchCoordinator.startsApprovedBatches = false
        let workingRoot = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: workingRoot))
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            Gates(project: "demo", gates: [
                "brief": Gate(approved: true, approvedAt: "2026-10-16T08:00:00Z"),
                "frames": Gate(),
            ]),
            to: PipelineLayout.gatesFile
        )
        func framesBatch() throws -> GenerationBatch {
            try GenerationBatch(payload: .init(nonce: UUID(), projectKey: original.payload.projectKey,
                phase: "frames", items: original.payload.items))
        }
        func recoveries(_ batch: GenerationBatch) -> [String: GenerationBatchRecovery] {
            Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
                (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
            })
        }
        let authority = try GenerationExecutionAuthorityStore.live()
        let coordinator = editor.generationBatchCoordinator

        let automatic = try framesBatch()
        _ = try #require(editor.phaseSpendApproval.grant(phase: "frames", editor: editor))
        _ = try editor.agentService.presentGenerationBatch(automatic, recoveries: recoveries(automatic),
            origin: .direct, editor: editor)
        #expect(coordinator.autoApprovingPhase == "frames")
        editor.phaseSpendApproval.withdraw(editor: editor)
        for _ in 0..<500 where coordinator.autoApprovingPhase != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.pending?.id == automatic.id)
        #expect(coordinator.error == nil)
        #expect(try authority.loadIfPresent(projectKey: automatic.payload.projectKey, batchID: automatic.id) == nil)
        coordinator.decline(editor: editor)

        let late = try framesBatch()
        try coordinator.present(late, recoveries: recoveries(late))
        let grant = try #require(editor.phaseSpendApproval.grant(phase: "frames", editor: editor))
        editor.phaseSpendApproval.withdraw(editor: editor)
        await coordinator.approve(editor: editor, expectedBatchID: late.id,
            approval: late.totalEUR == nil ? .acceptUnknownPrices : .verifiedPrices, underPhaseApproval: grant)
        #expect(coordinator.pending?.id == late.id)
        #expect(coordinator.error == nil)
        #expect(try authority.loadIfPresent(projectKey: late.payload.projectKey, batchID: late.id) == nil)
        #expect(!FileManager.default.fileExists(
            atPath: workingRoot.appendingPathComponent("generation-batches/\(late.id)").path))
        coordinator.decline(editor: editor)

        await #expect(throws: PhaseSpendApprovalEnded.self) {
            _ = try await GenerationBatchStore.approve(late, editor: editor, authority: authority,
                confirm: { throw PhaseSpendApprovalEnded() })
        }
        #expect(try authority.loadIfPresent(projectKey: late.payload.projectKey, batchID: late.id) == nil)
    }

    @Test func aDurableApprovalIsApprovedEvenWhenItsProjectProjectionFails() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        let home = try #require(editor.workingRoot)
        try Data("not a folder".utf8).write(to: home.appendingPathComponent("generation-batches"))
        try coordinator.present(batch, recoveries: Dictionary(uniqueKeysWithValues: batch.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        }))

        await coordinator.approve(editor: editor, expectedBatchID: batch.id)

        #expect(coordinator.pending == nil)
        #expect(coordinator.error == nil)
        let authority = try GenerationExecutionAuthorityStore.live()
        #expect(try authority.loadIfPresent(projectKey: batch.payload.projectKey, batchID: batch.id) != nil)
        let stored = try GenerationBatchStore.load(id: batch.id, home: home)
        #expect(stored.authorityAvailable)
        #expect(coordinator.snapshots == [stored])
        #expect(coordinator.continuation(for: stored, editor: editor) == .queuedRequests)
        let canceled = try GenerationBatchStore.update(stored, editor: editor) { $0.cancelRemaining() }
        #expect(coordinator.snapshots == [canceled])
        #expect(coordinator.continuation(for: canceled, editor: editor) == nil)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home).journal.executions.allSatisfy { $0.state == .canceled })
        let existing = try await GenerationBatchStore.approve(batch, editor: editor)
        #expect(existing == canceled && coordinator.snapshots == [existing])
        try FileManager.default.removeItem(at: home.appendingPathComponent("generation-batches"))
        coordinator.cancelRemaining(batchID: batch.id, editor: editor)
        #expect(coordinator.error == nil)
    }

    @Test func saveAsAndAnotherHostKeepHistoryWithoutExecutableAuthority() async throws {
        let (root, editor, batch) = try await fixture()
        let authorityRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-authority-\(UUID().uuidString)")
        let host = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        defer {
            cleanup(root)
            try? FileManager.default.removeItem(at: authorityRoot)
        }
        _ = try await GenerationBatchStore.approve(batch, editor: editor, authority: host)
        let home = try #require(editor.workingRoot)

        let copied = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-save-as-\(UUID().uuidString).ngv")
        defer { try? FileManager.default.removeItem(at: copied) }
        try FileManager.default.copyItem(at: home, to: copied)
        _ = try ProjectIdentity.regenerate(at: copied)
        let saveAsHistory = try #require(try GenerationBatchStore.all(home: copied, authority: host).first)
        #expect(!saveAsHistory.authorityAvailable)
        #expect(saveAsHistory.journal.executions.allSatisfy { $0.state == .queued })

        let anotherHost = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        let foreignHistory = try GenerationBatchStore.load(id: batch.id, home: home, authority: anotherHost)
        #expect(!foreignHistory.authorityAvailable)
    }

    @Test func completedOutputBytesSurviveDiscardedRecovery() async throws {
        let (root, editor, batch) = try await fixture()
        let authorityRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-authority-\(UUID().uuidString)")
        let authority = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        defer {
            cleanup(root)
            try? FileManager.default.removeItem(at: authorityRoot)
        }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor, authority: authority)
        let home = try #require(editor.workingRoot)
        let item = batch.payload.items[0]
        let entries = placeholders(item, transaction: "output-transaction")
        let running = try GenerationBatchStore.update(approved, editor: editor, authority: authority) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id,
                transactionID: "output-transaction", placeholders: entries, batch: batch)
            try $0.recordProviderRequest(itemID: item.id, transactionID: "output-transaction",
                requestID: "provider-output", resumable: true)
        }
        let entry = try #require(entries.first)
        guard case .project(let path) = entry.source else { Issue.record("Expected a project output"); return }
        let outputURL = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("durable completed output".utf8)
        try bytes.write(to: outputURL)
        let receipt = GenerationBatchOutput(schema: "generation-batch-output/v1", batchID: batch.id,
            itemID: item.id, packageID: item.package.id, transactionID: "output-transaction",
            asset: entry, sha256: FileDigest.sha256(of: bytes))
        try authority.archiveOutput(receipt, home: home)
        try FileManager.default.removeItem(at: outputURL)
        let receiptPath = try GenerationBatchOutput.receiptPath(
            authorization: .init(batchID: batch.id, itemID: item.id), assetID: entry.id)
        try? FileManager.default.removeItem(at: home.appendingPathComponent(receiptPath))
        let restored = try GenerationBatchStore.load(id: batch.id, home: home, authority: authority)
        #expect(restored == running)
        #expect(restored.recoveredOutputs == [receipt])
        #expect(try Data(contentsOf: outputURL) == bytes)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(receiptPath).path))
        try GenerationBatchStore.reconcileRuntime([restored], editor: editor)
        #expect(editor.mediaAssets.contains(where: { $0.id == entry.id && $0.generationStatus == .none }))
        #expect(editor.mediaManifest.entries.contains(entry))

        // Another Mac has no execution record, only the project with its receipts.
        let anotherHost = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        let foreign = try GenerationBatchStore.load(id: batch.id, home: home, authority: anotherHost)
        #expect(!foreign.authorityAvailable)
        #expect(foreign.recoveredOutputs == [receipt])
        #expect(foreign.hasVerifiedOutput(entry.id, of: foreign.journal.executions[0]))
        try Data("replaced bytes".utf8).write(to: outputURL)
        #expect(try GenerationBatchStore.load(id: batch.id, home: home, authority: anotherHost).recoveredOutputs.isEmpty)
    }

    @Test func batchImagesAreCheckedAgainstOneLoadedArchive() async throws {
        let (root, editor, batch) = try await fixture()
        let authorityRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-authority-\(UUID().uuidString)")
        let authority = try GenerationExecutionAuthorityStore(root: authorityRoot, hostID: UUID().uuidString)
        defer {
            cleanup(root)
            try? FileManager.default.removeItem(at: authorityRoot)
        }
        let approved = try await GenerationBatchStore.approve(batch, editor: editor, authority: authority)
        let home = try #require(editor.workingRoot)
        let item = batch.payload.items[0]
        let entries = placeholders(item, transaction: "image-transaction")
        let running = try GenerationBatchStore.update(approved, editor: editor, authority: authority) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id,
                transactionID: "image-transaction", placeholders: entries, batch: batch)
            try $0.recordProviderRequest(itemID: item.id, transactionID: "image-transaction", requestID: "provider-image", resumable: true)
        }
        let entry = try #require(entries.first)
        guard case .project(let path) = entry.source else { Issue.record("Expected a project output"); return }
        let image = home.appendingPathComponent(path), bytes = Data("completed image".utf8)
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: image)
        let receipt = GenerationBatchOutput(schema: "generation-batch-output/v1", batchID: batch.id, itemID: item.id,
            packageID: item.package.id, transactionID: "image-transaction", asset: entry, sha256: FileDigest.sha256(of: bytes))
        try authority.archiveOutput(receipt, home: home)
        _ = try GenerationBatchStore.update(running, editor: editor, authority: authority) {
            try $0.finish(itemID: item.id, outputAssetIDs: [entry.id], batch: batch)
        }
        let snapshot = try GenerationBatchStore.load(id: batch.id, home: home, authority: authority)
        let key = GenerationBatchOutput.receiptKey(authorization: .init(batchID: batch.id, itemID: item.id), assetID: entry.id)
        let files = try #require(FileManager.default.enumerator(at: authorityRoot, includingPropertiesForKeys: nil)).allObjects.compactMap { $0 as? URL }
        try Data("damaged".utf8).write(to: #require(files.first { $0.lastPathComponent == key + "." + image.pathExtension }))
        #expect(throws: (any Error).self) { try GenerationBatchStore.load(id: batch.id, home: home, authority: authority) }
        #expect(try GenerationBatchOutput.images(of: snapshot, home: home) == [entry.id: receipt])
        try Data("replaced image".utf8).write(to: image)
        #expect(throws: (any Error).self) { try GenerationBatchOutput.images(of: snapshot, home: home) }
    }

    @Test func theImageQuestionShowsVerifiedImagesAndRefusesReplacedOnes() async throws {
        let (root, editor, source) = try await fixture()
        defer { cleanup(root) }
        let item = source.payload.items[0]
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: source.payload.projectKey, phase: nil, items: [item]))
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let home = try #require(editor.workingRoot)
        let entry = try #require(placeholders(item, transaction: "question").first)
        let running = try GenerationBatchStore.update(approved, editor: editor) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: "question", placeholders: [entry], batch: batch)
            try $0.recordProviderRequest(itemID: item.id, transactionID: "question", requestID: "question-job", resumable: true)
        }
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == nil)
        guard case .project(let path) = entry.source else { Issue.record("Expected a project output"); return }
        let image = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("completed image".utf8).write(to: image)
        let asset = MediaAsset(entry: entry, resolvedURL: image)
        editor.mediaAssets.append(asset)
        try await GenerationBatchOutput.record(asset: asset, authorization: .init(batchID: batch.id, itemID: item.id), editor: editor)
        _ = try GenerationBatchStore.update(running, editor: editor) {
            try $0.finish(itemID: item.id, outputAssetIDs: [entry.id], batch: batch)
        }
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == batch.id)
        let question = try #require(try await GeneratedImageQuestion.load(editor: editor, batchID: batch.id))
        #expect(question.outputs.map(\.id) == [entry.id])
        #expect(try question.outputs.first?.image.sha256 == FileDigest.sha256(of: image))
        try await question.validate(editor: editor, selected: [entry.id])
        #expect(await GeneratedImageQuestion.damage(editor: editor, batchID: batch.id) == nil)

        // A decision made in another chat of the project counts here too.
        let decision = AgentChoiceRecord(selections: [], attachmentNames: [], confirmed: true,
            generatedImageDecision: .init(batchID: batch.id, kept: [entry.id], regenerate: []))
        editor.agentService.sessions.append(ChatSession(title: "Other chat", messages: [AgentMessage(role: .user, blocks: [.text("Keep")],
            userPresentation: .init(choiceRecord: decision, typedText: nil))], isOpen: false))
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == nil)
        editor.agentService.sessions.removeLast()
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == batch.id)

        let service = editor.agentService
        var dialog = AgentDialog(id: "reopened", title: "Review", symbol: "photo", intro: nil, costHint: nil, confirmLabel: "Continue",
            textField: nil, sections: [], imageBatchID: batch.id)
        dialog.generatedImageQuestion = question
        func reopened() async throws -> AgentDialog? {
            var chat = ChatSession(title: "Reopened")
            chat.decision = .init(dialog: dialog, origin: .inAppChat(sessionID: chat.id), draft: AgentDialogDraft(),
                selections: [GeneratedImageQuestion.selectionKey: [entry.id]])
            service.sessions.append(chat)
            service.selectSession(chat.id)
            #expect(service.pendingDialog?.showsImages == false)
            for _ in 0..<1_000 where service.submittingDialogID != nil { try await Task.sleep(for: .milliseconds(10)) }
            return service.pendingDialog
        }
        #expect(try await reopened()?.generatedImageQuestion == question)
        #expect(service.dialogChoiceSelections[GeneratedImageQuestion.selectionKey] == [entry.id])
        service.abandonDialog()

        try Data("replaced image".utf8).write(to: image)
        #expect(try await reopened()?.showsImages == false)
        #expect(service.dialogSubmissionError != nil && editor.generatedImageQuestion == nil)
        service.abandonDialog()
        await #expect(throws: (any Error).self) { try await question.validate(editor: editor, selected: []) }
        // The damaged batch cannot be reviewed; the refusal names the way to ask how to continue.
        #expect(await GeneratedImageQuestion.damage(editor: editor, batchID: batch.id) != nil)
        await #expect { _ = try await GeneratedImageQuestion.load(editor: editor, batchID: batch.id) } throws: {
            $0.localizedDescription.contains("without imageBatchID")
        }
    }

    @Test func anImageDeliveredAfterTheDecisionIsAskedAboutAndDamageIsNamedPerImage() async throws {
        let (root, editor, source) = try await fixture()
        defer { cleanup(root) }
        var items = Array(source.payload.items.prefix(2))
        items[0].title = "Harbour"
        items[1].title = "Lighthouse"
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: source.payload.projectKey, phase: nil, items: items))
        let home = try #require(editor.workingRoot)
        var snapshot = try await GenerationBatchStore.approve(batch, editor: editor)
        var assets: [MediaAsset] = []
        for (index, item) in items.enumerated() {
            let transaction = "delivery-\(index)"
            var input = item.package.payload.generationInput
            input.spendTransactionId = transaction
            input.generationPackageID = item.package.id
            let asset = MediaAsset(id: "delivered-\(index)", url: home.appendingPathComponent(Project.mediaDirectoryName + "/delivered-\(index).png"),
                type: .image, name: item.purpose, duration: 1, generationInput: input)
            assets.append(asset)
            let entry = asset.toManifestEntry(projectURL: home)
            snapshot = try GenerationBatchStore.update(snapshot, editor: editor) {
                try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: transaction, placeholders: [entry], batch: batch)
                try $0.recordProviderRequest(itemID: item.id, transactionID: transaction, requestID: "job-\(index)", resumable: true)
            }
        }
        func deliver(_ index: Int) async throws {
            try FileManager.default.createDirectory(at: assets[index].url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("image \(index)".utf8).write(to: assets[index].url)
            editor.mediaAssets.append(assets[index])
            try await GenerationBatchOutput.record(asset: assets[index], authorization: .init(batchID: batch.id, itemID: items[index].id), editor: editor)
            snapshot = try GenerationBatchStore.update(snapshot, editor: editor) {
                try $0.finish(itemID: items[index].id, outputAssetIDs: [assets[index].id], batch: batch)
            }
        }
        func asked() async throws -> [String] {
            let question = try await GeneratedImageQuestion.load(editor: editor, batchID: batch.id)
            return (question?.outputs ?? []).map(\.id)
        }
        func decide(kept: [String], regenerate: [String]) {
            let record = AgentChoiceRecord(selections: [], attachmentNames: [], confirmed: true,
                generatedImageDecision: .init(batchID: batch.id, kept: kept, regenerate: regenerate))
            editor.agentService.sessions.append(ChatSession(title: "Decision", messages: [AgentMessage(role: .user, blocks: [.text("Decide")],
                userPresentation: .init(choiceRecord: record, typedText: nil))], isOpen: false))
        }

        try await deliver(0)
        snapshot = try GenerationBatchStore.update(snapshot, editor: editor) {
            try $0.stop(itemID: items[1].id, state: .blocked, detail: "The download failed.")
        }
        #expect(try await asked() == ["delivered-0"])
        decide(kept: [], regenerate: ["delivered-0"])
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == nil)

        // The late image needs its own decision; the decided one is not asked about again.
        try await deliver(1)
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == batch.id)
        #expect(try await asked() == ["delivered-1"])
        decide(kept: ["delivered-1"], regenerate: [])
        #expect(GeneratedImageQuestion.undecidedBatchID(editor: editor) == nil)
        #expect(try await asked() == ["delivered-0", "delivered-1"])

        // One replaced file is named alone, and a missing one comes back from the archive.
        try Data("replaced".utf8).write(to: assets[0].url)
        try FileManager.default.removeItem(at: assets[1].url)
        let named = try #require(await GeneratedImageQuestion.damage(editor: editor, batchID: batch.id))
        #expect(named.contains("Harbour"))
        #expect(!named.contains("Lighthouse"))
        #expect(try Data(contentsOf: assets[1].url) == Data("image 1".utf8))

        // A damaged archive with intact images names no image and suggests no new one.
        try Data("image 0".utf8).write(to: assets[0].url)
        #expect(await GeneratedImageQuestion.damage(editor: editor, batchID: batch.id) == nil)
        let store = try GenerationExecutionAuthorityStore.live()
        let key = GenerationBatchOutput.receiptKey(authorization: .init(batchID: batch.id, itemID: items[0].id), assetID: "delivered-0")
        try Data("damaged".utf8).write(to: store.root.appendingPathComponent(store.hostID).appendingPathComponent(batch.payload.projectKey)
            .appendingPathComponent(batch.id).appendingPathComponent("outputs/\(key).png"))
        let archive = try #require(await GeneratedImageQuestion.damage(editor: editor, batchID: batch.id))
        #expect(archive.contains("intact"))
        #expect(!archive.contains("Harbour") && !archive.contains("again"))
        await #expect(throws: (any Error).self) { _ = try await GeneratedImageQuestion.load(editor: editor, batchID: batch.id) }
    }

    @Test(arguments: [GenerationSpendEvent.Kind.charged, .settled, .released])
    func finalHostBillingRefusesACachedLateCommit(kind: GenerationSpendEvent.Kind) async throws {
        let hostKind: GenerationSpendEvent.Kind = kind == .released ? .reserved : kind == .settled ? .submitted : .settled
        let (root, editor, batch, events) = try await lateBillBatchFixture(hostKind: hostKind)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let key = try #require(ProjectIdentity.existingUUID(for: home))
        let store = try GenerationExecutionAuthorityStore.live()
        let stale = try store.load(projectKey: key, batchID: batch.batchID)
        let bill = GenerationPackageFixture.money(0.4)
        let target = ResolvedGenerationTarget(modelId: events[0].model, provider: .fal,
            endpoint: events[0].endpoint, binding: nil)
        let cached = GenerationAuthorization(transactionId: events[0].transactionId, target: target,
            estimate: events[0].money, projectMutationScope: try GenerationProjectMutationScope(projectHome: home, editor: editor),
            batchItem: batch)
        let closing = GenerationSpendEvent(transactionId: events[0].transactionId, kind: kind,
            model: target.modelId, provider: .fal, transport: .api, endpoint: target.endpoint,
            money: kind == .released ? nil : bill)
        try GenerationBatchStore.recordSpendEvent(closing, authorization: batch, editor: editor)
        let current = try store.load(projectKey: key, batchID: batch.batchID)
        let hostEvents = Array(events.prefix(kind == .released ? 1 : kind == .settled ? 2 : 3))
        #expect(current.spendEvents == hostEvents + [closing])
        try store.recordSpendEvent(closing, authorization: batch)
        #expect(try store.load(projectKey: key, batchID: batch.batchID) == current)
        #expect(editor.generationLog.spendEvents == events)
        editor.generationService.markFinished(authorization: cached, billed: bill, editor: editor)
        #expect(editor.generationLog.spendEvents == events)
        #expect(try store.load(projectKey: key, batchID: batch.batchID) == current)
        let repeated = GenerationSpendEvent(transactionId: events[0].transactionId, kind: .charged,
            model: target.modelId, provider: .fal, transport: .api, endpoint: target.endpoint, money: bill)
        do {
            _ = try store.update(expected: current, journal: current.journal, adding: [repeated])
            Issue.record("A second closing event must not bypass the spend writer through a journal update.")
        } catch {
            #expect(error.localizedDescription.contains("already has a final billing event"))
        }
        #expect(try store.load(projectKey: key, batchID: batch.batchID) == current)
        #expect(throws: GenerationRequestError.self) {
            _ = try store.update(expected: stale, journal: stale.journal, adding: [repeated])
        }
    }

    @Test func hostRecordWritersShareANonwaitingRecordLock() async throws {
        let (root, editor, batch, events) = try await lateBillBatchFixture()
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let key = try #require(ProjectIdentity.existingUUID(for: home))
        let store = try GenerationExecutionAuthorityStore.live()
        let independent = try GenerationExecutionAuthorityStore(root: store.root, hostID: store.hostID)
        let before = try store.load(projectKey: key, batchID: batch.batchID)
        let folder = store.root.appendingPathComponent(store.hostID).appendingPathComponent(key).appendingPathComponent(batch.batchID)
        let charged = GenerationSpendEvent(transactionId: events[0].transactionId, kind: .charged,
            model: events[0].model, provider: .fal, transport: .api, endpoint: events[0].endpoint,
            money: GenerationPackageFixture.money(0.4))
        do {
            let descriptor = open(folder.appendingPathComponent(".record.lock").path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            try #require(descriptor >= 0)
            defer { Darwin.close(descriptor) }
            try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
            do {
                try independent.recordSpendEvent(charged, authorization: batch)
                Issue.record("A competing spend write must refuse the held record lock.")
            } catch { #expect(error.localizedDescription.contains("being updated by another operation")) }
            do {
                _ = try independent.update(expected: before, journal: before.journal, adding: [charged])
                Issue.record("A competing journal write must use the same record lock.")
            } catch { #expect(error.localizedDescription.contains("being updated by another operation")) }
            #expect(try store.load(projectKey: key, batchID: batch.batchID) == before)
        }
        try independent.recordSpendEvent(charged, authorization: batch)
        let after = try store.load(projectKey: key, batchID: batch.batchID)
        #expect(after.spendEvents == events + [charged])
        #expect(throws: GenerationRequestError.self) {
            _ = try store.update(expected: before, journal: before.journal, adding: [charged])
        }
        #expect(try store.load(projectKey: key, batchID: batch.batchID) == after)
    }

    @Test func aChangedPendingBatchDoesNotInventAnApprovedPhaseRun() async throws {
        let (root, editor, original) = try await fixture(budget: 1)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        try YAMLArtifactStore(dataRoot: dataRoot).save(
            Gates(project: "demo", gates: ["brief": Gate(approved: true), "frames": Gate()]),
            to: PipelineLayout.gatesFile)
        let old = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: original.payload.projectKey,
            phase: "frames", items: original.payload.items))
        let replacement = try old.removing(itemIDs: [old.payload.items[0].id])
        let coordinator = editor.generationBatchCoordinator
        coordinator.startsApprovedBatches = false
        try coordinator.present(replacement, recoveries: Dictionary(uniqueKeysWithValues: replacement.payload.items.map { item in
            (item.id, GenerationBatchRecovery(options: []) { _, _ in item.package })
        }))
        let grant = try #require(editor.phaseSpendApproval.grant(phase: "frames", editor: editor))
        await coordinator.approveRecordingPhaseRun(old, editor: editor, grant: grant)
        #expect(coordinator.pending == replacement)
        #expect(editor.phaseSpendApproval.current?.runs.isEmpty == true)
        #expect(try GenerationBatchStore.all(home: home).isEmpty)
        await coordinator.approveRecordingPhaseRun(replacement, editor: editor, grant: grant)
        #expect(coordinator.pending == nil)
        #expect(editor.phaseSpendApproval.current?.runs.count == 1)
        #expect(try GenerationBatchStore.all(home: home).map(\.batch.id) == [replacement.id])
        #expect(try GenerationBatchStore.all(home: home).first?.journal.startedAutomatically == true)

        let runs = try #require(editor.phaseSpendApproval.current?.runs)
        let images = replacement.payload.items.reduce(0) { $0 + $1.package.imageCount }
        #expect(images > 0)
        #expect(runs.map { $0.counting(coordinator.snapshots) }.map(\.images) == [images])
        #expect(runs.map { $0.counting(coordinator.snapshots) }.map(\.costEUR) == [replacement.totalEUR])
        coordinator.cancelRemaining(batchID: replacement.id, editor: editor)
        #expect(runs.map { $0.counting(coordinator.snapshots) }.map(\.images) == [0])
        #expect(runs.map { $0.counting(coordinator.snapshots) }.map(\.costEUR) == [0])
    }

    @Test func aStoppedRequestCountsTheImagesItAlreadyStored() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let item = try #require(batch.payload.items.first { $0.package.imageCount > 0 })
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)
        let placeholders = self.placeholders(item, transaction: "stopped")
        let stopped = try GenerationBatchStore.update(approved, editor: editor) {
            try $0.beginSubmission(itemID: item.id, packageID: item.package.id, transactionID: "stopped",
                placeholders: placeholders, batch: batch)
            try $0.stop(itemID: item.id, state: .blocked, detail: "The connection was lost.")
            $0.cancelRemaining()
        }
        let run = PhaseSpendApproval.Run(id: "run", label: "Batch", detail: "", batchID: batch.id, at: Date())
        #expect(run.counting([stopped]).images == 0)
        let counted = run.counting([stopped], stored: [placeholders[0].id, "unrelated"])
        #expect(counted.images == 1)
        #expect(counted.costEUR == nil)
    }

    @Test func cancellationAfterFinalInputChecksCannotPublishThePackage() async throws {
        let (root, editor, batch) = try await fixture()
        defer { cleanup(root) }
        let original = batch.payload.items[0].package
        let snapshot = try await GenerationPackageInputs.restore(package: original, editor: editor)
        let package = try original.replacingPricing(estimate: GenerationPackageFixture.money(0.3), failure: nil)
        let home = try #require(editor.workingRoot)
        let packageURL = home.appendingPathComponent("generation-packages/\(package.id).json")
        let manifestURL = home.appendingPathComponent("generation-packages/\(package.id).inputs.json")
        let gate = PendingQuoteFixture()
        let pricing = try package.pricingInput()
        let publishing = Task {
            try await GenerationPackageInputs.persist(package: package, snapshot: snapshot, editor: editor,
                beforePublication: { _ = await gate.quote(package.payload.target, pricing) })
        }
        defer { publishing.cancel(); gate.finish() }
        for _ in 0..<400 where !gate.didStart { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gate.didStart)
        #expect(!FileManager.default.fileExists(atPath: packageURL.path))
        #expect(!FileManager.default.fileExists(atPath: manifestURL.path))
        publishing.cancel()
        gate.finish()
        await #expect(throws: CancellationError.self) { try await publishing.value }
        #expect(!FileManager.default.fileExists(atPath: packageURL.path))
        #expect(!FileManager.default.fileExists(atPath: manifestURL.path))
        try await GenerationPackageInputs.persist(package: package, snapshot: snapshot, editor: editor)
        try await GenerationPackageInputs.validate(package: package, editor: editor)
        #expect(try Data(contentsOf: packageURL) == GenerationPackageV1.canonicalData(package))
        #expect(try GenerationBatchStore.all(home: home).isEmpty)
        #expect(editor.generationLog.spendEvents.isEmpty)
    }
}
