import Foundation
import MCP
import NexGenEngine
import Testing
@testable import NexGenVideo

/// Serialized: the suite owns one shared HTTP fixture.
@Suite("Provider content refusals", .serialized)
@MainActor
struct ProviderContentRefusalTests {
    private final class HTTPFixture: URLProtocol, @unchecked Sendable {
        struct Reply: Sendable {
            let status: Int
            let body: String
        }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var replies: [String: Reply] = [:]
        nonisolated(unsafe) private static var captured: [String] = []

        /// Replies keyed by "METHOD path"; any other request fails.
        static func session(_ replies: [String: Reply]) -> URLSession {
            lock.withLock {
                self.replies = replies
                captured = []
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [HTTPFixture.self]
            return URLSession(configuration: configuration)
        }

        static func requests() -> [String] { lock.withLock { captured } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url else { return }
            let key = "\(request.httpMethod ?? "GET") \(url.path)"
            let reply = Self.lock.withLock { () -> Reply? in
                Self.captured.append(key)
                return Self.replies[key]
            }
            guard let reply, let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private static let endpoint = "fal-ai/gemini-25-flash-image/edit"
    private static let queue = "/fal-ai/gemini-25-flash-image/requests/"
    private static let refusalText = "The content could not be processed because it contained material flagged by a content checker."
    private static let refusalBody = #"{"detail":[{"loc":["body","prompt"],"msg":"\#(refusalText)","type":"content_policy_violation","categories":["violence","model_moderated"]}]}"#

    private func json(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    // MARK: - Classification

    @Test func onlyFalsTypedErrorIsARefusal() throws {
        let refusal = try #require(ProviderContentRefusal.fal(json(Self.refusalBody), endpoint: Self.endpoint))
        #expect(refusal.provider == .fal)
        #expect(refusal.endpoint == Self.endpoint)
        #expect(refusal.message == Self.refusalText)
        #expect(refusal.categories == ["violence", "model_moderated"])
        #expect(refusal.stage == nil)
        for other in [
            #"{"detail":[{"loc":["body"],"msg":"Flagged by the content policy.","type":"value_error"}]}"#,
            #"{"detail":"content_policy_violation","error_type":"bad_request"}"#,
        ] {
            let error = try json(other)
            #expect(ProviderContentRefusal.fal(error, endpoint: Self.endpoint) == nil)
        }
    }

    @Test func runwayNamesModerationAndItsStageInTheFailureCode() throws {
        let stages: [String: ProviderContentRefusal.Stage] = [
            "SAFETY.INPUT.TEXT": .request, "INPUT_PREPROCESSING.SAFETY.TEXT": .request, "SAFETY.OUTPUT.VIDEO": .output,
        ]
        for code in ["SAFETY.INPUT.TEXT", "INPUT_PREPROCESSING.SAFETY.TEXT", "SAFETY.OUTPUT.VIDEO", "SAFETY.OTHER"] {
            let refusal = try #require(ProviderContentRefusal.runway(task: ["failureCode": code, "failure": "Declined."]))
            #expect(refusal.stage == stages[code])
            #expect(refusal.code == code)
            #expect(refusal.message == "Declined.")
        }
    }

    @Test func otherRunwayFailuresAreNotRefusals() {
        for code in ["INTERNAL.BAD_OUTPUT.01", "INPUT_PREPROCESSING.INTERNAL", "ASSET.INVALID", "THIRD_PARTY.UNAVAILABLE", "INTERNAL"] {
            #expect(ProviderContentRefusal.runway(task: ["failureCode": code, "failure": "Content moderation"]) == nil)
        }
        #expect(ProviderContentRefusal.runway(task: ["failure": "Content moderation"]) == nil)
    }

    @Test func aRefusedFalResultEndsTheRunWithoutRetryOrCancellation() async throws {
        let result = "GET \(Self.queue)job"
        let session = HTTPFixture.session([
            "\(result)/status": .init(status: 200, body: #"{"status":"COMPLETED"}"#),
            result: .init(status: 422, body: Self.refusalBody),
        ])
        defer { session.invalidateAndCancel() }
        let client = FalClient(apiKey: "test-key", session: session, pollIntervalNanoseconds: 0, retryBaseDelayNanoseconds: 0)
        do {
            _ = try await client.result(endpoint: Self.endpoint, requestId: "job")
            Issue.record("Expected the refused request to throw")
        } catch {
            #expect(GenerationService.contentRefusal(in: error)?.message == Self.refusalText)
            #expect(GenerationService.providerRunEnded(after: error))
        }
        #expect(HTTPFixture.requests() == ["\(result)/status", result])
    }

    @Test func anotherFal422StaysAnInputErrorAtSubmissionAndResult() async throws {
        let input = #"{"detail":[{"loc":["body","duration"],"msg":"Unsupported duration.","type":"value_error"}]}"#
        let result = "GET \(Self.queue)job"
        let session = HTTPFixture.session([
            "POST /\(Self.endpoint)": .init(status: 422, body: input),
            "\(result)/status": .init(status: 200, body: #"{"status":"COMPLETED"}"#),
            result: .init(status: 422, body: input),
        ])
        defer { session.invalidateAndCancel() }
        let client = FalClient(apiKey: "test-key", session: session, pollIntervalNanoseconds: 0, retryBaseDelayNanoseconds: 0)
        await #expect(throws: GenerationBackendError.self) {
            _ = try await client.submit(endpoint: Self.endpoint, inputBody: Data("{}".utf8))
        }
        do {
            _ = try await client.result(endpoint: Self.endpoint, requestId: "job")
            Issue.record("Expected the invalid request to throw")
        } catch {
            #expect(GenerationService.contentRefusal(in: error) == nil)
            #expect(error.localizedDescription.contains("Unsupported duration."))
        }
    }

    // MARK: - Log

    private func dataRoot(_ revision: ProductionKnowledgeRevisionV1) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-refusals-\(UUID().uuidString)")
            .appendingPathComponent("pipeline")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("project: demo\nmode: beat\n".utf8).write(to: root.appendingPathComponent(PipelineLayout.projectFile))
        try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: root)
        return root
    }

    private func shotInput() -> GenerationInput {
        var input = GenerationInput(prompt: "The mouse turns left.", model: "seedance", duration: 4, aspectRatio: "16:9")
        input.promptShotId = "s001"
        input.promptShotFingerprint = "plan"
        return input
    }

    private func record(transaction: String?, input: GenerationInput?, at date: Date = Date()) -> ProviderRefusalRecord {
        ProviderRefusalRecord(
            refusal: .init(provider: .fal, endpoint: Self.endpoint, stage: nil, code: "content_policy_violation", message: Self.refusalText),
            target: ResolvedGenerationTarget(modelId: "seedance", provider: .fal, endpoint: Self.endpoint, binding: nil),
            package: nil, input: input, asset: "Close-up", requestID: "secret-request", transactionID: transaction, spendEventID: nil, at: date)
    }

    @Test func identicalRefusalsAreSeparateRowsAndEarlierRowsNeverChange() throws {
        let root = try dataRoot(.v3_6_0)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let file = root.appendingPathComponent(ProviderRefusalLog.filename)

        #expect(try ProviderRefusalLog.append(record(transaction: "one", input: shotInput()), dataRoot: root))
        let first = try Data(contentsOf: file)
        #expect(try ProviderRefusalLog.append(record(transaction: "two", input: shotInput()), dataRoot: root))
        #expect(try Data(contentsOf: file).starts(with: first))
        #expect(try !ProviderRefusalLog.append(record(transaction: "two", input: shotInput()), dataRoot: root))
        #expect(try ProviderRefusalLog.append(record(transaction: nil, input: nil), dataRoot: root))

        let rows = try ProviderRefusalLog.load(dataRoot: root).records
        #expect(rows.map(\.transactionID) == ["one", "two", nil])
        #expect(rows[0].shotID == "s001")
        #expect(rows[0].planRevision == "plan")
        #expect(rows[0].requestID == "secret-request")
        #expect(rows[0].message == Self.refusalText)
        #expect(rows[0].unknown.contains("stage"))
        #expect(!rows[0].unknown.contains("shotID"))
        #expect(rows[2].unknown.contains("shotID"))
        #expect(rows[2].unknown.contains("promptSHA256"))
    }

    @Test func aDamagedRowIsReportedAndKeptNotDropped() throws {
        let root = try dataRoot(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let file = root.appendingPathComponent(ProviderRefusalLog.filename)
        try Data("{\"schema\":".utf8).write(to: file)

        #expect(try ProviderRefusalLog.append(record(transaction: "one", input: shotInput()), dataRoot: root))
        #expect(try Data(contentsOf: file).starts(with: Data("{\"schema\":\n".utf8)))
        let report = try ProviderRefusalLog.report(shotID: "s001", dataRoot: root)
        #expect((report["provider_refusals"] as? [Any])?.count == 1)
        #expect(report["provider_refusals_unreadable_rows"] as? Int == 1)
    }

    @Test func theAgentReadsAShotsRefusalsWithoutRequestIDsInA382Project() throws {
        let current = try dataRoot(.v3_8_2), older = try dataRoot(.v3_6_0)
        defer {
            for root in [current, older] { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        }
        for root in [current, older] {
            #expect(try ProviderRefusalLog.append(record(transaction: "one", input: shotInput()), dataRoot: root))
        }

        let report = try ProviderRefusalLog.report(shotID: "s001", dataRoot: current)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
        #expect(text.contains(Self.refusalText))
        #expect(!text.contains("secret-request"))
        #expect(try ProviderRefusalLog.report(shotID: "s002", dataRoot: current).isEmpty)
        #expect(try ProviderRefusalLog.report(shotID: "s001", dataRoot: older).isEmpty)
    }

    @Test func refusalsNeverCountAsRolls() throws {
        let root = try dataRoot(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let policy = TakeIterationPolicyV1()
        let before = try TakeRepairPlan.assessment(input: shotInput(), dataRoot: root, policy: policy)
        for index in 0...policy.rollsPerPrompt {
            #expect(try ProviderRefusalLog.append(record(transaction: "refused-\(index)", input: shotInput()), dataRoot: root))
        }

        #expect(try TakeRepairPlan.assessment(input: shotInput(), dataRoot: root, policy: policy) == before)
        #expect(before.iterations.isEmpty)
        #expect(try TakeRepairPlan.excessRolls(shotID: "s001", dataRoot: root, policy: policy).isEmpty)
    }

    // MARK: - Batch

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
        return [MediaAsset(id: "output-\(item.id)", url: root.appendingPathComponent(Project.mediaDirectoryName + "/\(item.id).png"),
            type: .image, name: item.purpose, duration: 1, generationInput: input).toManifestEntry(projectURL: root)]
    }

    /// A project pinned to `revision` and two prepared packages.
    private func preparedProject(_ revision: ProductionKnowledgeRevisionV1) async throws -> (URL, EditorViewModel, GenerationPackageV1, GenerationPackageV1) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-refused-batch-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        let pipeline = root.appendingPathComponent("pipeline")
        try FileManager.default.createDirectory(at: pipeline, withIntermediateDirectories: true)
        try Data("project: demo\nmode: beat\n".utf8).write(to: pipeline.appendingPathComponent(PipelineLayout.projectFile))
        let brief = try Brief(project: "demo", generated: "2026-10-10", mission: .demo,
            targetPlatform: "web", aspectRatio: .landscape16x9, projectMode: "beat", budgetEur: 100,
            conceptType: .abstract, visualMedium: .liveActionRealistic, figures: .none, lyricsIntegration: .ignored)
        try YAMLArtifactStore(dataRoot: pipeline).save(brief, to: PipelineLayout.briefFile)
        try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: pipeline)
        let editor = EditorViewModel()
        editor.projectURL = root
        let (refusedGeneration, refusedPackage) = try await GenerationPackageFixture.prepare(editor: editor, endpoint: Self.endpoint)
        let (otherGeneration, otherPackage) = try await GenerationPackageFixture.prepare(editor: editor, model: "fixture-image-two")
        for (generation, package) in [(refusedGeneration, refusedPackage), (otherGeneration, otherPackage)] {
            try await GenerationPackageInputs.persist(package: package, snapshot: try #require(generation.references), editor: editor)
        }
        let coordinator = editor.generationBatchCoordinator
        coordinator.catalogReadiness = {}
        coordinator.providerActivation = { ProviderActivation() }
        return (root, editor, refusedPackage, otherPackage)
    }

    /// Runs a batch until no provider can take its next item, which pauses it with that item still queued.
    private func runUntilUnsent(_ batch: GenerationBatch, editor: EditorViewModel) async throws {
        let coordinator = editor.generationBatchCoordinator
        coordinator.start(batchID: batch.id, editor: editor)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while coordinator.activeBatchID != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(coordinator.activeBatchID == nil && coordinator.pausedBatches[batch.id]?.reason == .requestRefused)
    }

    /// Three items: a submitted fal job the provider refuses, another view of the same character, and an unrelated prop.
    private func runRefusedBatch(_ revision: ProductionKnowledgeRevisionV1) async throws -> (URL, EditorViewModel, GenerationBatch) {
        let (root, editor, refusedPackage, otherPackage) = try await preparedProject(revision)
        let home = try #require(editor.workingRoot)
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: refusedPackage.payload.binding.projectKey, phase: nil, items: [
            .init(id: UUID().uuidString, purpose: "Anna, front", package: refusedPackage, sheetSubject: .init(kind: .character, name: "Anna", view: "front")),
            .init(id: UUID().uuidString, purpose: "Anna, back", package: otherPackage, sheetSubject: .init(kind: .character, name: "Anna", view: "back")),
            .init(id: UUID().uuidString, purpose: "Lantern", package: otherPackage, sheetSubject: .init(kind: .prop, name: "Lantern", view: "front")),
        ]))
        let approved = try await GenerationBatchStore.approve(batch, editor: editor)

        let item = batch.payload.items[0], transaction = UUID().uuidString, target = refusedPackage.payload.target
        let reservation = GenerationSpendEvent(transactionId: transaction, kind: .reserved, model: target.modelId,
            provider: target.provider, transport: target.transport, endpoint: target.endpoint, money: refusedPackage.payload.estimate)
        editor.generationLog.spendEvents = [reservation]
        _ = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: refusedPackage.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: batch)
        }
        #expect(editor.generationService.markSubmitted(
            authorization: GenerationAuthorization(transactionId: transaction, target: target, estimate: refusedPackage.payload.estimate,
                projectMutationScope: try GenerationProjectMutationScope(projectHome: home, editor: editor),
                generationPackage: refusedPackage, batchItem: .init(batchID: batch.id, itemID: item.id)),
            providerRequestId: "refused-job", resumable: true, editor: editor))

        let output = home.appendingPathComponent(Project.mediaDirectoryName + "/\(item.id).png")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: output)

        let session = HTTPFixture.session([
            "GET \(Self.queue)refused-job/status": .init(status: 200, body: #"{"status":"COMPLETED"}"#),
            "GET \(Self.queue)refused-job": .init(status: 422, body: Self.refusalBody),
        ])
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "provider-key" },
            falCharge: { _, _, _ in nil }, mcpClient: { _ in nil })
        try await runUntilUnsent(batch, editor: editor)
        session.finishTasksAndInvalidate()
        #expect(HTTPFixture.requests() == ["GET \(Self.queue)refused-job/status", "GET \(Self.queue)refused-job"])
        return (root, editor, batch)
    }

    @Test func aRefusalHoldsTheSameAssetAndLetsUnrelatedItemsContinue() async throws {
        let (root, editor, batch) = try await runRefusedBatch(.v3_8_2)
        defer { cleanup(root) }
        defer { editor.generationBatchCoordinator.cancelForClose() }
        let home = try #require(editor.workingRoot)
        let journal = try GenerationBatchStore.load(id: batch.id, home: home).journal
        let executions = journal.executions

        #expect(executions.map(\.state) == [.failed, .blocked, .queued])
        #expect(executions.map(\.refusal) == [.refused, .held, nil])
        let statement = try #require(executions[0].detail)
        #expect(statement.contains("fal.ai refused this request in its content check."))
        #expect(statement.contains("The cause is not known."))
        #expect(!statement.contains("refused-job"))
        #expect(executions[1].detail?.contains("“Anna, front”") == true)
        #expect(executions[1].transactionID == nil)
        #expect(GenerationBatchCoordinator.refusalSummary(journal).contains("Held and not sent"))

        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let rows = try ProviderRefusalLog.load(dataRoot: dataRoot).records
        #expect(rows.count == 1)
        #expect(rows.first?.requestID == "refused-job")
        #expect(rows.first?.asset == "Anna, front")
        #expect(rows.first?.message == Self.refusalText)
        #expect(rows.first?.promptRevision == batch.payload.items[0].package.payload.promptRevisionID)
        #expect(rows.first?.spendEventID == editor.generationLog.spendEvents.last(where: { $0.kind == .settled })?.id)

        let notice = try #require(editor.generationBatchCoordinator.activityNotices(projectID: editor.projectId).first)
        #expect(notice.refused)
    }

    @Test func aRefusalInA360ProjectIsOnlyRecorded() async throws {
        let (root, editor, batch) = try await runRefusedBatch(.v3_6_0)
        defer { cleanup(root) }
        defer { editor.generationBatchCoordinator.cancelForClose() }
        let home = try #require(editor.workingRoot)
        let journal = try GenerationBatchStore.load(id: batch.id, home: home).journal

        // The provider confirmed the end, so the job is over; nothing else is held.
        #expect(journal.executions.map(\.state) == [.failed, .queued, .queued])
        #expect(journal.executions[0].detail?.contains(Self.refusalText) == true)
        #expect(!String(decoding: try GenerationPackageV1.canonicalData(journal), as: UTF8.self).contains("\"refusal\""))
        #expect(GenerationBatchCoordinator.refusalSummary(journal).isEmpty)
        let dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        #expect(try ProviderRefusalLog.load(dataRoot: dataRoot).records.count == 1)
    }

    @Test(arguments: [ProductionKnowledgeRevisionV1.v3_6_0, .v3_8_2])
    func onlyAnApprovalAfterTheRefusalReleasesAnotherBatch(revision: ProductionKnowledgeRevisionV1) async throws {
        let (root, editor, refusedPackage, otherPackage) = try await preparedProject(revision)
        defer { cleanup(root) }
        defer { editor.generationBatchCoordinator.cancelForClose() }
        let home = try #require(editor.workingRoot), dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        func batch() throws -> GenerationBatch {
            try GenerationBatch(payload: .init(nonce: UUID(), projectKey: refusedPackage.payload.binding.projectKey, phase: nil, items: [
                .init(id: UUID().uuidString, purpose: "Anna, back", package: otherPackage, sheetSubject: .init(kind: .character, name: "Anna", view: "back")),
                .init(id: UUID().uuidString, purpose: "The same request", package: refusedPackage),
                .init(id: UUID().uuidString, purpose: "Lantern", package: otherPackage, sheetSubject: .init(kind: .prop, name: "Lantern", view: "front")),
            ]))
        }
        let older = try batch(), newer = try batch()
        // Two clock reads in a row can be equal, and an approval at the time of the refusal does not cover it.
        let refusedAt = Date()
        _ = try await GenerationBatchStore.approve(older, editor: editor, at: refusedAt.addingTimeInterval(-1))
        _ = try await GenerationBatchStore.approve(newer, editor: editor, at: refusedAt.addingTimeInterval(1))
        // Only the file knows this refusal, as after a restart.
        #expect(try ProviderRefusalLog.append(ProviderRefusalRecord(
            refusal: .init(provider: .fal, endpoint: Self.endpoint, stage: nil, code: "content_policy_violation", message: Self.refusalText),
            target: refusedPackage.payload.target, package: refusedPackage, input: nil, asset: "Anna, front",
            sheetSubject: .init(kind: .character, name: "Anna", view: "front"), requestID: "elsewhere",
            transactionID: "another-batch", spendEventID: nil, at: refusedAt), dataRoot: dataRoot))
        let atTheSameTime = try ProviderRefusalLog.refusal(binding: refusedPackage.refusalScope(), approvedAt: refusedAt, home: home)
        #expect((atTheSameTime != nil) == (revision == .v3_8_2))

        try await runUntilUnsent(older, editor: editor)
        let held = try GenerationBatchStore.load(id: older.id, home: home).journal.executions
        if revision == .v3_8_2 {
            #expect(held.map(\.state) == [.blocked, .blocked, .queued])
            #expect(held.map(\.refusal) == [.held, .held, nil])
            #expect(held[0].detail?.contains("“Anna, front”") == true)
        } else {
            #expect(held.allSatisfy { $0.state == .queued && $0.refusal == nil })
        }

        try await runUntilUnsent(newer, editor: editor)
        #expect(try GenerationBatchStore.load(id: newer.id, home: home).journal.executions
            .allSatisfy { $0.state == .queued && $0.refusal == nil })
    }

    @Test func aRefusalMissingFromTheProjectRecordStillHoldsAnotherBatch() async throws {
        let (root, editor, refusedPackage, otherPackage) = try await preparedProject(.v3_8_2)
        defer { cleanup(root) }
        defer { editor.generationBatchCoordinator.cancelForClose() }
        let home = try #require(editor.workingRoot), dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        func batch(_ view: String, _ package: GenerationPackageV1) throws -> GenerationBatch {
            try GenerationBatch(payload: .init(nonce: UUID(), projectKey: refusedPackage.payload.binding.projectKey, phase: nil, items: [
                .init(id: UUID().uuidString, purpose: "Anna, \(view)", package: package, sheetSubject: .init(kind: .character, name: "Anna", view: view)),
            ]))
        }
        let refused = try batch("front", refusedPackage), older = try batch("back", otherPackage), newer = try batch("side", otherPackage)
        let approved = try await GenerationBatchStore.approve(refused, editor: editor)
        _ = try await GenerationBatchStore.approve(older, editor: editor)

        let item = refused.payload.items[0], transaction = UUID().uuidString, target = refusedPackage.payload.target
        let reservation = GenerationSpendEvent(transactionId: transaction, kind: .reserved, model: target.modelId,
            provider: target.provider, transport: target.transport, endpoint: target.endpoint, money: refusedPackage.payload.estimate)
        editor.generationLog.spendEvents = [reservation]
        let submitted = try GenerationBatchStore.update(approved, editor: editor, addingSpendEvents: [reservation]) {
            try $0.beginSubmission(itemID: item.id, packageID: refusedPackage.id, transactionID: transaction,
                placeholders: placeholders(item, transaction: transaction), batch: refused)
        }
        _ = try GenerationBatchStore.update(submitted, editor: editor) {
            try $0.stop(itemID: item.id, state: .failed, detail: "Refused.", refusal: .refused)
        }
        _ = try await GenerationBatchStore.approve(newer, editor: editor)
        #expect(try ProviderRefusalLog.load(dataRoot: dataRoot).records.isEmpty)

        let held = try GenerationBatchStore.load(id: older.id, home: home)
        #expect(try held.refusalHold(itemID: older.payload.items[0].id, home: home)?.contains("“Anna, front”") == true)
        #expect(!ProviderRefusalLog.permitsAutomaticStart(of: older.payload.items.map { $0.refusalScope },
            approvedAt: held.journal.approvedAt, home: home))
        // Approving again after the refusal is the decision about it.
        let released = try GenerationBatchStore.load(id: newer.id, home: home)
        #expect(try released.refusalHold(itemID: newer.payload.items[0].id, home: home) == nil)
    }

    @Test func aDamagedJournalAsksTheUserUnlessThisMacsRecordTells() async throws {
        let (root, editor, package, _) = try await preparedProject(.v3_8_2)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot), dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey, phase: nil, items: [
            .init(id: UUID().uuidString, purpose: "Anna, front", package: package),
        ]))
        _ = try await GenerationBatchStore.approve(batch, editor: editor)
        func permits() -> Bool { ProviderRefusalLog.permitsAutomaticStart(of: [package.refusalScope()], approvedAt: nil, home: home) }
        #expect(permits())

        let journal = home.appendingPathComponent("generation-batches/\(batch.id)/journal.json")
        let bytes = try Data(contentsOf: journal)
        try bytes.prefix(bytes.count / 2).write(to: journal)
        #expect(permits())

        try GenerationExecutionAuthorityStore.live().removeForTesting(projectKey: batch.payload.projectKey, batchID: batch.id)
        #expect(!permits())
        try bytes.write(to: journal)
        #expect(permits())
    }

    @Test func aNewerRefusalBindsItsShotAndNoAutomaticStartOverridesIt() throws {
        let current = try dataRoot(.v3_8_2), older = try dataRoot(.v3_6_0)
        defer {
            for root in [current, older] { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        }
        let refusedAt = Date(), before = refusedAt.addingTimeInterval(-0.5), after = refusedAt.addingTimeInterval(0.5)
        for root in [current, older] {
            #expect(try ProviderRefusalLog.append(record(transaction: "one", input: shotInput(), at: refusedAt), dataRoot: root))
        }
        let home = current.deletingLastPathComponent()
        let shot = ProviderRefusalScope(shotID: "s001", sheetSubject: nil, requestSHA256: "request")
        let other = ProviderRefusalScope(shotID: "s002", sheetSubject: nil, requestSHA256: "request")

        #expect(try ProviderRefusalLog.refusal(binding: shot, approvedAt: before, home: home)?.transactionID == "one")
        #expect(try ProviderRefusalLog.refusal(binding: shot, approvedAt: after, home: home) == nil)
        #expect(try ProviderRefusalLog.refusal(binding: other, approvedAt: before, home: home) == nil)
        #expect(try ProviderRefusalLog.refusal(binding: shot, approvedAt: before, home: older.deletingLastPathComponent()) == nil)

        #expect(!ProviderRefusalLog.permitsAutomaticStart(of: [other, shot], approvedAt: before, home: home))
        #expect(!ProviderRefusalLog.permitsAutomaticStart(of: [shot], approvedAt: nil, home: home))
        #expect(ProviderRefusalLog.permitsAutomaticStart(of: [shot], approvedAt: after, home: home))
        #expect(ProviderRefusalLog.permitsAutomaticStart(of: [other], approvedAt: nil, home: home))

        let file = current.appendingPathComponent(ProviderRefusalLog.filename)
        try (Data(contentsOf: file) + Data("{damaged\n".utf8)).write(to: file)
        #expect(!ProviderRefusalLog.permitsAutomaticStart(of: [other], approvedAt: nil, home: home))
    }

    private func pipelineEditor(_ revision: ProductionKnowledgeRevisionV1) throws -> (URL, EditorViewModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-refused-run-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        let pipeline = root.appendingPathComponent("pipeline")
        try FileManager.default.createDirectory(at: pipeline, withIntermediateDirectories: true)
        try Data("project: demo\nmode: beat\n".utf8).write(to: pipeline.appendingPathComponent(PipelineLayout.projectFile))
        try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: pipeline)
        let editor = EditorViewModel()
        editor.projectURL = root
        let home = try #require(editor.workingRoot)
        return (root, editor, try #require(DataRootResolver.dataRoot(of: home)))
    }

    @Test func aSingleRequestReleasedBeforeTheRefusalIsNotSent() async throws {
        let (root, editor, dataRoot) = try pipelineEditor(.v3_8_2)
        defer { cleanup(root) }
        let refusedAt = Date()
        #expect(try ProviderRefusalLog.append(record(transaction: "refused", input: shotInput(), at: refusedAt), dataRoot: dataRoot))
        editor.generationService.reconciliation.providerKey = { _ in nil }
        let target = ResolvedGenerationTarget(modelId: "seedance", provider: .fal, endpoint: Self.endpoint, binding: nil)
        for (transaction, offset) in [("released-before", -1.0), ("released-after", 1.0), ("never-released", nil)] as [(String, Double?)] {
            // Pricing and checks can write the reservation long after the user's decision.
            editor.generationLog.spendEvents.append(GenerationSpendEvent(transactionId: transaction, kind: .reserved,
                model: target.modelId, provider: target.provider, transport: target.transport, endpoint: target.endpoint,
                createdAt: refusedAt.addingTimeInterval(2)))
            var authorization = GenerationAuthorization(transactionId: transaction, target: target, estimate: nil)
            authorization.approvedAt = offset.map { refusedAt.addingTimeInterval($0) }
            let id = editor.generationService.generate(genInput: shotInput(), assetType: .image, placeholderDuration: 1,
                buildParams: { _ in .image(.init(prompt: "The mouse turns left.", aspectRatio: "16:9", resolution: nil,
                    quality: nil, imageURLs: [], numImages: 1)) },
                fileExtension: "png", projectURL: editor.workingRoot, editor: editor,
                authorization: authorization)
            await editor.generationService.waitForGeneration(placeholderId: id)
            let asset = try #require(editor.mediaAssets.first { $0.id == id })
            guard case .failed(let message) = asset.generationStatus else {
                Issue.record("Neither request can finish without a provider key.")
                continue
            }
            #expect(message.contains("Not sent. The provider's content check refused “Close-up”") == (offset != 1.0))
        }
        #expect(!editor.generationLog.spendEvents.contains { $0.kind == .submitted })
    }

    /// Runs `beforeSend` while the provider's tools are read, and counts what is sent.
    private actor WaitingMCPClient: MCPStatusClient {
        private(set) var sent = 0
        private let beforeSend: @Sendable () throws -> Void

        init(beforeSend: @escaping @Sendable () throws -> Void) { self.beforeSend = beforeSend }

        func callTool(name: String, arguments: [String: Value]) async throws -> [String] {
            sent += 1
            return [#"{"status":"failed","message":"Fixture"}"#]
        }

        func discoverTools() async throws -> [MCPProviderClient.DiscoveredTool] {
            try beforeSend()
            let text: Value = .object(["type": .string("string")])
            return [MCPProviderClient.DiscoveredTool(name: "generate_image", description: nil,
                inputSchema: .object(["type": .string("object"), "properties": .object(["prompt": text, "aspect_ratio": text])]),
                outputSchema: .object(["type": .string("object"), "properties": .object([
                    "result": .object(["type": .string("object"), "properties": .object(["url": text])]),
                ])]))]
        }

        func disconnect() async {}
    }

    @Test(arguments: [true, false])
    func aRefusalDuringThePreparationStopsTheSend(refusedMeanwhile: Bool) async throws {
        let (root, editor, dataRoot) = try pipelineEditor(.v3_8_2)
        defer { cleanup(root) }
        let approvedAt = Date()
        let refusal = record(transaction: "refused", input: shotInput(), at: approvedAt.addingTimeInterval(1))
        let client = WaitingMCPClient { if refusedMeanwhile { _ = try ProviderRefusalLog.append(refusal, dataRoot: dataRoot) } }
        editor.generationService.reconciliation = ProviderRunReconciliation(mcpClient: { _ in client })
        let target = ResolvedGenerationTarget(modelId: "seedance", provider: .higgsfield, endpoint: "generate_image",
            binding: ProviderBinding(provider: .higgsfield, transport: .mcp, kind: .generation, providerRef: "generate_image", billing: .perCall))
        editor.generationLog.spendEvents = [GenerationSpendEvent(transactionId: "run", kind: .reserved, model: target.modelId,
            provider: target.provider, transport: target.transport, endpoint: target.endpoint)]
        var authorization = GenerationAuthorization(transactionId: "run", target: target, estimate: nil)
        authorization.approvedAt = approvedAt
        let id = editor.generationService.generate(genInput: shotInput(), assetType: .image, placeholderDuration: 1,
            buildParams: { _ in .image(.init(prompt: "The mouse turns left.", aspectRatio: "16:9", resolution: nil,
                quality: nil, imageURLs: [], numImages: 1)) },
            fileExtension: "png", projectURL: editor.workingRoot, editor: editor, authorization: authorization)
        await editor.generationService.waitForGeneration(placeholderId: id)

        #expect(await client.sent == (refusedMeanwhile ? 0 : 1))
        #expect(editor.generationLog.spendEvents.contains { $0.kind == .released } == refusedMeanwhile)
    }

    @Test("an automatic start also stops for a refusal nobody can match, up to the send", arguments: [true, false])
    func anUnmatchedRefusalDuringThePreparationStopsAnAutomaticStart(automatic: Bool) async throws {
        let (root, editor, dataRoot) = try pipelineEditor(.v3_8_2)
        defer { cleanup(root) }
        let approvedAt = Date()
        let refusal = record(transaction: "lost", input: nil, at: approvedAt.addingTimeInterval(1))
        let client = WaitingMCPClient { _ = try ProviderRefusalLog.append(refusal, dataRoot: dataRoot) }
        editor.generationService.reconciliation = ProviderRunReconciliation(mcpClient: { _ in client })
        let target = ResolvedGenerationTarget(modelId: "seedance", provider: .higgsfield, endpoint: "generate_image",
            binding: ProviderBinding(provider: .higgsfield, transport: .mcp, kind: .generation, providerRef: "generate_image", billing: .perCall))
        editor.generationLog.spendEvents = [GenerationSpendEvent(transactionId: "run", kind: .reserved, model: target.modelId,
            provider: target.provider, transport: target.transport, endpoint: target.endpoint)]
        var authorization = GenerationAuthorization(transactionId: "run", target: target, estimate: nil)
        authorization.approvedAt = approvedAt
        authorization.startedAutomatically = automatic
        let id = editor.generationService.generate(genInput: shotInput(), assetType: .image, placeholderDuration: 1,
            buildParams: { _ in .image(.init(prompt: "The mouse turns left.", aspectRatio: "16:9", resolution: nil,
                quality: nil, imageURLs: [], numImages: 1)) },
            fileExtension: "png", projectURL: editor.workingRoot, editor: editor, authorization: authorization)
        await editor.generationService.waitForGeneration(placeholderId: id)

        #expect(await client.sent == (automatic ? 0 : 1))
        #expect(editor.generationLog.spendEvents.contains { $0.kind == .released } == automatic)
    }

    @Test func anUnmatchedRefusalHoldsOnlyABatchThatStartedWithoutACard() async throws {
        let (root, editor, package, _) = try await preparedProject(.v3_8_2)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot), dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        let refusedAt = Date()
        #expect(try ProviderRefusalLog.append(record(transaction: "lost", input: nil, at: refusedAt), dataRoot: dataRoot))
        for (automatic, offset) in [(true, -1.0), (false, -1.0), (true, 1.0)] {
            let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: package.payload.binding.projectKey, phase: nil, items: [
                .init(id: UUID().uuidString, purpose: "Lantern", package: package),
            ]))
            _ = try await GenerationBatchStore.approve(batch, editor: editor, at: refusedAt.addingTimeInterval(offset), automatically: automatic)
            let saved = try GenerationBatchStore.load(id: batch.id, home: home)
            #expect((try saved.refusalHold(itemID: batch.payload.items[0].id, home: home) != nil) == (automatic && offset < 0))
            // An approval by card writes the same journal as before.
            let text = String(decoding: try GenerationPackageV1.canonicalData(saved.journal), as: UTF8.self)
            #expect(text.contains("startedAutomatically") == automatic)
        }
    }

    @Test func noProviderClientSendsAPaidRequestWithoutItsApproval() async throws {
        struct Withdrawn: Error {}
        let session = HTTPFixture.session([:])
        defer { session.invalidateAndCancel() }
        let fal = FalClient(apiKey: "test-key", session: session, pollIntervalNanoseconds: 0, retryBaseDelayNanoseconds: 0)
        let elevenLabs = ElevenLabsClient(apiKey: "test-key", session: session)
        await PaidSend.$approval.withValue({ throw Withdrawn() }) {
            await #expect(throws: PaidSend.Withheld.self) {
                _ = try await fal.submit(endpoint: Self.endpoint, inputBody: Data("{}".utf8))
            }
            await #expect(throws: PaidSend.Withheld.self) {
                _ = try await elevenLabs.soundEffect(text: "A door closes.", durationSeconds: 2)
            }
        }
        #expect(HTTPFixture.requests().isEmpty)
    }

    @Test func aRunWithoutItsPlaceholderKeepsWhatWasRefused() async throws {
        let (root, editor, package, _) = try await preparedProject(.v3_8_2)
        defer { cleanup(root) }
        let home = try #require(editor.workingRoot), dataRoot = try #require(DataRootResolver.dataRoot(of: home))
        try package.persist(editor: editor)
        editor.generationLog.spendEvents = [
            GenerationSpendEvent(transactionId: "run", kind: .reserved, model: Self.endpoint, provider: .fal,
                transport: .api, endpoint: Self.endpoint),
            GenerationSpendEvent(transactionId: "run", kind: .submitted, model: Self.endpoint, provider: .fal,
                transport: .api, endpoint: Self.endpoint, providerRequestId: "lost", providerRequestResumable: true,
                generationPackageID: package.id),
        ]
        let session = HTTPFixture.session([
            "GET \(Self.queue)lost/status": .init(status: 200, body: #"{"status":"COMPLETED"}"#),
            "GET \(Self.queue)lost": .init(status: 422, body: Self.refusalBody),
        ])
        defer { session.invalidateAndCancel() }
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "provider-key" },
            falCharge: { _, _, _ in nil }, mcpClient: { _ in nil })
        let before = Date().addingTimeInterval(-1)

        #expect(await editor.generationService.reconcileOpenRuns(editor: editor) == 1)
        let row = try #require(try ProviderRefusalLog.load(dataRoot: dataRoot).records.first)
        #expect(row.requestSHA256 == package.requestSHA256)
        #expect(try ProviderRefusalLog.refusal(binding: package.refusalScope(), approvedAt: before, home: home)?.transactionID == "run")
    }

    @Test func aRefusalOfAnUnknownRequestStopsEveryStartWithoutACard() throws {
        let root = try dataRoot(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let home = root.deletingLastPathComponent(), refusedAt = Date()
        #expect(try ProviderRefusalLog.append(record(transaction: "lost", input: nil, at: refusedAt), dataRoot: root))
        let shot = ProviderRefusalScope(shotID: "s001", sheetSubject: nil, requestSHA256: "request")
        let before = refusedAt.addingTimeInterval(-1), after = refusedAt.addingTimeInterval(1)

        #expect(!ProviderRefusalLog.permitsAutomaticStart(of: [shot], approvedAt: nil, home: home))
        #expect(!ProviderRefusalLog.permitsAutomaticStart(of: [shot], approvedAt: before, home: home))
        #expect(ProviderRefusalLog.permitsAutomaticStart(of: [shot], approvedAt: after, home: home))
        // The user released this request; an unknown refusal elsewhere does not undo that.
        #expect(try ProviderRefusalLog.refusal(binding: shot, approvedAt: before, home: home) == nil)
    }

    @Test func anInterruptedFalRunKeepsItsRefusalAndNoSecondRow() async throws {
        let (root, editor, dataRoot) = try pipelineEditor(.v3_8_2)
        defer { cleanup(root) }
        for transaction in ["fresh", "recorded"] {
            editor.generationLog.spendEvents += [
                GenerationSpendEvent(transactionId: transaction, kind: .reserved, model: Self.endpoint, provider: .fal,
                    transport: .api, endpoint: Self.endpoint),
                GenerationSpendEvent(transactionId: transaction, kind: .submitted, model: Self.endpoint, provider: .fal,
                    transport: .api, endpoint: Self.endpoint, providerRequestId: transaction, providerRequestResumable: true),
            ]
        }
        #expect(try ProviderRefusalLog.append(record(transaction: "recorded", input: shotInput()), dataRoot: dataRoot))
        func reconcile(result: HTTPFixture.Reply, at date: Date) async -> Int {
            var replies: [String: HTTPFixture.Reply] = [:]
            for job in ["fresh", "recorded"] {
                replies["GET \(Self.queue)\(job)/status"] = .init(status: 200, body: #"{"status":"COMPLETED"}"#)
                replies["GET \(Self.queue)\(job)"] = result
            }
            let session = HTTPFixture.session(replies)
            defer { session.invalidateAndCancel() }
            editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "provider-key" },
                falCharge: { _, _, _ in nil }, mcpClient: { _ in nil })
            return await editor.generationService.reconcileOpenRuns(editor: editor, now: date)
        }
        let start = Date()

        // An unavailable result decides nothing, so both runs stay open for the next check.
        #expect(await reconcile(result: .init(status: 503, body: "{}"), at: start) == 0)
        #expect(GenerationService.isOpen("fresh", in: editor.generationLog))

        #expect(await reconcile(result: .init(status: 422, body: Self.refusalBody), at: start.addingTimeInterval(61)) == 2)
        let rows = try ProviderRefusalLog.load(dataRoot: dataRoot).records
        #expect(rows.map(\.transactionID) == ["recorded", "fresh"])
        #expect(rows.last?.message == Self.refusalText)
        #expect(rows.last?.requestID == "fresh")
        #expect(HTTPFixture.requests().allSatisfy { $0.hasPrefix("GET ") })
    }

    @Test func aRefusalConfirmedAfterAnInterruptedRunIsRecordedWithUnknownFactsMarked() async throws {
        let (root, editor, dataRoot) = try pipelineEditor(.v3_6_0)
        defer { cleanup(root) }
        editor.generationLog.spendEvents = [
            GenerationSpendEvent(transactionId: "run", kind: .reserved, model: "runway/gen4.5", provider: .runway,
                transport: .api, endpoint: "runway/gen4.5"),
            GenerationSpendEvent(transactionId: "run", kind: .submitted, model: "runway/gen4.5", provider: .runway,
                transport: .api, endpoint: "runway/gen4.5", providerRequestId: "task", providerRequestResumable: true),
        ]
        let session = HTTPFixture.session(["GET /v1/tasks/task": .init(status: 200,
            body: #"{"id":"task","status":"FAILED","failure":"Declined.","failureCode":"SAFETY.INPUT.IMAGE"}"#)])
        defer { session.invalidateAndCancel() }
        editor.generationService.reconciliation = ProviderRunReconciliation(session: session, providerKey: { _ in "provider-key" },
            falCharge: { _, _, _ in nil }, mcpClient: { _ in nil })

        #expect(await editor.generationService.reconcileOpenRuns(editor: editor) == 1)
        let row = try #require(try ProviderRefusalLog.load(dataRoot: dataRoot).records.first)
        #expect(row.requestID == "task")
        #expect(row.stage == .request)
        #expect(row.endpoint == "runway/gen4.5")
        #expect(Set(["shotID", "asset", "promptRevision", "references", "settings"]).isSubset(of: row.unknown))
        #expect(HTTPFixture.requests() == ["GET /v1/tasks/task"])
    }

    @Test func aRefusalHoldsEveryItemOfTheSameShotOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-refused-shot-\(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: root)
        defer { cleanup(root) }
        let editor = EditorViewModel()
        editor.projectURL = root
        func item(_ shotID: String, model: String) async throws -> GenerationBatch.Item {
            let package = try await GenerationPackageFixture.prepare(editor: editor, model: model).1
            var payload = try json(String(decoding: GenerationPackageV1.canonicalData(package.payload), as: UTF8.self))
            var binding = try #require(payload["binding"] as? [String: Any])
            binding["shotId"] = shotID
            payload["binding"] = binding
            let bound = try JSONDecoder().decode(GenerationPackageV1.Payload.self, from: JSONSerialization.data(withJSONObject: payload))
            return .init(id: UUID().uuidString, purpose: "Frame of \(shotID) on \(model)", package: try GenerationPackageV1(payload: bound))
        }
        let items = [try await item("s001", model: "one"), try await item("s001", model: "two"),
                     try await item("s002", model: "two"), try await item("none", model: "two")]
        let batch = try GenerationBatch(payload: .init(nonce: UUID(), projectKey: items[0].package.payload.binding.projectKey,
            phase: nil, items: items))
        var journal = try GenerationBatchJournal(approving: batch, authorityID: "test-authority")
        #expect(batch.refusedItem(holding: items[1].id, journal: journal) == nil)

        try journal.beginSubmission(itemID: items[0].id, packageID: items[0].package.id, transactionID: "one",
            placeholders: placeholders(items[0], transaction: "one"), batch: batch)
        try journal.stop(itemID: items[0].id, state: .failed, detail: "Refused.", refusal: .refused)
        try journal.validate(batch: batch)

        #expect(batch.refusedItem(holding: items[1].id, journal: journal)?.id == items[0].id)
        #expect(batch.refusedItem(holding: items[2].id, journal: journal) == nil)
        #expect(batch.refusedItem(holding: items[3].id, journal: journal) == nil)

        var forged = journal
        try forged.stop(itemID: items[2].id, state: .blocked, detail: "Refused.", refusal: .refused)
        #expect(throws: (any Error).self) { try forged.validate(batch: batch) }
    }
}
