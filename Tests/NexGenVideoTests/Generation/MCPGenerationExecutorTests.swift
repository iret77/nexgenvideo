import Foundation
import MCP
import Testing

@testable import NexGenVideo

@Suite("MCP generation execution")
struct MCPGenerationExecutorTests {
    @MainActor
    private final class DispatchRecorder {
        private(set) var count = 0

        func record() {
            count += 1
        }
    }

    actor StubClient: MCPToolCalling {
        private var responses: [String: [[String]]]
        private var calls: [String] = []
        private var argumentLog: [String: [[String: Value]]] = [:]
        private let suspendedTools: Set<String>
        private let failures: [String: String]
        private let refusals: Set<String>

        init(
            responses: [String: [[String]]],
            suspendedTools: Set<String> = [],
            failures: [String: String] = [:],
            refusals: Set<String> = []
        ) {
            self.responses = responses
            self.refusals = refusals
            self.suspendedTools = suspendedTools
            self.failures = failures
        }

        func callTool(name: String, arguments: [String: Value]) async throws -> [String] {
            calls.append(name)
            argumentLog[name, default: []].append(arguments)
            if suspendedTools.contains(name) {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            }
            if let failure = failures[name] {
                throw MCPProviderClient.ClientError.toolFailed(failure)
            }
            guard var queue = responses[name], !queue.isEmpty else {
                throw MCPProviderClient.ClientError.toolFailed("Unexpected call to \(name)")
            }
            let result = queue.removeFirst()
            responses[name] = queue
            if refusals.contains(name) { throw MCPProviderClient.ClientError.refused("The tool failed.", payloads: result) }
            return result
        }

        func calledTools() -> [String] { calls }

        func recordedArguments(_ name: String) -> [[String: Value]] { argumentLog[name] ?? [] }
    }

    private func waitForCall(_ name: String, client: StubClient) async -> Bool {
        for _ in 0..<400 {
            let calls = await client.calledTools()
            if calls.contains(name) { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return false
    }

    private var mediaOutputSchema: Value {
        .object([
            "type": .string("object"),
            "properties": .object([
                "result": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "url": .object(["type": .string("string")]),
                    ]),
                ]),
            ]),
        ])
    }

    private func tool(
        _ name: String,
        properties: [String: Value] = [:],
        outputSchema: Value? = nil
    ) -> MCPProviderClient.DiscoveredTool {
        MCPProviderClient.DiscoveredTool(
            name: name,
            description: nil,
            inputSchema: .object([
                "properties": .object(properties),
                "required": .array(properties.keys.map(Value.string)),
            ]),
            outputSchema: outputSchema
        )
    }

    @Test @MainActor func submissionCallbackRequiresSuccessfulGenerationDispatch() async throws {
        let generate = tool(
            "generate_image",
            properties: ["prompt": .object(["type": .string("string")])],
            outputSchema: mediaOutputSchema
        )
        let failedDispatch = DispatchRecorder()
        let failingClient = StubClient(
            responses: [:],
            failures: ["generate_image": "connection failed before dispatch"]
        )

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate],
                provider: .higgsfield,
                client: failingClient,
                onSubmissionDispatched: { failedDispatch.record() }
            )
            Issue.record("Expected the pre-dispatch failure")
        } catch {
            #expect(error.localizedDescription.contains("connection failed before dispatch"))
        }
        #expect(failedDispatch.count == 0)

        let successfulDispatch = DispatchRecorder()
        let successfulClient = StubClient(responses: [
            "generate_image": [[#"{"result":{"url":"https://output.invalid/direct.png"}}"#]],
        ])
        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate],
            provider: .higgsfield,
            client: successfulClient,
            onSubmissionDispatched: { successfulDispatch.record() }
        )

        #expect(result.outputURLs == ["https://output.invalid/direct.png"])
        #expect(successfulDispatch.count == 1)
    }

    @Test func asynchronousJobSubmitsGenerationExactlyOnce() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"job-1","status":"queued"}"#]],
            "job_status": [
                [#"{"job_id":"job-1","status":"running"}"#],
                [#"{"job_id":"job-1","status":"completed","result":{"url":"https://output.invalid/anchor.png"}}"#],
            ],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate, status],
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 3,
            pollIntervalNanoseconds: 0
        )
        let calls = await client.calledTools()

        #expect(result.jobID == "job-1")
        #expect(result.outputURLs == ["https://output.invalid/anchor.png"])
        #expect(calls == ["generate_image", "job_status", "job_status"])
        #expect(calls.filter { $0 == "generate_image" }.count == 1)
    }

    private final class JobRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [[String]] = []

        /// Each acceptance callback's job ids, in call order.
        var acceptances: [[String]] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }

        func record(_ jobIDs: [String]) {
            lock.lock()
            recorded.append(jobIDs)
            lock.unlock()
        }
    }

    @Test func acceptedJobIDIsRecordedBeforeTheFirstStatusPoll() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(
            responses: ["generate_image": [[#"{"job_id":"job-accepted","status":"queued"}"#]]],
            suspendedTools: ["job_status"]
        )
        let recorder = JobRecorder()
        let task = Task {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status],
                provider: .higgsfield,
                client: client,
                pollIntervalNanoseconds: 0,
                onJobAccepted: { recorder.record($0) }
            )
        }

        #expect(await waitForCall("job_status", client: client))
        #expect(recorder.acceptances == [["job-accepted"]])
        task.cancel()
        _ = try? await task.value
    }

    @Test func everyJobOfOneRequestIsRecordedPolledAndCollected() async throws {
        let first = HiggsfieldMCPSurface.completedJobID
        let second = "5f0c1a2e-8d4b-4c3a-9e2f-1b7d6c5a4e3f"
        let generate = HiggsfieldMCPSurface.generateImage
        let client = StubClient(responses: [
            // Not recorded, since a submission spends credits: a count-2 request answering with
            // jobs[] entries shaped like jobs_wait's.
            "generate_image": [[
                #"{"jobs":[{"index":0,"job_id":"\#(first)","status":"queued"},{"index":1,"job_id":"\#(second)","status":"queued"}]}"#,
            ]],
            "jobs_wait": [
                [HiggsfieldMCPSurface.jobsWaitCompleted],
                [HiggsfieldMCPSurface.jobsWaitCompleted.replacingOccurrences(of: first, with: second)],
            ],
        ])
        let recorder = JobRecorder()

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["params": .object([
                "model": .string("gpt_image_2_6"),
                "prompt": .string("compiled anchor"),
            ])],
            tools: [generate] + HiggsfieldMCPSurface.lifecycleTools,
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 2,
            pollIntervalNanoseconds: 0,
            onJobAccepted: { recorder.record($0) }
        )

        func snapshot(_ jobID: String) -> [String: Value] {
            [
                "jobs": .array([.object(["index": .int(0), "job_id": .string(jobID)])]),
                "timeout_seconds": .int(0),
            ]
        }
        #expect(recorder.acceptances == [[first, second]])
        #expect(result.jobIDs == [first, second])
        #expect(result.outputURLs == [
            HiggsfieldMCPSurface.completedResultURL,
            HiggsfieldMCPSurface.completedResultURL.replacingOccurrences(of: first, with: second),
        ])
        #expect(await client.recordedArguments("jobs_wait") == [snapshot(first), snapshot(second)])
    }

    @Test func aFailedJobOfOneRequestFailsItAndCancelsTheJobsStillRunning() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_ids":["job-a","job-b","job-c"],"status":"queued"}"#]],
            "job_status": [
                [#"{"job_id":"job-a","status":"completed","result":{"url":"https://output.invalid/a.png"}}"#],
                [#"{"job_id":"job-b","status":"failed","error":"Rejected by moderation."}"#],
            ],
            "job_cancel": [[#"{"status":"cancelled"}"#]],
        ])
        let recorder = JobRecorder()

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, cancel],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 2,
                pollIntervalNanoseconds: 0,
                onJobAccepted: { recorder.record($0) }
            )
            Issue.record("Expected the failed job to fail the request")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "job-b")
            #expect(error.jobIDs == ["job-a", "job-b", "job-c"])
            #expect(error.message.contains("Rejected by moderation."))
            // Only a documented status word types a refusal, never the wording of a failure.
            #expect(error.contentRefusal == nil)
            #expect(error.message.contains("job-a, job-b, job-c"))
            #expect(error.message.contains("Job 'job-c': NexGenVideo sent a cancellation request"))
            // job-c was only asked to stop, so the request is not yet known to have ended.
            #expect(!error.providerRunEnded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(recorder.acceptances == [["job-a", "job-b", "job-c"]])
        #expect(await client.calledTools() == ["generate_image", "job_status", "job_status", "job_cancel"])
        // A generic status tool declares neither timeout_seconds nor index, so it receives neither.
        #expect(await client.recordedArguments("job_status") == [
            ["job_id": .string("job-a")],
            ["job_id": .string("job-b")],
        ])
        #expect(await client.recordedArguments("job_cancel") == [["job_id": .string("job-c")]])
    }

    @Test func aNullStatusWithMediaNeverEndsAnAcceptedJobsPolling() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let nullStatus = #"{"job_id":"null-status","status":null,"result":{"url":"https://output.invalid/early.png"}}"#
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"null-status","status":"queued"}"#]],
            "job_status": [[nullStatus], [nullStatus], [nullStatus]],
        ])

        if case .unknown = MCPGenerationExecutor.jobStatus(from: [nullStatus], statusTool: status) {
        } else {
            Issue.record("A null status with media must read as unknown")
        }
        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 5,
                pollIntervalNanoseconds: 0
            )
            Issue.record("Expected polling to refuse a job without an explicit status")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.message.contains("unsupported job status"))
            #expect(!error.providerRunEnded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(await client.calledTools() == ["generate_image", "job_status", "job_status", "job_status"])
    }

    @Test(arguments: [false, true])
    func anAcceptedAsyncJobWithMediaButNoStatusKeepsPollingItsID(declaresMediaOutput: Bool) async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ], outputSchema: declaresMediaOutput ? mediaOutputSchema : nil)
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"null-accept","status":null,"result":{"url":"https://output.invalid/early.png"}}"#]],
            "job_status": [[#"{"job_id":"null-accept","status":"completed","result":{"url":"https://output.invalid/final.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate, status],
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 1,
            pollIntervalNanoseconds: 0
        )

        #expect(result.jobID == "null-accept")
        #expect(result.outputURLs == ["https://output.invalid/final.png"])
        #expect(await client.calledTools() == ["generate_image", "job_status"])
    }

    @Test func aJobWithAnyStatusToolNeedsAStatedEndEvenWithoutAUsableResultPath() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"bare-status","status":null,"result":{"url":"https://output.invalid/preview.png"}}"#]],
        ])

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status],
                provider: .higgsfield,
                client: client,
                pollIntervalNanoseconds: 0
            )
            Issue.record("Expected a preview without a stated end to fail unconfirmed")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "bare-status")
            #expect(!error.providerRunEnded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func aDeclaredButInvalidStatusNeverConfirmsDirectMedia() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let payloads = [
            #"{"job_id":"j-null","status":null,"result":{"url":"https://output.invalid/preview.png"}}"#,
            #"{"status":null,"result":{"url":"https://output.invalid/preview.png"}}"#,
            #"{"status":7,"result":{"url":"https://output.invalid/preview.png"}}"#,
        ]
        for payload in payloads {
            let client = StubClient(responses: ["generate_image": [[payload]]])
            do {
                _ = try await MCPGenerationExecutor.run(
                    generationTool: generate,
                    arguments: ["prompt": .string("compiled anchor")],
                    tools: [generate],
                    provider: .higgsfield,
                    client: client
                )
                Issue.record("Expected \(payload) to stay unconfirmed")
            } catch {
                #expect(!GenerationService.providerRunEnded(after: error))
            }
        }
    }

    @Test func declaredStatusOutputReturnsMediaFromCompletedStatus() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"status-only","status":"queued"}"#]],
            "job_status": [[#"{"job_id":"status-only","status":"completed","result":{"url":"https://output.invalid/status.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate, status],
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 1,
            pollIntervalNanoseconds: 0
        )

        #expect(result.outputURLs == ["https://output.invalid/status.png"])
        #expect(await client.calledTools() == ["generate_image", "job_status"])
    }

    @Test func statusOnlyLifecycleFailsExplicitlyWhenCompletionHasNoMedia() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"empty-status","status":"queued"}"#]],
            "job_status": [[#"{"job_id":"empty-status","status":"completed"}"#]],
        ])

        do {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 1,
                pollIntervalNanoseconds: 0
            )
            Issue.record("Expected completed status without media to fail")
        } catch {
            #expect(error.localizedDescription.contains("completed job 'empty-status' without output media"))
        }
        #expect(await client.calledTools() == ["generate_image", "job_status"])
    }

    @Test func completedStatusWithoutMediaFallsBackToCompatibleResultTool() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let resultTool = tool("job_result", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"fallback-result","status":"queued"}"#]],
            "job_status": [[#"{"job_id":"fallback-result","status":"completed"}"#]],
            "job_result": [[#"{"result":{"url":"https://output.invalid/result.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate, status, resultTool],
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 1,
            pollIntervalNanoseconds: 0
        )

        #expect(result.outputURLs == ["https://output.invalid/result.png"])
        #expect(await client.calledTools() == [
            "generate_image", "job_status", "job_result",
        ])
    }

    @Test("a finished job whose result is still being prepared is waited for, never written off",
          arguments: [(3, "queued"), (3, "completed"), (1, "queued")])
    func aResultStillBeingPreparedIsWaitedFor(attempts: Int, acceptance: String) async throws {
        let job: [String: Value] = ["job_id": .object(["type": .string("string")])]
        let generate = tool("generate_image", properties: ["prompt": .object(["type": .string("string")])])
        let tools = [generate, tool("job_status", properties: job), tool("job_result", properties: job)]
        let preparing = [#"{"status":"processing"}"#], done = [#"{"job_id":"late","status":"completed"}"#]
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"late","status":"\#(acceptance)"}"#]],
            "job_status": [done, done, done],
            "job_result": [preparing, preparing, [#"{"result":{"url":"https://output.invalid/late.png"}}"#]],
        ])
        do {
            let result = try await MCPGenerationExecutor.run(generationTool: generate, arguments: ["prompt": .string("compiled anchor")],
                tools: tools, provider: .higgsfield, client: client, maxPollAttempts: attempts, pollIntervalNanoseconds: 0)
            #expect(attempts == 3 && result.outputURLs == ["https://output.invalid/late.png"])
        } catch {
            #expect(attempts == 1 && !GenerationService.providerRunEnded(after: error), "\(error.localizedDescription)")
        }
    }

    @Test("one unread result among several jobs keeps the request open")
    func anUnreadResultOfSeveralJobsStaysUnread() async throws {
        let job: [String: Value] = ["job_id": .object(["type": .string("string")])]
        let generate = tool("generate_image", properties: ["prompt": .object(["type": .string("string")])])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_ids":["one","two"]}"#]],
            "job_status": [[#"{"status":"completed","result":{"url":"https://output.invalid/one.png"}}"#], [#"{"status":"completed"}"#]],
        ], failures: ["job_result": "connection lost"])
        do {
            _ = try await MCPGenerationExecutor.run(generationTool: generate, arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, tool("job_status", properties: job), tool("job_result", properties: job)], provider: .higgsfield,
                client: client, maxPollAttempts: 1, pollIntervalNanoseconds: 0)
            Issue.record("Expected the unread result to fail the request")
        } catch {
            #expect((error as? any ProviderRunEndReporting)?.resultUnread == true, "\(error.localizedDescription)")
        }
    }

    @Test func synchronousOutputDoesNotPollOrResubmit() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
            "wait": .object(["type": .string("boolean")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"completed-1","result":{"url":"https://output.invalid/anchor.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor"), "wait": .bool(true)],
            tools: [generate],
            provider: .higgsfield,
            client: client
        )

        #expect(result.jobID == "completed-1")
        #expect(result.outputURLs == ["https://output.invalid/anchor.png"])
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func rootURLDeclaredByOutputSchemaCompletesSynchronously() async throws {
        let rootURLSchema: Value = .object([
            "type": .string("object"),
            "properties": .object([
                "url": .object(["type": .string("string")]),
            ]),
        ])
        let generate = tool(
            "generate_image",
            properties: ["prompt": .object(["type": .string("string")])],
            outputSchema: rootURLSchema
        )
        let client = StubClient(responses: [
            "generate_image": [[#"{"url":"https://output.invalid/root.png"}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate],
            provider: .higgsfield,
            client: client
        )

        #expect(result.outputURLs == ["https://output.invalid/root.png"])
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func metadataURLSchemaIsRejectedBeforePaidSubmission() async {
        let metadataSchema: Value = .object([
            "type": .string("object"),
            "properties": .object([
                "metadata": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "url": .object(["type": .string("string")]),
                    ]),
                ]),
            ]),
        ])
        let generate = tool(
            "generate_image",
            properties: ["prompt": .object(["type": .string("string")])],
            outputSchema: metadataSchema
        )
        let client = StubClient(responses: [
            "generate_image": [[#"{"metadata":{"url":"https://provider.invalid/jobs/1"}}"#]],
        ])

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate],
                provider: .higgsfield,
                client: client
            )
            Issue.record("Expected metadata-only output schema to fail preflight")
        } catch {
            #expect(error.localizedDescription.contains("No job was submitted"))
        }
        #expect(await client.calledTools().isEmpty)
    }

    @Test func declaredDirectToolThatReturnsAJobRequestsCancellation() async {
        let generate = tool(
            "generate_image",
            properties: ["prompt": .object(["type": .string("string")])],
            outputSchema: mediaOutputSchema
        )
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"orphaned"}"#]],
        ])

        do {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate],
                provider: .higgsfield,
                client: client
            )
            Issue.record("Expected an unpollable accepted-job failure")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "orphaned")
            #expect(error.message.contains("may still charge"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func synchronousContractReturningAsyncJobRequestsCancellation() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
            "wait": .object(["type": .string("boolean")]),
        ])
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"cancel-me"}"#]],
            "job_cancel": [[#"{"status":"cancelled"}"#]],
        ])

        do {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor"), "wait": .bool(true)],
                tools: [generate, cancel],
                provider: .higgsfield,
                client: client
            )
            Issue.record("Expected a synchronous-contract failure")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "cancel-me")
            #expect(error.message.contains("sent a cancellation request"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(await client.calledTools() == ["generate_image", "job_cancel"])
    }

    @Test func queuedSubmissionURLDoesNotBypassLifecyclePolling() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"job-queued","status":"queued","result":{"url":"https://output.invalid/placeholder.png"}}"#]],
            "job_status": [[#"{"job_id":"job-queued","status":"completed","result":{"url":"https://output.invalid/final.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate, status],
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 1,
            pollIntervalNanoseconds: 0
        )

        #expect(result.outputURLs == ["https://output.invalid/final.png"])
        #expect(await client.calledTools() == ["generate_image", "job_status"])
    }

    @Test func malformedAdvertisedStatusDoesNotBlockSynchronousOutput() async throws {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
            "wait": .object(["type": .string("boolean")]),
        ])
        let malformedStatus = tool("job_status", properties: [
            "tenant_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"result":{"url":"https://output.invalid/direct.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor"), "wait": .bool(true)],
            tools: [generate, malformedStatus],
            provider: .higgsfield,
            client: client
        )

        #expect(result.outputURLs == ["https://output.invalid/direct.png"])
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func malformedAdvertisedStatusFailsBeforeAsynchronousSubmit() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let malformedStatus = tool("job_status", properties: [
            "tenant_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"cancel-malformed"}"#]],
        ])

        do {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, malformedStatus],
                provider: .higgsfield,
                client: client
            )
            Issue.record("Expected an unpollable job failure")
        } catch {
            #expect(error.localizedDescription.contains("No job was submitted"))
        }
        #expect(await client.calledTools().isEmpty)
    }

    @Test func repeatedUnknownStatusFailsWithoutResubmitting() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"id":"job-1","status":"queued"}"#]],
            "job_status": [
                [#"{"status":"provider-starting"}"#],
                [#"{"status":"provider-starting"}"#],
                [#"{"status":"provider-starting"}"#],
            ],
            "job_cancel": [[#"{"status":"cancelled"}"#]],
        ])

        await #expect(throws: (any Error).self) {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, cancel],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 4,
                pollIntervalNanoseconds: 0
            )
        }
        let calls = await client.calledTools()

        #expect(calls.filter { $0 == "generate_image" }.count == 1)
        #expect(calls.filter { $0 == "job_status" }.count == 3)
        #expect(calls.filter { $0 == "job_cancel" }.count == 1)
    }

    @Test func pollingTimeoutCancelsAcceptedJobExactlyOnce() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [
            "generate_image": [[#"{"job_id":"timed-out","status":"queued"}"#]],
            "job_cancel": [[#"{"status":"cancelled"}"#]],
        ])

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, cancel],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 1,
                pollIntervalNanoseconds: 0,
                timeoutSeconds: 0
            )
            Issue.record("Expected polling timeout")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "timed-out")
            #expect(error.message.contains("did not finish"))
            #expect(error.message.contains("sent a cancellation request"))
            #expect(!error.providerRunEnded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await client.calledTools() == ["generate_image", "job_cancel"])
    }

    @Test func statusTransportFailureCancelsAcceptedJobExactlyOnce() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(
            responses: [
                "generate_image": [[#"{"job_id":"status-error","status":"queued"}"#]],
                "job_cancel": [[#"{"status":"cancelled"}"#]],
            ],
            failures: ["job_status": "status transport unavailable"]
        )

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, cancel],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 1,
                pollIntervalNanoseconds: 0
            )
            Issue.record("Expected status transport failure")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "status-error")
            #expect(error.message.contains("status transport unavailable"))
            #expect(error.message.contains("sent a cancellation request"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await client.calledTools() == [
            "generate_image", "job_status", "job_cancel",
        ])
    }

    @Test func terminalProviderFailureOrCancellationDoesNotInvokeCancellation() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        for terminalStatus in ["failed", "cancelled"] {
            let jobID = "provider-\(terminalStatus)"
            let client = StubClient(responses: [
                "generate_image": [["{\"job_id\":\"\(jobID)\",\"status\":\"queued\"}"]],
                "job_status": [["{\"status\":\"\(terminalStatus)\",\"message\":\"provider settled the render\"}"]],
                "job_cancel": [[#"{"status":"cancelled"}"#]],
            ])

            do {
                _ = try await MCPGenerationExecutor.run(
                    generationTool: generate,
                    arguments: ["prompt": .string("compiled anchor")],
                    tools: [generate, status, cancel],
                    provider: .higgsfield,
                    client: client,
                    maxPollAttempts: 1,
                    pollIntervalNanoseconds: 0
                )
                Issue.record("Expected terminal provider state \(terminalStatus)")
            } catch let error as MCPGenerationExecutor.JobFailure {
                #expect(error.jobID == jobID)
                #expect(error.message.contains("provider settled the render"))
                #expect(error.providerRunEnded)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            #expect(await client.calledTools() == ["generate_image", "job_status"])
        }
    }

    @Test func pendingSubmissionWithoutJobIdentifierStaysUnconfirmed() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(responses: [
            "generate_image": [[#"{"status":"queued"}"#]],
        ])

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status],
                provider: .higgsfield,
                client: client,
                maxPollAttempts: 1,
                pollIntervalNanoseconds: 0
            )
            Issue.record("Expected a pending submission without a job identifier to fail")
        } catch {
            #expect(error.localizedDescription.contains("neither a job identifier nor output media"))
            #expect(!GenerationService.providerRunEnded(after: error))
        }
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func projectCloseStopsLocalMCPPollingWithoutCallingProviderCancel() async throws {
        let generate = tool("generate_image", properties: ["prompt": .object(["type": .string("string")])])
        let status = tool("job_status", properties: ["job_id": .object(["type": .string("string")])], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: ["job_id": .object(["type": .string("string")])])
        let client = StubClient(responses: ["generate_image": [[#"{"job_id":"close-job","status":"queued"}"#]]],
                                suspendedTools: ["job_status"])
        let lifetime = GenerationBatchExecutionLifetime()
        let task = Task {
            try await GenerationBatchExecutionLifetime.$current.withValue(lifetime) {
                try await MCPGenerationExecutor.run(generationTool: generate, arguments: ["prompt": .string("compiled unit prompt")],
                    tools: [generate, status, cancel], provider: .higgsfield, client: client, pollIntervalNanoseconds: 0)
            }
        }
        defer { lifetime.abandon(); task.cancel() }
        try #require(await waitForCall("job_status", client: client))
        lifetime.abandon(); task.cancel()
        do {
            _ = try await task.value
            Issue.record("Project close must stop the local status wait.")
        } catch let failure as MCPGenerationExecutor.JobFailure {
            #expect(failure.jobID == "close-job")
            #expect(failure.message.contains("remains available"))
        }
        #expect(await client.calledTools() == ["generate_image", "job_status"])
    }

    @Test func taskCancellationCancelsAcceptedJobExactlyOnce() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(
            responses: [
                "generate_image": [[#"{"job_id":"cancelled-job","status":"queued"}"#]],
                "job_cancel": [[#"{"status":"cancelled"}"#]],
            ],
            suspendedTools: ["job_status"]
        )
        let task = Task {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, cancel],
                provider: .higgsfield,
                client: client,
                pollIntervalNanoseconds: 0
            )
        }

        #expect(await waitForCall("job_status", client: client))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation to stop the accepted job")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.jobID == "cancelled-job")
            #expect(error.message.contains("Generation cancelled"))
            #expect(error.message.contains("sent a cancellation request"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let calls = await client.calledTools()
        #expect(calls == ["generate_image", "job_status", "job_cancel"])
        #expect(calls.filter { $0 == "generate_image" }.count == 1)
        #expect(calls.filter { $0 == "job_cancel" }.count == 1)
    }

    @Test func taskCancellationWithoutCancelToolNeverResubmits() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let client = StubClient(
            responses: [
                "generate_image": [[#"{"job_id":"unsupported-cancel","status":"queued"}"#]],
            ],
            suspendedTools: ["job_status"]
        )
        let task = Task {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status],
                provider: .higgsfield,
                client: client,
                pollIntervalNanoseconds: 0
            )
        }

        #expect(await waitForCall("job_status", client: client))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation to stop the accepted job")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.message.contains("No compatible cancellation tool"))
            #expect(error.message.contains("may still charge"))
            #expect(!error.providerRunEnded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await client.calledTools() == ["generate_image", "job_status"])
    }

    @Test func rejectedCancellationDoesNotRetryOrResubmit() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_id": .object(["type": .string("string")]),
        ], outputSchema: mediaOutputSchema)
        let cancel = tool("job_cancel", properties: [
            "job_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(
            responses: [
                "generate_image": [[#"{"job_id":"terminal-job","status":"queued"}"#]],
            ],
            suspendedTools: ["job_status"],
            failures: ["job_cancel": "job is already terminal"]
        )
        let task = Task {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, cancel],
                provider: .higgsfield,
                client: client,
                pollIntervalNanoseconds: 0
            )
        }

        #expect(await waitForCall("job_status", client: client))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected cancellation to settle the accepted job")
        } catch let error as MCPGenerationExecutor.JobFailure {
            #expect(error.message.contains("job is already terminal"))
            #expect(error.message.contains("may still charge"))
            #expect(!error.providerRunEnded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let calls = await client.calledTools()
        #expect(calls == ["generate_image", "job_status", "job_cancel"])
        #expect(calls.filter { $0 == "generate_image" }.count == 1)
        #expect(calls.filter { $0 == "job_cancel" }.count == 1)
    }

    @Test func outputSchemaAllowsSynchronousByDefaultTool() async throws {
        let generate = tool(
            "generate_image",
            properties: ["prompt": .object(["type": .string("string")])],
            outputSchema: mediaOutputSchema
        )
        let client = StubClient(responses: [
            "generate_image": [[#"{"result":{"url":"https://output.invalid/direct.png"}}"#]],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["prompt": .string("compiled anchor")],
            tools: [generate],
            provider: .higgsfield,
            client: client
        )

        #expect(result.output.urls == ["https://output.invalid/direct.png"])
        #expect(await client.calledTools() == ["generate_image"])
    }

    @Test func schemaFreeNoStatusToolIsRejectedBeforeSubmission() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [:])

        do {
            _ = try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate],
                provider: .higgsfield,
                client: client
            )
            Issue.record("Expected an unproven result path to fail")
        } catch {
            #expect(error.localizedDescription.contains("No job was submitted"))
        }
        #expect(await client.calledTools().isEmpty)
    }

    @Test func unmappableResultToolFailsBeforeSubmission() async {
        let generate = tool("generate_image", properties: [
            "prompt": .object(["type": .string("string")]),
        ])
        let status = tool("job_status", properties: [
            "job_set_id": .object(["type": .string("string")]),
        ])
        let malformedResult = tool("job_display", properties: [
            "tenant_id": .object(["type": .string("string")]),
        ])
        let client = StubClient(responses: [:])

        do {
            try await MCPGenerationExecutor.run(
                generationTool: generate,
                arguments: ["prompt": .string("compiled anchor")],
                tools: [generate, status, malformedResult],
                provider: .higgsfield,
                client: client
            )
            Issue.record("Expected result mapping failure")
        } catch {
            #expect(error.localizedDescription.contains("No job was submitted"))
        }
        #expect(await client.calledTools().isEmpty)
    }

    @Test func liveHiggsfieldJobIsPolledThroughJobsWait() async throws {
        let jobID = HiggsfieldMCPSurface.completedJobID
        let generate = HiggsfieldMCPSurface.generateVideo
        let tools = [generate] + HiggsfieldMCPSurface.lifecycleTools
        let client = StubClient(responses: [
            // Not recorded, since a submission spends credits: the job_id/job_ids pair that
            // ai_influencer_generate documents for the same job system.
            "generate_video": [[#"{"job_id":"\#(jobID)","job_ids":["\#(jobID)"]}"#]],
            "jobs_wait": [
                [HiggsfieldMCPSurface.jobsWaitRunning],
                [HiggsfieldMCPSurface.jobsWaitCompleted],
            ],
        ])

        let result = try await MCPGenerationExecutor.run(
            generationTool: generate,
            arguments: ["params": .object([
                "model": .string("seedance_2_5"),
                "prompt": .string("compiled motion"),
            ])],
            tools: tools,
            provider: .higgsfield,
            client: client,
            maxPollAttempts: 3,
            pollIntervalNanoseconds: 0
        )

        let snapshot: [String: Value] = [
            "jobs": .array([.object(["index": .int(0), "job_id": .string(jobID)])]),
            "timeout_seconds": .int(0),
        ]
        #expect(result.jobID == jobID)
        #expect(result.outputURLs == [HiggsfieldMCPSurface.completedResultURL])
        #expect(await client.calledTools() == ["generate_video", "jobs_wait", "jobs_wait"])
        #expect(await client.recordedArguments("jobs_wait") == [snapshot, snapshot])
    }

    @Test func liveHiggsfieldResumeReadsTheJobThroughJobsWait() async throws {
        let jobID = HiggsfieldMCPSurface.completedJobID
        let tools = HiggsfieldMCPSurface.lifecycleTools
        let client = StubClient(responses: [
            "jobs_wait": [
                [HiggsfieldMCPSurface.jobsWaitRunning],
                [HiggsfieldMCPSurface.jobsWaitCompleted],
            ],
        ])

        let running = try await MCPGenerationExecutor.status(jobID: jobID, provider: .higgsfield, tools: tools, client: client)
        let output = try await MCPGenerationExecutor.resumedOutput(
            jobID: jobID,
            provider: .higgsfield,
            tools: tools,
            client: client
        )

        #expect(running == .running)
        #expect(output.urls == [HiggsfieldMCPSurface.completedResultURL])
        #expect(await client.calledTools() == ["jobs_wait", "jobs_wait"])
    }

    @Test func aModeratedJobKeepsItsTypedRefusalThroughPollStatusAndResume() async throws {
        let jobID = HiggsfieldMCPSurface.completedJobID
        let generate = HiggsfieldMCPSurface.generateVideo
        let tools = [generate] + HiggsfieldMCPSurface.lifecycleTools
        let moderated = [HiggsfieldMCPSurface.jobsWaitModerated]
        let client = StubClient(responses: [
            "generate_video": [[#"{"job_id":"\#(jobID)","job_ids":["\#(jobID)"]}"#]],
            "jobs_wait": [moderated, moderated, moderated],
        ])
        let reason = "The request was blocked by content moderation."

        do {
            _ = try await MCPGenerationExecutor.run(generationTool: generate,
                arguments: ["params": .object(["model": .string("seedance_2_5"), "prompt": .string("compiled motion")])],
                tools: tools, provider: .higgsfield, client: client, maxPollAttempts: 3, pollIntervalNanoseconds: 0)
            Issue.record("Expected the moderated job to throw")
        } catch let failure as MCPGenerationExecutor.JobFailure {
            #expect(failure.providerRunEnded)
            #expect(failure.contentRefusal?.code == "nsfw")
            #expect(failure.contentRefusal?.provider == .higgsfield)
            #expect(failure.contentRefusal?.message == reason)
        }

        let status = try await MCPGenerationExecutor.status(jobID: jobID, provider: .higgsfield, tools: tools, client: client)
        if case .refused(let refusal, _, _)? = status { #expect(refusal.message == reason) }
        else { Issue.record("Expected a refused status, got \(String(describing: status))") }

        do {
            _ = try await MCPGenerationExecutor.resumedOutput(jobID: jobID, provider: .higgsfield, tools: tools, client: client)
            Issue.record("Expected the resumed moderated job to throw")
        } catch {
            #expect(GenerationService.contentRefusal(in: error)?.code == "nsfw")
        }
        // Three status reads and one submission: nothing was sent again.
        #expect(await client.calledTools() == ["generate_video", "jobs_wait", "jobs_wait", "jobs_wait"])
    }

    @Test("a refusal only the result tool reports is kept on every path, also when the tool reports it as its error", arguments: [false, true])
    func aRefusalInTheResultIsKept(asToolError: Bool) async throws {
        let job: [String: Value] = ["job_id": .object(["type": .string("string")])]
        let generate = tool("generate_image", properties: ["prompt": .object(["type": .string("string")])])
        let tools = [generate, tool("job_status", properties: job), tool("job_result", properties: job)]
        let done = [#"{"job_id":"one","status":"completed"}"#]
        let refused = [#"{"job_id":"one","status":"nsfw"}"#]
        for acceptance in ["queued", "completed"] {
            let client = StubClient(responses: [
                "generate_image": [[#"{"job_id":"one","status":"\#(acceptance)"}"#]],
                "job_status": [done, done, done],
                "job_result": [refused, refused, refused],
            ], refusals: asToolError ? ["job_result"] : [])
            do {
                _ = try await MCPGenerationExecutor.run(generationTool: generate, arguments: ["prompt": .string("compiled anchor")],
                    tools: tools, provider: .higgsfield, client: client, maxPollAttempts: 1, pollIntervalNanoseconds: 0)
                Issue.record("Expected the refused result to end the request")
            } catch {
                #expect(GenerationService.contentRefusal(in: error)?.code == "nsfw", "\(error.localizedDescription)")
            }
            let status = try await MCPGenerationExecutor.status(jobID: "one", provider: .higgsfield, tools: tools, client: client)
            if case .refused(let refusal, _, _)? = status { #expect(refusal.code == "nsfw") }
            else { Issue.record("Expected a refused status, got \(String(describing: status))") }
            do {
                _ = try await MCPGenerationExecutor.resumedOutput(jobID: "one", provider: .higgsfield, tools: tools, client: client)
                Issue.record("Expected the resumed refused job to throw")
            } catch {
                #expect(GenerationService.contentRefusal(in: error)?.code == "nsfw")
            }
        }
    }

    @Test func lifecycleGapNamesWhatBlocksTheResultPath() {
        let jobsWait = HiggsfieldMCPSurface.jobsWait
        let jobDisplay = HiggsfieldMCPSurface.jobDisplay
        let unfillableStatus = MCPProviderClient.DiscoveredTool(
            name: "jobs_wait",
            description: nil,
            inputSchema: HiggsfieldMCPSurface.value(
                #"{"type":"object","required":["batch_ref"],"properties":{"batch_ref":{"type":"string"}}}"#
            )
        )

        #expect(MCPGenerationExecutor.lifecycleGap(tools: [jobDisplay]) == "no job-status tool")
        #expect(MCPGenerationExecutor.lifecycleGap(tools: [unfillableStatus, jobDisplay])
            == "its job-status tool jobs_wait takes arguments NexGenVideo cannot fill")
        #expect(MCPGenerationExecutor.lifecycleGap(tools: [jobsWait]) == "no tool returns the finished media")
        #expect(MCPGenerationExecutor.lifecycleGap(tools: [jobsWait, jobDisplay]) == nil)
    }
}
