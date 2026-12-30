import Foundation
import Testing
@testable import NexGenVideo

private enum AnthropicTestStep: @unchecked Sendable {
    case event(AnthropicStreamEvent)
    case failure(AnthropicClientError)
}

private final class ScriptedAnthropicClient: AgentClient, @unchecked Sendable {
    struct Call: @unchecked Sendable {
        let system: String
        let tools: [AnthropicToolSchema]
        let toolSearch: Bool
        let messages: [AnthropicMessage]
    }

    private let lock = NSLock()
    private var toolSearchEnabled: Bool
    private var scripts: [[AnthropicTestStep]]
    private var calls: [Call] = []

    init(scripts: [[AnthropicTestStep]], supportsToolSearch: Bool = false) {
        self.scripts = scripts
        toolSearchEnabled = supportsToolSearch
    }

    var supportsToolSearch: Bool {
        lock.lock()
        defer { lock.unlock() }
        return toolSearchEnabled
    }

    func disableToolSearch() {
        lock.lock()
        defer { lock.unlock() }
        toolSearchEnabled = false
    }

    var recordedCalls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func stream(
        system: String,
        tools: [AnthropicToolSchema],
        toolSearch: Bool,
        messages: [AnthropicMessage]
    ) -> AsyncThrowingStream<AnthropicStreamEvent, Error> {
        lock.lock()
        calls.append(.init(system: system, tools: tools, toolSearch: toolSearch, messages: messages))
        let script = scripts.isEmpty ? [] : scripts.removeFirst()
        lock.unlock()
        return AsyncThrowingStream { continuation in
            for step in script {
                switch step {
                case .event(let event):
                    continuation.yield(event)
                case .failure(let error):
                    continuation.finish(throwing: error)
                    return
                }
            }
            continuation.finish()
        }
    }
}

/// A scripted agent that asks for the image setup, then proposes a model from the answer it received.
private final class ModelPickingAnthropicClient: AgentClient, @unchecked Sendable {
    enum Policy { case byCard, firstListed }
    static let need = "text-rendering"
    private let policy: Policy

    init(policy: Policy) { self.policy = policy }

    func stream(
        system: String,
        tools: [AnthropicToolSchema],
        toolSearch: Bool,
        messages: [AnthropicMessage]
    ) -> AsyncThrowingStream<AnthropicStreamEvent, Error> {
        let answer = messages.last?.content.first { $0["type"] as? String == "tool_result" }
        let events: [AnthropicStreamEvent] = answer.map { [.textDelta(proposal($0)), .messageStop(stopReason: .endTurn)] } ?? [
            .toolUseComplete(id: "list-1", name: "list_models", inputJSON: #"{"task":"image_concept"}"#),
            .messageStop(stopReason: .toolUse),
        ]
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }

    private func proposal(_ result: [String: Any]) -> String {
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        let body = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        let models = body["models"] as? [[String: Any]] ?? []
        let pick: [String: Any]? = switch policy {
        case .firstListed: models.first
        case .byCard: models.first { Self.tags($0).contains(Self.need) }
        }
        guard let id = pick?["id"] as? String else { return "No listed model fits." }
        guard (body["pick"] as? String)?.contains("state the reason in one sentence") == true else { return id }
        return "I suggest \(id) because its card names \(Self.need)."
    }

    static func tags(_ model: [String: Any]) -> [String] {
        (model["knowledgeCard"] as? [String: Any])?["tags"] as? [String] ?? []
    }
}

private final class ControlledAnthropicClient: AgentClient, @unchecked Sendable {
    let started: AsyncStream<Void>

    private let lock = NSLock()
    private let startedContinuation: AsyncStream<Void>.Continuation
    private var responseContinuation: AsyncThrowingStream<AnthropicStreamEvent, Error>.Continuation?

    init() {
        (started, startedContinuation) = AsyncStream<Void>.makeStream()
    }

    func stream(
        system: String,
        tools: [AnthropicToolSchema],
        toolSearch: Bool,
        messages: [AnthropicMessage]
    ) -> AsyncThrowingStream<AnthropicStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            responseContinuation = continuation
            lock.unlock()
            startedContinuation.yield()
        }
    }

    func yield(_ event: AnthropicStreamEvent) {
        lock.lock()
        let continuation = responseContinuation
        lock.unlock()
        continuation?.yield(event)
    }

    func finish() {
        lock.lock()
        let continuation = responseContinuation
        lock.unlock()
        continuation?.finish()
    }
}

@MainActor
@Suite("Anthropic runtime adapter")
struct AnthropicRuntimeAdapterTests {
    @Test("signed thinking survives the host tool round trip")
    func signedThinkingSurvivesToolRoundTrip() async throws {
        let thinking = try AnthropicThinkingBlock(json: [
            "type": "thinking", "thinking": "Inspect the edit.", "signature": "signed==",
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [
                .event(.thinkingComplete(thinking)),
                .event(.toolUseComplete(id: "tool-1", name: "host_tool", inputJSON: "{}")),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(),
            executeTool: { _, _, _ in .ok("done") }
        ))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Review")])
        let stream = try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [current],
            currentMessage: current
        ))
        let events = await collectAnthropicEvents(stream)
        #expect(events.map(\.event).contains(.thinking(messageID: nil, block: thinking)))
        let replay = try #require(client.recordedCalls.last?.messages.dropLast().last?.content)
        #expect(replay.first?["type"] as? String == "thinking")
        #expect(replay.first?["signature"] as? String == "signed==")
        #expect(replay.last?["type"] as? String == "tool_use")
    }

    @Test("each request reports its prefix digest and joins consecutive same-role turns")
    func requestDigestAndJoinedWire() async throws {
        let thinking = try AnthropicThinkingBlock(json: [
            "type": "thinking", "thinking": "", "signature": "bound==",
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [
                .event(.thinkingComplete(thinking)),
                .event(.toolUseComplete(id: "tool-1", name: "host_tool", inputJSON: "{}")),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        let hostContext = testHostContext()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: hostContext,
            executeTool: { _, _, _ in .ok("done") }
        ))
        let earlier = AgentRuntimeMessage(role: .user, content: [
            .toolResult(id: "old", content: [.text("old result")], isError: false),
        ])
        let current = AgentRuntimeMessage(role: .user, content: [.text("Continue")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [earlier, current],
            currentMessage: current
        )))
        let digests = events.compactMap { envelope -> String? in
            guard case .providerRequest(let digest) = envelope.event else { return nil }
            return digest
        }
        let calls = client.recordedCalls
        #expect(calls.count == 2)
        #expect(calls.first?.messages.count == 1)
        #expect(calls.first?.messages.first?.content.count == 2)
        let assistant = AgentRuntimeMessage(role: .assistant, content: [
            .thinking(thinking), .toolUse(id: "tool-1", name: "host_tool", inputJSON: "{}"),
        ])
        let results = AgentRuntimeMessage(role: .user, content: [
            .toolResult(id: "tool-1", content: [.text("done")], isError: false),
        ])
        #expect(digests == [
            AnthropicPrefixDigest.of(
                system: hostContext.systemInstructions, tools: hostContext.toolSchemas,
                messages: [earlier, current]
            ),
            AnthropicPrefixDigest.of(
                system: hostContext.systemInstructions, tools: hostContext.toolSchemas,
                messages: [earlier, current, assistant, results]
            ),
        ])
        #expect(digests[0] != digests[1])
    }

    @Test("host owns the Anthropic tool round trip and executes each call once")
    func hostRoundTripExecutesOneToolExactlyOnce() async throws {
        let usage = AgentRuntimeUsage(
            inputTokens: 41,
            outputTokens: 7,
            cacheCreationInputTokens: 9,
            cacheReadInputTokens: 22
        )
        let client = ScriptedAnthropicClient(scripts: [
            [
                .event(.textDelta("Checking.")),
                .event(.toolUseComplete(id: "tool-1", name: "host_tool", inputJSON: #"{"value":"x"}"#)),
                .event(.usage(usage)),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [
                .event(.textDelta("Done.")),
                .event(.messageStop(stopReason: .endTurn)),
            ],
        ])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        var executions: [(String, String, String)] = []
        let hostContext = testHostContext()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: hostContext,
            executeTool: { id, name, inputJSON in
                executions.append((id, name, inputJSON))
                return .ok("host result")
            }
        ))
        let current = AgentRuntimeMessage(role: .user, content: [
            .text("Create it"),
            .image(.init(mediaType: "image/png", base64: "aW1hZ2U=")),
        ])

        let stream = try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [current],
            currentMessage: current
        ))
        let events = await collectAnthropicEvents(stream)
        let payloads = events.map(\.event)

        #expect(executions.count == 1)
        #expect(executions.first?.0 == "tool-1")
        #expect(executions.first?.1 == "host_tool")
        #expect(executions.first?.2 == #"{"value":"x"}"#)
        #expect(payloads.contains(.usage(usage)))
        #expect(payloads.contains(.toolCall(
            messageID: nil,
            id: "tool-1",
            name: "host_tool",
            inputJSON: #"{"value":"x"}"#
        )))
        #expect(payloads.contains(.toolResult(
            id: "tool-1",
            content: [.text("host result")],
            isError: false
        )))
        #expect(anthropicTerminals(events) == [.completed(.endTurn)])
        #expect(adapter.state == .ready(sessionID: sessionID))

        let calls = client.recordedCalls
        #expect(calls.count == 2)
        #expect(calls.first?.system == hostContext.systemInstructions)
        #expect(calls.first?.tools.map(\.name) == ["host_tool"])
        #expect(calls.first?.messages.count == 1)
        #expect(calls.last?.messages.count == 3)
        let initialBlocks = try #require(calls.first?.messages.first?.content)
        #expect(initialBlocks.count == 2)
        #expect(initialBlocks[0]["type"] as? String == "text")
        #expect(initialBlocks[0]["text"] as? String == "Create it")
        #expect(initialBlocks[1]["type"] as? String == "image")
        let imageSource = initialBlocks[1]["source"] as? [String: String]
        #expect(imageSource?["media_type"] == "image/png")
        #expect(imageSource?["data"] == "aW1hZ2U=")
        let resultBlock = try #require(calls.last?.messages.last?.content.first)
        #expect(resultBlock["type"] as? String == "tool_result")
        #expect(resultBlock["tool_use_id"] as? String == "tool-1")
        #expect(resultBlock["is_error"] as? Bool == false)
    }

    @Test("an image with readable text gets the setup model whose card covers text, with a one-sentence reason")
    func readableTextPicksTheModelByItsCard() async throws {
        let setup = ["fal-ai/flux/schnell", "fal-ai/qwen-image"]
        let catalog = ModelCatalog()
        catalog.load(entries: try setup.map { id in try #require(FalModelRegistry.model(for: id)?.entry) })
        catalog.setDiscovered([.fal: FalModelRegistry.discoveredEntries(availableModelIds: Set(setup))])
        let editor = EditorViewModel()
        let tools = ToolHarness(editor: editor, executor: ToolExecutor(
            editor: editor,
            enforceHardGates: false,
            providerActivation: { ProviderActivation(active: [.init(provider: .fal, transport: .api)]) },
            modelCatalog: catalog,
            catalogReadiness: { false },
            catalogDiscoveryProgress: { .idle },
            isModelEnabled: { _ in true },
            modelSetupChoices: { ModelSetupChoices(manual: [.imageConcept: setup]) }
        ))
        let definition = try #require(ToolDefinitions.all.first { $0.name == .listModels })
        let context = AgentRuntimeHostContext(
            interfaceLanguage: .init(identifier: "en-GB", displayName: "English"),
            baseInstructions: AgentInstructions.serverInstructions,
            pack: nil,
            phaseInstructions: nil,
            toolSchemas: [.init(name: definition.name.rawValue, description: definition.description, inputSchema: definition.inputSchema)],
            authority: [.toolSchemas, .toolExecution]
        )

        func turn(_ policy: ModelPickingAnthropicClient.Policy) async throws -> (reply: String, models: [[String: Any]]) {
            let adapter = AnthropicRuntimeAdapter(client: ModelPickingAnthropicClient(policy: policy))
            let sessionID = UUID()
            var listing = ""
            try adapter.start(testSessionRequest(sessionID: sessionID, hostContext: context, executeTool: { _, name, inputJSON in
                let args = (try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8))) as? [String: Any] ?? [:]
                let result = await tools.runRaw(name, args: args)
                listing = ToolHarness.textOf(result)
                return result
            }))
            let current = AgentRuntimeMessage(role: .user, content: [.text("Make a poster that reads “Night Train”.")])
            let events = await collectAnthropicEvents(try adapter.send(.init(
                sessionID: sessionID, turnID: UUID(), messages: [current], currentMessage: current)))
            #expect(anthropicTerminals(events) == [.completed(.endTurn)])
            let reply = events.compactMap { envelope -> String? in
                guard case .text(_, let text, true) = envelope.event else { return nil }
                return text
            }.joined()
            let body = try #require(try JSONSerialization.jsonObject(with: Data(listing.utf8)) as? [String: Any])
            return (reply, try #require(body["models"] as? [[String: Any]]))
        }
        /// The proposal names one listed model whose card covers readable text and gives one sentence as the reason.
        func fits(_ reply: String, _ models: [[String: Any]]) -> Bool {
            let named = models.filter { model in
                guard let id = model["id"] as? String else { return false }
                return reply.contains(id)
            }
            guard named.count == 1, ModelPickingAnthropicClient.tags(named[0]).contains(ModelPickingAnthropicClient.need) else { return false }
            return reply.contains(" because ") && reply.hasSuffix(".") && reply.components(separatedBy: ".").count == 2
        }

        let picked = try await turn(.byCard)
        #expect(picked.models.compactMap { $0["id"] as? String } == setup.map(ModelCatalog.deriveLogicalId))
        #expect(picked.reply.contains(ModelCatalog.deriveLogicalId(setup[1])))
        #expect(fits(picked.reply, picked.models))
        let first = try await turn(.firstListed)
        #expect(!fits(first.reply, first.models), "always taking the first model is not a pick by fit")
    }

    @Test("each announced call reports its start only once the call before it has answered")
    func announcedCallsStartInOrder() async throws {
        let client = ScriptedAnthropicClient(scripts: [
            [
                .event(.toolUseComplete(id: "a", name: "host_tool", inputJSON: "{}")),
                .event(.toolUseComplete(id: "b", name: "host_tool", inputJSON: "{}")),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(sessionID: sessionID, executeTool: { _, _, _ in .ok("done") }))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Run both")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [current], currentMessage: current)))
        let order = events.compactMap { envelope -> String? in
            switch envelope.event {
            case .toolStarted(let id): "start \(id)"
            case .toolResult(let id, _, _): "result \(id)"
            default: nil
            }
        }
        #expect(order == ["start a", "result a", "start b", "result b"])
    }

    @Test("host decision suspends the turn and later calls are not executed")
    func suspensionStopsProviderLoopAndSkipsLaterExecution() async throws {
        let client = ScriptedAnthropicClient(scripts: [[
            .event(.toolUseComplete(id: "dialog", name: "show_dialog", inputJSON: "{}")),
            .event(.toolUseComplete(id: "late", name: "host_tool", inputJSON: "{}")),
            .event(.messageStop(stopReason: .toolUse)),
        ]])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        var executed: [String] = []
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["show_dialog", "host_tool"]),
            executeTool: { _, name, _ in
                executed.append(name)
                return name == "show_dialog"
                    ? .suspended("Waiting for the user")
                    : .ok("must not run")
            }
        ))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Ask me")])

        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [current],
            currentMessage: current
        )))
        let payloads = events.map(\.event)

        #expect(executed == ["show_dialog"])
        #expect(!payloads.contains(.toolStarted(id: "late")))
        #expect(client.recordedCalls.count == 1)
        #expect(payloads.contains(.toolResult(
            id: "dialog",
            content: [.text("Waiting for the user")],
            isError: false
        )))
        #expect(payloads.contains(.toolResult(
            id: "late",
            content: [.text("Not executed: an earlier tool opened a host decision and suspended this turn.")],
            isError: true
        )))
        #expect(anthropicTerminals(events) == [.completed(.toolUse)])
    }

    @Test("EOF without a stop reason is a protocol failure with one terminal")
    func eofWithoutStopReasonFails() async throws {
        let client = ScriptedAnthropicClient(scripts: [[
            .event(.textDelta("partial")),
        ]])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(sessionID: sessionID))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Hello")])

        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [current],
            currentMessage: current
        )))

        let failures = events.compactMap { event -> AgentRuntimeFailure? in
            guard case .error(let failure) = event.event else { return nil }
            return failure
        }
        #expect(failures.count == 1)
        #expect(failures.first?.kind == .protocolViolation)
        #expect(failures.first?.message.contains("without a terminal stop reason") == true)
        #expect(anthropicTerminals(events) == [.failed])
        guard case .failed(let failedSession, _) = adapter.state else {
            Issue.record("Expected failed runtime state")
            return
        }
        #expect(failedSession == sessionID)
    }

    @Test("cancellation wins over late Anthropic events and emits one terminal")
    func cancellationDropsLateProviderEvents() async throws {
        let client = ControlledAnthropicClient()
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(sessionID: sessionID))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Wait")])
        var started = client.started.makeAsyncIterator()
        let stream = try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [current],
            currentMessage: current
        ))
        let collector = Task { await collectAnthropicEvents(stream) }
        _ = await started.next()

        adapter.cancel(sessionID: sessionID)
        client.yield(.textDelta("late"))
        client.yield(.messageStop(stopReason: .endTurn))
        client.finish()

        let events = await collector.value
        let payloads = events.map(\.event)
        #expect(anthropicTerminals(events) == [.cancelled])
        #expect(!payloads.contains(.text(messageID: nil, value: "late", isDelta: true)))
        #expect(adapter.state == .ready(sessionID: sessionID))
    }

    @Test("cancel invalidates actual tool response evidence before late work")
    func cancellationDiscardsModelResponseEvidence() async throws {
        let client = ControlledAnthropicClient()
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID(), turnID = UUID()
        try adapter.start(testSessionRequest(sessionID: sessionID))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Review")])
        var started = client.started.makeAsyncIterator()
        let stream = try adapter.send(.init(sessionID: sessionID, turnID: turnID, messages: [current], currentMessage: current))
        _ = await started.next()
        client.yield(.responseMetadata(messageID: "response", modelID: "actual-model"))
        client.yield(.toolUseComplete(id: "review", name: "write_render_review_page", inputJSON: "{}"))
        var iterator = stream.makeAsyncIterator()
        while let envelope = await iterator.next() {
            if case .toolCall = envelope.event { break }
        }
        #expect(adapter.modelResponseEvidence(toolUseID: "review") != nil)
        #expect(await adapter.awaitModelResponseEvidence(toolUseID: "review", sessionID: sessionID, turnID: turnID) != nil)
        adapter.cancel(sessionID: sessionID)
        #expect(adapter.modelResponseEvidence(toolUseID: "review") == nil)
        #expect(await adapter.awaitModelResponseEvidence(toolUseID: "review", sessionID: sessionID, turnID: turnID) == nil)
        client.yield(.toolUseComplete(id: "late", name: "write_render_review_page", inputJSON: "{}"))
        client.finish()
        while await iterator.next() != nil {}
        #expect(adapter.modelResponseEvidence(toolUseID: "late") == nil)
    }

    @Test("contract rejects missing, foreign, concurrent, and non-user turns")
    func validatesSessionAndTurnOwnership() async throws {
        let client = ControlledAnthropicClient()
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        let user = AgentRuntimeMessage(role: .user, content: [.text("hello")])
        let assistant = AgentRuntimeMessage(role: .assistant, content: [.text("not input")])

        #expect(throws: AgentRuntimeContractError.sessionNotStarted) {
            _ = try adapter.send(.init(
                sessionID: sessionID,
                turnID: UUID(),
                messages: [user],
                currentMessage: user
            ))
        }
        try adapter.start(testSessionRequest(sessionID: sessionID))
        #expect(throws: AgentRuntimeContractError.sessionMismatch) {
            _ = try adapter.send(.init(
                sessionID: UUID(),
                turnID: UUID(),
                messages: [user],
                currentMessage: user
            ))
        }
        #expect(throws: AgentRuntimeContractError.invalidCurrentMessage) {
            _ = try adapter.send(.init(
                sessionID: sessionID,
                turnID: UUID(),
                messages: [assistant],
                currentMessage: assistant
            ))
        }
        let differentUser = AgentRuntimeMessage(role: .user, content: [.text("different")])
        #expect(throws: AgentRuntimeContractError.invalidCurrentMessage) {
            _ = try adapter.send(.init(
                sessionID: sessionID,
                turnID: UUID(),
                messages: [user],
                currentMessage: differentUser
            ))
        }
        let stream = try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [user],
            currentMessage: user
        ))
        #expect(throws: AgentRuntimeContractError.turnAlreadyRunning) {
            _ = try adapter.send(.init(
                sessionID: sessionID,
                turnID: UUID(),
                messages: [user],
                currentMessage: user
            ))
        }
        adapter.cancel(sessionID: sessionID)
        _ = await collectAnthropicEvents(stream)
        adapter.end(sessionID: sessionID)
        #expect(adapter.state == .ended(sessionID: sessionID))
    }

    @Test("authentication errors are normalized and terminate once")
    func authenticationFailureIsNormalized() async throws {
        let client = ScriptedAnthropicClient(scripts: [[
            .failure(.httpError(status: 401, body: "expired")),
        ]])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(sessionID: sessionID))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Hello")])

        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID,
            turnID: UUID(),
            messages: [current],
            currentMessage: current
        )))
        let payloads = events.map(\.event)

        #expect(payloads.contains(.error(.init(
            kind: .authenticationRequired,
            message: "Anthropic API error (401): expired"
        ))))
        #expect(anthropicTerminals(events) == [.failed])
    }

    @Test("tool search steps replay unchanged and the tool set stays byte-stable across turns")
    func toolSearchStepsReplayWithStableTools() async throws {
        let use = try AnthropicServerToolBlock(json: [
            "type": "server_tool_use", "id": "srvtoolu_1", "name": AnthropicToolSearch.toolName,
            "input": ["pattern": "host"],
        ])
        let found = try AnthropicServerToolBlock(json: [
            "type": "tool_search_tool_result", "tool_use_id": "srvtoolu_1",
            "content": [
                "type": "tool_search_tool_search_result",
                "tool_references": [["type": "tool_reference", "tool_name": "host_tool"]],
            ],
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [
                .event(.serverToolComplete(use)),
                .event(.serverToolComplete(found)),
                .event(.toolUseComplete(id: "tool-1", name: "host_tool", inputJSON: "{}")),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
            [.event(.textDelta("Again.")), .event(.messageStop(stopReason: .endTurn))],
        ], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        let hostContext = testHostContext(toolNames: ["get_project_state", "host_tool"])
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: hostContext,
            executeTool: { _, _, _ in .ok("done") }
        ))
        let first = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let firstEvents = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [first], currentMessage: first, toolSearch: true
        )))
        #expect(firstEvents.map(\.event).contains(.serverTool(messageID: nil, block: use)))
        #expect(firstEvents.map(\.event).contains(.serverTool(messageID: nil, block: found)))
        let replayed = try #require(client.recordedCalls.last?.messages.dropLast().last?.content)
        #expect(replayed.compactMap { $0["type"] as? String } == ["server_tool_use", "tool_search_tool_result", "tool_use"])
        #expect(NSDictionary(dictionary: replayed[0]).isEqual(to: use.json))
        #expect(NSDictionary(dictionary: replayed[1]).isEqual(to: found.json))

        let second = AgentRuntimeMessage(role: .user, content: [.text("Again")])
        let history = [
            first,
            AgentRuntimeMessage(role: .assistant, content: [
                .serverTool(use), .serverTool(found), .toolUse(id: "tool-1", name: "host_tool", inputJSON: "{}"),
            ]),
            AgentRuntimeMessage(role: .user, content: [.toolResult(id: "tool-1", content: [.text("done")], isError: false)]),
            AgentRuntimeMessage(role: .assistant, content: [.text("Done.")]),
            second,
        ]
        _ = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: history, currentMessage: second, toolSearch: true
        )))

        let model = AnthropicModelFixtures.info(AnthropicModelFixtures.opus55)
        let toolBytes = try client.recordedCalls.map { call -> Data in
            let body = AnthropicRequestBody.build(
                model: model, system: call.system, tools: call.tools, toolSearch: call.toolSearch,
                messages: call.messages
            )
            return try JSONSerialization.data(withJSONObject: try #require(body["tools"]), options: [.sortedKeys])
        }
        #expect(toolBytes.count == 3)
        #expect(Set(toolBytes).count == 1)
        #expect(Set(client.recordedCalls.map(\.system)).count == 1)
    }

    @Test("a chat's frozen tools load up front with an identical tool list on every turn")
    func pinnedToolsLoadOnEveryTurn() async throws {
        let client = ScriptedAnthropicClient(scripts: [
            [.event(.textDelta("One.")), .event(.messageStop(stopReason: .endTurn))],
            [.event(.textDelta("Two.")), .event(.messageStop(stopReason: .endTurn))],
        ], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        let hostContext = testHostContext(toolNames: ["get_project_state", "write_brief", "write_treatment"])
        try adapter.start(testSessionRequest(sessionID: sessionID, hostContext: hostContext))
        let first = AgentRuntimeMessage(role: .user, content: [.text("One")])
        let second = AgentRuntimeMessage(role: .user, content: [.text("Two")])
        let turns = [
            [first],
            [first, AgentRuntimeMessage(role: .assistant, content: [.text("One.")]), second],
        ]
        var digests: [String] = []
        for messages in turns {
            let events = await collectAnthropicEvents(try adapter.send(.init(
                sessionID: sessionID, turnID: UUID(), messages: messages,
                currentMessage: try #require(messages.last), toolSearch: true, toolSearchPinnedTools: ["write_brief"]
            )))
            digests += events.compactMap { envelope -> String? in
                guard case .providerRequest(let digest) = envelope.event else { return nil }
                return digest
            }
        }

        let model = AnthropicModelFixtures.info(AnthropicModelFixtures.opus55)
        let bodies = client.recordedCalls.map {
            AnthropicRequestBody.build(
                model: model, system: $0.system, tools: $0.tools, toolSearch: $0.toolSearch, messages: $0.messages
            )
        }
        let toolLists = try bodies.map { try #require($0["tools"] as? [[String: Any]]) }
        #expect(toolLists.count == 2)
        let deferred = toolLists[0].filter { $0["defer_loading"] as? Bool == true }.compactMap { $0["name"] as? String }
        #expect(deferred == ["write_treatment"])
        let encoded = try toolLists.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        #expect(Set(encoded).count == 1)
        #expect(digests.first == AnthropicPrefixDigest.of(
            system: hostContext.systemInstructions, tools: hostContext.toolSchemas,
            toolSearch: true, pinnedTools: ["write_brief"], messages: [first]
        ))
        #expect(digests.first != AnthropicPrefixDigest.of(
            system: hostContext.systemInstructions, tools: hostContext.toolSchemas,
            toolSearch: true, messages: [first]
        ))
    }

    @Test("a provider that rejects tool search gets the same turn again with every tool loaded", arguments: [
        "tools.0.type: \(AnthropicToolSearch.toolType) is not supported",
        "Tool search is not available for this model.",
    ])
    func rejectedToolSearchRetriesOnce(reason: String) async throws {
        let thinking = try AnthropicThinkingBlock(json: [
            "type": "thinking", "thinking": "", "signature": "with-search==",
        ])
        let use = try AnthropicServerToolBlock(json: [
            "type": "server_tool_use", "id": "srvtoolu_1", "name": AnthropicToolSearch.toolName,
            "input": ["pattern": "host"],
        ])
        let rejection = AnthropicTestStep.failure(.httpError(status: 400, body: reason))
        let client = ScriptedAnthropicClient(scripts: [
            [rejection], [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        let hostContext = testHostContext(toolNames: ["get_project_state", "host_tool"])
        try adapter.start(testSessionRequest(sessionID: sessionID, hostContext: hostContext))
        let first = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let reply = AgentRuntimeMessage(role: .assistant, content: [.thinking(thinking), .serverTool(use), .text("Found.")])
        let current = AgentRuntimeMessage(role: .user, content: [.text("Again")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [first, reply, current], currentMessage: current, toolSearch: true
        )))

        #expect(anthropicTerminals(events) == [.completed(.endTurn)])
        #expect(client.recordedCalls.map(\.toolSearch) == [true, false])
        #expect(!client.supportsToolSearch)
        let retried = try #require(client.recordedCalls.last?.messages)
        #expect(retried.map(\.role) == [.user, .assistant, .user])
        #expect(retried[1].content.compactMap { $0["type"] as? String } == ["text"])
        let digest = events.compactMap { envelope -> String? in
            guard case .providerRequest(let digest) = envelope.event else { return nil }
            return digest
        }.last
        #expect(digest == AnthropicPrefixDigest.of(
            system: hostContext.systemInstructions, tools: hostContext.toolSchemas, messages: [first, reply, current]
        ))
    }

    @Test("a refused stored search step drops search for this turn only", arguments: [
        "messages.1.content.1.tool_search_tool_result.content: Field required",
        "messages.1: tool_search_tool_regex call has no result",
        "Unexpected tool_use_id in tool_search_tool_result blocks: srvtoolu_1",
        "Unexpected tool_use_id in Tool_Search_Tool_Result blocks: srvtoolu_1",
        "Messages[1].content[0]: tool_search_tool_regex call has no result",
    ])
    func refusedStoredSearchStepKeepsTheModel(reason: String) async throws {
        let use = try AnthropicServerToolBlock(json: [
            "type": "server_tool_use", "id": "srvtoolu_1", "name": AnthropicToolSearch.toolName,
            "input": ["pattern": "host"],
        ])
        let found = try AnthropicServerToolBlock(json: [
            "type": "tool_search_tool_result", "tool_use_id": "srvtoolu_1",
            "content": [
                "type": "tool_search_tool_search_result",
                "tool_references": [["type": "tool_reference", "tool_name": "host_tool"]],
            ],
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [.failure(.httpError(status: 400, body: reason))],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
            [.event(.textDelta("Again.")), .event(.messageStop(stopReason: .endTurn))],
        ], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["get_project_state", "host_tool"])
        ))
        let first = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let reply = AgentRuntimeMessage(role: .assistant, content: [.serverTool(use), .serverTool(found), .text("Found.")])
        let current = AgentRuntimeMessage(role: .user, content: [.text("Again")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [first, reply, current], currentMessage: current, toolSearch: true
        )))
        #expect(anthropicTerminals(events) == [.completed(.endTurn)])
        #expect(client.recordedCalls.map(\.toolSearch) == [true, false])
        #expect(client.supportsToolSearch)
        let sent = client.recordedCalls.map { call in call.messages[1].content.compactMap { $0["type"] as? String } }
        #expect(sent == [["server_tool_use", "tool_search_tool_result", "text"], ["text"]])

        let next = AgentRuntimeMessage(role: .user, content: [.text("Once more")])
        _ = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [next], currentMessage: next, toolSearch: true
        )))
        #expect(client.recordedCalls.map(\.toolSearch) == [true, false, true])
    }

    @Test("a rejection between preparing the history and sending it drops the thinking signed with search")
    func rejectionBeforeTheFirstRequest() async throws {
        let thinking = try AnthropicThinkingBlock(json: [
            "type": "thinking", "thinking": "", "signature": "with-search==",
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["get_project_state", "host_tool"])
        ))
        let first = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let reply = AgentRuntimeMessage(role: .assistant, content: [.thinking(thinking), .text("Found.")])
        let current = AgentRuntimeMessage(role: .user, content: [.text("Again")])
        _ = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [first, reply, current], currentMessage: current,
            toolSearch: true
        )))
        let call = try #require(client.recordedCalls.first)
        #expect(!call.toolSearch)
        #expect(call.messages[1].content.compactMap { $0["type"] as? String } == ["text"])
    }

    @Test("a rejection found by another chat applies from the next request of a running turn")
    func rejectionElsewhereAppliesMidTurn() async throws {
        let thinking = try AnthropicThinkingBlock(json: [
            "type": "thinking", "thinking": "", "signature": "with-search==",
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [
                .event(.thinkingComplete(thinking)),
                .event(.toolUseComplete(id: "tool-1", name: "host_tool", inputJSON: "{}")),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["get_project_state", "host_tool"]),
            executeTool: { _, _, _ in
                client.disableToolSearch()
                return .ok("done")
            }
        ))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [current], currentMessage: current, toolSearch: true
        )))
        #expect(anthropicTerminals(events) == [.completed(.endTurn)])
        let continued = try #require(client.recordedCalls.last?.messages)
        #expect(continued[1].content.compactMap { $0["type"] as? String } == ["tool_use"])
    }

    @Test("other provider errors are reported without a retry", arguments: [
        AnthropicClientError.httpError(status: 400, body: "messages.1.content.0: invalid signature"),
        .httpError(status: 529, body: "tool_search is overloaded"),
    ])
    func unrelatedErrorsDoNotRetry(error: AnthropicClientError) async throws {
        let client = ScriptedAnthropicClient(scripts: [[.failure(error)]], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["get_project_state", "host_tool"])
        ))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [current], currentMessage: current, toolSearch: true
        )))
        #expect(anthropicTerminals(events) == [.failed])
        #expect(client.recordedCalls.count == 1)
        #expect(client.supportsToolSearch)
    }

    @Test("a paused server turn resumes as-is without an extra user message")
    func pausedServerTurnResumes() async throws {
        let use = try AnthropicServerToolBlock(json: [
            "type": "server_tool_use", "id": "srvtoolu_1", "name": AnthropicToolSearch.toolName,
            "input": ["pattern": "host"],
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [.event(.textDelta("Searching.")), .event(.serverToolComplete(use)), .event(.messageStop(stopReason: .pauseTurn))],
            [.event(.textDelta("Done.")), .event(.messageStop(stopReason: .endTurn))],
        ], supportsToolSearch: true)
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["get_project_state", "host_tool"])
        ))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [current], currentMessage: current, toolSearch: true
        )))

        #expect(anthropicTerminals(events) == [.completed(.endTurn)])
        let calls = client.recordedCalls
        #expect(calls.count == 2)
        let resumed = try #require(calls.last?.messages)
        #expect(resumed.map(\.role) == [.user, .assistant])
        #expect(resumed.last?.content.compactMap { $0["type"] as? String } == ["text", "server_tool_use"])
    }

    @Test("repeated pauses stop after the continuation limit")
    func pauseContinuationIsBounded() async throws {
        let use = try AnthropicServerToolBlock(json: [
            "type": "server_tool_use", "id": "srvtoolu_1", "name": AnthropicToolSearch.toolName,
            "input": [String: Any](),
        ])
        let paused: [AnthropicTestStep] = [.event(.serverToolComplete(use)), .event(.messageStop(stopReason: .pauseTurn))]
        let client = ScriptedAnthropicClient(
            scripts: Array(repeating: paused, count: AnthropicRuntimeAdapter.maximumPauseContinuations + 2),
            supportsToolSearch: true
        )
        let adapter = AnthropicRuntimeAdapter(client: client)
        let sessionID = UUID()
        try adapter.start(testSessionRequest(
            sessionID: sessionID,
            hostContext: testHostContext(toolNames: ["get_project_state", "host_tool"])
        ))
        let current = AgentRuntimeMessage(role: .user, content: [.text("Find it")])
        let events = await collectAnthropicEvents(try adapter.send(.init(
            sessionID: sessionID, turnID: UUID(), messages: [current], currentMessage: current, toolSearch: true
        )))

        #expect(anthropicTerminals(events) == [.completed(.pauseTurn)])
        #expect(client.recordedCalls.count == AnthropicRuntimeAdapter.maximumPauseContinuations + 1)
    }

    @Test("a paused turn's continuation is its own assistant message and replays exactly as sent")
    func pausedTurnReplaysAsSent() async throws {
        let thinking = try AnthropicThinkingBlock(json: [
            "type": "thinking", "thinking": "", "signature": "after-pause==",
        ])
        let client = ScriptedAnthropicClient(scripts: [
            [.event(.textDelta("A")), .event(.messageStop(stopReason: .pauseTurn))],
            [
                .event(.textDelta("B")),
                .event(.toolUseComplete(id: "tool-1", name: "host_tool", inputJSON: "{}")),
                .event(.messageStop(stopReason: .toolUse)),
            ],
            [.event(.thinkingComplete(thinking)), .event(.textDelta("C")), .event(.messageStop(stopReason: .endTurn))],
            [.event(.textDelta("D")), .event(.messageStop(stopReason: .endTurn))],
        ])
        let adapter = AnthropicRuntimeAdapter(client: client)
        let service = AgentService(
            backend: .anthropicAPI,
            refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in adapter },
            runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { testHostContext() },
            modelCatalogDefaults: AnthropicModelFixtures.isolatedDefaults()
        )
        service.loadSessions(from: nil)

        #expect(service.send(text: "Find it", mentions: []))
        for _ in 0..<500 where client.recordedCalls.count < 3 || service.isStreaming {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(service.send(text: "Next", mentions: []))
        for _ in 0..<500 where client.recordedCalls.count < 4 || service.isStreaming {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let assistants = service.messages.filter { $0.role == .assistant }
        #expect(assistants.map(\.blocks) == [
            [.text("A")],
            [.text("B"), .toolUse(id: "tool-1", name: "host_tool", inputJSON: "{}")],
            [.thinking(thinking), .text("C")],
            [.text("D")],
        ])
        #expect(Set(assistants.prefix(3).compactMap(\.providerPrefixDigest)).count == 3)
        let calls = client.recordedCalls
        #expect(calls.count == 4)
        guard calls.count == 4 else { return }
        let sent = calls[2].messages.map(wireJSON)
        let replayed = calls[3].messages.map(wireJSON)
        #expect(sent.count == 3)
        #expect(Array(replayed.prefix(sent.count)) == sent)
        #expect(calls[3].messages.dropFirst(sent.count).first?.content.first?["signature"] as? String == "after-pause==")
    }
}

private func wireJSON(_ message: AnthropicMessage) -> String {
    let object: [String: Any] = ["role": message.role.rawValue, "content": message.content]
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
    return String(decoding: data, as: UTF8.self)
}

@MainActor
private func testSessionRequest(
    sessionID: UUID,
    hostContext: AgentRuntimeHostContext = testHostContext(),
    executeTool: @escaping AgentRuntimeToolExecutor = { _, _, _ in .ok("unused") }
) -> AgentRuntimeSessionRequest {
    AgentRuntimeSessionRequest(
        sessionID: sessionID,
        runtimeGenerationID: UUID(),
        providerSessionID: nil,
        priorMessages: [],
        hostContext: hostContext,
        workingDirectory: URL(fileURLWithPath: "/tmp/project"),
        pluginDirectories: [],
        providerExtensions: [],
        mcpPort: 19_789,
        executeTool: executeTool
    )
}

private func testHostContext(
    toolNames: [String] = ["host_tool"]
) -> AgentRuntimeHostContext {
    AgentRuntimeHostContext(
        interfaceLanguage: .init(identifier: "en-GB", displayName: "English"),
        baseInstructions: "Host instructions",
        pack: .init(id: "musicvideo", version: "1.0.0", projectSchema: "1", currentPhase: "story"),
        phaseInstructions: "Write the story.",
        toolSchemas: toolNames.map {
            .init(name: $0, description: "Schema for \($0)", inputSchema: ["type": "object"])
        },
        authority: [.toolSchemas, .toolExecution, .structuredDialogs, .outputApprovals, .gateRefusals]
    )
}

@MainActor
private func collectAnthropicEvents(
    _ stream: AsyncStream<AgentRuntimeEventEnvelope>
) async -> [AgentRuntimeEventEnvelope] {
    var result: [AgentRuntimeEventEnvelope] = []
    for await envelope in stream {
        result.append(envelope)
    }
    return result
}

private func anthropicTerminals(
    _ events: [AgentRuntimeEventEnvelope]
) -> [AgentRuntimeTerminal] {
    events.compactMap {
        guard case .terminal(let terminal) = $0.event else { return nil }
        return terminal
    }
}
