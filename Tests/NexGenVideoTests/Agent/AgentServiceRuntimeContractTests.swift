import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("AgentService runtime contract")
struct AgentServiceRuntimeContractTests {
    @Test("Later keeps the old MCP turn fenced and rotates it on the next turn, also one the app starts",
          arguments: [AgentBackend.claudeCode, .codexAppServer], [false, true])
    func laterRotatesEmbeddedRuntime(backend: AgentBackend, startedByApp: Bool) async throws {
        let runtime = FakeRuntimeAdapter(backend: backend)
        let service = AgentService(backend: backend, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) }, apiKeyLoader: { nil })
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel(); editor.releaseWorkingCopy() }
        service.newChat()
        #expect(service.send(text: "Prepare the phase.", mentions: []))
        await waitUntil { runtime.sendRequests.count == 1 }
        let first = try #require(runtime.sendRequests.first)
        let oldSession = try #require(runtime.startRequests.first ?? runtime.resumeRequests.first)
        let origin = ToolCallOrigin.embeddedRuntime(chatSessionID: first.sessionID,
            runtimeGenerationID: oldSession.runtimeGenerationID)
        let request = try service.requestGateApproval(GateApproval(phase: "brief", declaredProductionContract: nil), origin: origin)
        runtime.emit(.terminal(.completed(.endTurn)), for: first); runtime.finish(first)
        await waitUntil { !service.isStreaming }
        #expect(await service.resolveGate(.declined, approvalID: request.approval.id)?.isError == false)
        #expect(!service.hasPendingHostFollowUp)
        #expect(runtime.sendRequests.count == 1)
        #expect(service.toolCallBlockReason(tool: .getTimeline, args: [:], origin: origin) != nil)
        #expect(service.send(text: "Use the revised direction now.", mentions: [], hidden: startedByApp))
        await waitUntil { runtime.sendRequests.count == 2 }
        let replacement = try #require(runtime.resumeRequests.last)
        #expect(replacement.runtimeGenerationID != oldSession.runtimeGenerationID)
        #expect(runtime.endedSessionIDs.contains(first.sessionID))
        let oldCall = await oldSession.executeTool("old", "get_timeline", "{}")
        let newCall = await replacement.executeTool("new", "get_timeline", "{}")
        #expect(oldCall.isError)
        #expect(!newCall.isError)
        let second = try #require(runtime.sendRequests.last)
        #expect(second.currentMessage.content.contains { if case .text(let value) = $0 { return value.contains("The user chose Later") }; return false })
        runtime.emit(.terminal(.completed(.endTurn)), for: second); runtime.finish(second)
        await waitUntil { !service.isStreaming }
    }

    @Test("A production start without a pack keeps its handoff through an unavailable runtime and starts only once",
        arguments: [false, true])
    func startedCoreRetriesRefusedHandoff(nativeContinue: Bool) async throws {
        let package = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".ngv")
        try Fixtures.prepareProjectPackage(at: package)
        defer { try? FileManager.default.removeItem(at: package) }
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        var readinessFailure: AgentStreamError? = .upstream("Sign in before continuing production.")
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { readinessFailure },
            runtimeHostContextOverride: { .hostOwned(tools: []) })
        service.loadSessions(from: nil)
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel(); editor.releaseWorkingCopy() }
        editor.projectURL = package
        var pipelineChanged = false
        editor.onPipelineChanged = { pipelineChanged = true }
        editor.startProduction()
        await editor.waitForProductionStartup()
        #expect(editor.declaredProductionContract == .current)
        #expect(pipelineChanged)
        #expect(service.streamError?.localizedDescription == readinessFailure?.localizedDescription)
        #expect(service.messages.isEmpty)
        #expect(runtime.sendRequests.isEmpty)
        readinessFailure = nil
        if nativeContinue { #expect(editor.continueProductionPhase("project_init")) }
        else { await editor.refreshEngineState() }
        await waitUntil { runtime.sendRequests.count == 1 }
        let turn = try #require(runtime.sendRequests.first)
        #expect(service.messages.filter { $0.role == .user }.count == 1)
        #expect(service.messages.last?.hidden == true)
        #expect(service.currentTaskPhase == "project_init")
        #expect(!editor.pipelinePhaseRunCoordinator.hasRunningJobs)
        runtime.emit(.terminal(.completed(.endTurn)), for: turn)
        runtime.finish(turn)
        await waitUntil { !service.isStreaming }
        await editor.refreshEngineState()
        #expect(runtime.sendRequests.count == 1)
        #expect(service.messages.filter { $0.role == .user }.count == 1)
    }

    @Test("Gate continuation uses its new phase without inventing a user task or borrowing history")
    func gateContinuationReplacesHistoricalTaskPhase() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let package = temporary.appendingPathComponent("project.ngv")
        _ = try CurrentProductionProjectFixture.create(at: package, name: "fixture")
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel(); editor.releaseWorkingCopy() }
        editor.projectURL = package
        await editor.refreshEngineState()
        let liveRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        #expect(service.sendWorkOrder(.init(title: "Set up the project", systemImage: "folder",
            prompt: "Complete the project setup.", phase: "project_init"), direction: "", mentions: []))
        await waitUntil { runtime.sendRequests.count == 1 }
        #expect(service.currentTaskPhase == "project_init")
        service.cancel()
        service.isStreaming = true
        let origin = ToolCallOrigin.inAppChat(sessionID: try #require(service.currentSessionId))
        _ = try service.requestGateApproval(GateApproval(phase: "project_init", dataRoot: liveRoot, declaredProductionContract: .current), origin: origin)
        let result = await service.resolveGate(.approved, approvalID: service.pendingGateApproval?.id ?? "missing")
        #expect(result?.isError == false)
        #expect(try YAMLArtifactStore(dataRoot: liveRoot).load(Gates.self, at: PipelineLayout.gatesFile).get("project_init").approved)
        await editor.refreshEngineState()
        #expect(editor.projectState?.nextPhaseName == "brief")
        service.isStreaming = false
        service.noteRevisionRequest(origin: origin)
        #expect(service.resumePendingGateFollowUp(nextPhasePrompt: "Write the Brief."))
        #expect(service.currentTaskPhase == "brief")
        let presentation = AgentTaskActivityPresentation(task: service.currentTaskActivity)
        #expect(presentation.title == "Continue production · Brief")
        #expect(presentation.expectedResult == "Prepare Brief for review")
        let followUp = try #require(service.messages.last)
        #expect(followUp.hidden)
        #expect(followUp.userPresentation == nil)
        #expect(!service.revisionRequestIsAdmissible(origin: origin))
        await waitUntil { runtime.sendRequests.count == 2 }
        service.cancel()
        #expect(service.send(text: "Summarize the project.", mentions: [], hidden: true))
        #expect(service.currentTaskPhase == nil)
        #expect(AgentTaskActivityPresentation(task: service.currentTaskActivity).title == "Project task")
    }

    @Test("Generation and clarification resume their suspended task without creating another task receipt",
        arguments: [AgentBackend.anthropicAPI, .claudeCode])
    func samePhaseContinuationsKeepTheirTask(backend: AgentBackend) async throws {
        let runtime = FakeRuntimeAdapter(backend: backend)
        let service = makeService(backend: backend, adapter: runtime)
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel() }
        #expect(service.sendWorkOrder(.init(title: "Complete Bible images", systemImage: "photo",
            prompt: "Complete the Bible.", phase: "bible"), direction: "", mentions: []))
        await waitUntil { runtime.sendRequests.count == 1 }
        let origin = ToolCallOrigin.inAppChat(sessionID: try #require(service.currentSessionId))
        let option = SpendOption(modelId: "fixture", modelName: "Fixture",
            target: .init(modelId: "fixture", provider: .fal, endpoint: "fixture", binding: nil),
            requiresCatalogAvailability: false)
        _ = try service.requestSpendApproval(.init(id: "task-spend", recommendedOptionId: option.id,
            options: [option], actionLabel: "Generate image"), origin: origin, editor: editor,
            execute: { _, _ in .ok("Character sheet generated") })
        let first = try #require(runtime.sendRequests.first)
        runtime.emit(.terminal(.completed(.endTurn)), for: first)
        runtime.finish(first)
        await waitUntil { !service.isStreaming }
        await service.approveSpend(option, recordSelection: false)
        await waitUntil { runtime.sendRequests.count == 2 }
        #expect(service.currentTaskPhase == "bible")
        #expect(service.currentTaskActivity?.title == "Complete Bible images")
        let spendFollowUp = try #require(service.messages.last { $0.role == .user })
        #expect(spendFollowUp.hidden)
        #expect(spendFollowUp.userPresentation == nil)

        let dialog = AgentDialog(id: "task-question", title: "Choose", symbol: "questionmark",
            intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [])
        try service.presentDialog(dialog, origin: origin)
        let second = runtime.sendRequests[1]
        runtime.emit(.terminal(.completed(.endTurn)), for: second)
        runtime.finish(second)
        await waitUntil { !service.isStreaming }
        service.submitDialog(dialog, result: .init(selectedLabels: [:], toggles: [:], direction: "Keep the approved look"))
        await waitUntil { runtime.sendRequests.count == 3 }
        #expect(service.currentTaskPhase == "bible")
        #expect(service.currentTaskActivity?.title == "Complete Bible images")
        let answer = try #require(service.messages.last { $0.role == .user })
        #expect(answer.userPresentation?.typedText == "Keep the approved look")
        #expect(AgentTurnActivity.workOrder(answer.userPresentation) == nil)
        service.cancel()
        #expect(service.send(text: "Explain the timeline", mentions: []))
        #expect(service.currentTaskPhase == nil)
        #expect(service.currentTaskActivity == nil)
    }

    @Test("A stopped turn leaves no result, whether it ended in text or after a tool", arguments: [false, true])
    func stoppedTurnHasNoResult(afterTool: Bool) async throws {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        defer { service.cancel() }
        #expect(service.send(text: "Write the script.", mentions: []))
        await waitUntil { runtime.sendRequests.count == 1 }
        let turn = try #require(runtime.sendRequests.first)
        runtime.emit(.text(messageID: nil, value: "I start with scene one.", isDelta: false), for: turn)
        if afterTool {
            runtime.emit(.toolCall(messageID: nil, id: "read", name: "get_timeline", inputJSON: "{}"), for: turn)
            runtime.emit(.toolResult(id: "read", content: [.text("{}")], isError: false), for: turn)
        }
        await waitUntil { service.messages.last?.role == (afterTool ? .user : .assistant) && service.messages.count > 1 }
        service.cancel()
        #expect(AgentTranscriptProjection.lastResult(messages: service.messages, isStreaming: false) == nil)
    }

    @Test("A question saved without its task continues the phase of the work order that asked it")
    func savedQuestionWithoutTaskKeepsItsPhase() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dialog = AgentDialog(id: "saved-question", title: "Choose", symbol: "questionmark",
            intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [])
        var session = ChatSession(messages: [AgentMessage(role: .user, blocks: [.text("Complete the Bible.")], hidden: true,
            userPresentation: .init(choiceRecord: .init(selections: [.init(label: "Task", values: ["Complete Bible images"]),
                .init(label: "Phase", values: ["bible"])], attachmentNames: [], confirmed: true), typedText: nil))])
        session.decision = ChatSessionDecision(dialog: dialog, origin: .inAppChat(sessionID: session.id), draft: .init(), selections: [:])
        try persistSession(session, at: root)
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        defer { service.cancel() }
        service.loadSessions(from: root)
        let restored = try #require(service.pendingDialog)
        service.submitDialog(restored, result: .init(selectedLabels: [:], toggles: [:], direction: "Keep the look"))
        await waitUntil { runtime.sendRequests.count == 1 }
        #expect(service.currentTaskPhase == "bible")
        #expect(service.currentTaskActivity?.title == "Complete Bible images")
    }

    @Test("A reply quotes the answer it is about, never an interrupted one")
    func replyLeavesInterruptedTextOut() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let answer = AgentMessage(role: .assistant, blocks: [.text("Which ending do you prefer?")])
        var partial = AgentMessage(role: .assistant, blocks: [.text("Half a thought")])
        partial.isIncompleteAPIResponse = true
        // A later turn that was stopped after a tool keeps its text in a complete message.
        var stopped = AgentMessage(role: .assistant, blocks: [])
        stopped.isIncompleteAPIResponse = true
        try persistSession(ChatSession(messages: [AgentMessage(role: .user, blocks: [.text("Plan it")]), answer, partial,
            AgentMessage(role: .user, blocks: [.text("Check the timeline")]),
            AgentMessage(role: .assistant, blocks: [.text("I read the timeline first."),
                .toolUse(id: "read", name: "get_timeline", inputJSON: "{}")]),
            AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "read", content: [.text("{}")], isError: false)]),
            stopped]), at: root)
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        defer { service.cancel() }
        service.loadSessions(from: root)
        let task = try #require(service.replyTask(to: answer.id))
        #expect(service.sendWorkOrder(task, direction: "The quiet one", mentions: []))
        let sent = try #require(service.messages.last { $0.role == .user }).blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined()
        #expect(sent.contains("Which ending do you prefer?"))
        #expect(!sent.contains("Half a thought"))
        #expect(!sent.contains("I read the timeline first."))
        #expect(service.messages.last { $0.role == .user }?.userPresentation?.choiceRecord?.recordsItsQuestion == true)
    }

    @Test("A brief prose turn shows the Brief as working, and a completed tool never reads finished while it runs")
    func proseTurnWorksOnItsPhase() async throws {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel() }
        let turn = StoryPanelView.proseTurn(command: "Draft the project brief from this direction: A night drive",
            action: "Draft brief", typedText: "A night drive")
        #expect(service.send(controlTurn: turn, taskActivity: .init(title: "Draft brief", phase: "brief")))
        await waitUntil { runtime.sendRequests.count == 1 }
        #expect(service.currentTaskPhase == "brief")
        let work = try #require(editor.phaseWork(for: "brief"))
        #expect(work.canStop)
        #expect(!PhaseWorkspaceContent.resolve(hasResult: false, work: work).acceptsDirection)
        #expect(editor.phaseWork(for: "treatment") == nil)

        let origin = ToolCallOrigin.inAppChat(sessionID: try #require(service.currentSessionId))
        let request = try #require(runtime.sendRequests.first)
        runtime.emit(.toolCall(messageID: "timeline", id: "timeline-call", name: "get_timeline", inputJSON: "{}"), for: request)
        await waitUntil { editor.phaseWork(for: "brief")?.step == "Reading the timeline" }
        let result = await ToolExecutor(editor: editor).execute(name: "get_timeline", args: [:], origin: origin, toolUseID: "timeline-call")
        #expect(!result.isError)
        runtime.emit(.toolResult(id: "timeline-call", content: result.content, isError: result.isError), for: request)
        await waitUntil { editor.phaseWork(for: "brief")?.step == "Planning the next step" }
        #expect(editor.phaseWork(for: "brief")?.step == "Planning the next step")
        #expect(!service.activityEvents.contains { $0.label.localizedCaseInsensitiveContains("finished") })

        editor.stopRunningAgentWork()
        #expect(!service.isStreaming)
        #expect(editor.phaseWork(for: "brief") == nil)
    }

    @Test("A silent agent fails only at the limit, a sign of life clears it, and Continue resumes the same task")
    func silentAgentFailsAtLimit() async throws {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel() }
        #expect(service.send(text: "Write the storyboard", mentions: [], hidden: true,
            taskActivity: .init(title: "Write storyboard", phase: "storyboard")))
        await waitUntil { runtime.sendRequests.count == 1 }
        let start = try #require(service.activityStartedAt)
        service.checkAgentResponds(at: start.addingTimeInterval(590))
        #expect(service.turnFailure == nil)
        #expect(editor.phaseWork(for: "storyboard")?.failure == nil)
        service.checkAgentResponds(at: start.addingTimeInterval(640))
        #expect(service.agentIsUnresponsive)
        #expect(service.turnFailure?.contains("Saved work is kept.") == true)
        #expect(editor.phaseWork(for: "storyboard")?.failure == service.turnFailure)
        #expect(AgentSurfaceState.resolve(.current(editor: editor)).statusOwner == .turnFailure)

        service.recordLifeSign(at: start.addingTimeInterval(641))
        #expect(service.turnFailure == nil)
        service.checkAgentResponds(at: start.addingTimeInterval(690))
        #expect(!service.agentIsUnresponsive)
        // A gap between two checks is a sleeping Mac, not a silent agent.
        service.checkAgentResponds(at: start.addingTimeInterval(9_000))
        #expect(!service.agentIsUnresponsive)
        for second in stride(from: 9_050.0, through: 9_650, by: 50) { service.checkAgentResponds(at: start.addingTimeInterval(second)) }
        #expect(service.agentIsUnresponsive)

        #expect(service.continueInterruptedTurn())
        #expect(service.currentTaskPhase == "storyboard")
        #expect(service.turnFailure == nil)
        await waitUntil { runtime.sendRequests.count == 2 }
        #expect(runtime.sendRequests.count == 2)
    }

    @Test("A silent Codex process is no failure; its end reports itself")
    func silentCodexIsNoFailure() async throws {
        let runtime = FakeRuntimeAdapter(backend: .codexAppServer)
        let service = makeService(backend: .codexAppServer, adapter: runtime)
        defer { service.cancel() }
        #expect(service.send(text: "Run", mentions: [], hidden: true))
        await waitUntil { runtime.sendRequests.count == 1 }
        let start = try #require(service.activityStartedAt)
        for second in stride(from: 50.0, through: 1_500, by: 50) { service.checkAgentResponds(at: start.addingTimeInterval(second)) }
        #expect(service.turnFailure == nil)
        let request = try #require(runtime.sendRequests.first)
        runtime.emit(.error(.init(kind: .transport, message: "Codex quit.")), for: request)
        runtime.emit(.terminal(.failed), for: request)
        runtime.finish(request)
        await waitUntil { !service.isStreaming }
        #expect(service.turnFailure?.hasPrefix("Codex quit.") == true)
    }

    @Test("Continue takes the files of the interrupted request along, also a second time")
    func continueKeepsFiles() async throws {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        defer { service.cancel() }
        let file = AgentMention(displayName: "coat.png", mediaRef: "coat", type: .image)
        #expect(service.send(text: "Match @coat.png", mentions: [file]))
        for turn in 1...2 {
            await waitUntil { runtime.sendRequests.count == turn }
            let request = try #require(runtime.sendRequests.last)
            runtime.emit(.error(.init(kind: .transport, message: "Quit.")), for: request)
            runtime.emit(.terminal(.failed), for: request)
            runtime.finish(request)
            await waitUntil { !service.isStreaming }
            #expect(service.continueInterruptedTurn())
            #expect(service.messages.last?.mentions == [file])
        }
    }

    @Test("A running app tool is no silence of the agent; a merely announced one is", arguments: [true, false])
    func hostToolIsNoSilence(runs: Bool) async throws {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        defer { service.cancel() }
        #expect(service.send(text: "Run", mentions: [], hidden: true))
        await waitUntil { runtime.sendRequests.count == 1 }
        let request = try #require(runtime.sendRequests.first)
        runtime.emit(.toolCall(messageID: "m", id: "call", name: "mcp__nexgen__generate_video", inputJSON: "{}"), for: request)
        await waitUntil { service.activityEvents.contains { $0.callID == "call" } }
        let start = try #require(service.activityStartedAt)
        let run = runs ? service.hostToolStarted(for: service.currentSessionId) : nil
        for second in stride(from: 50.0, through: 1_500, by: 50) { service.checkAgentResponds(at: start.addingTimeInterval(second)) }
        #expect(service.agentIsUnresponsive != runs)
        guard runs else { return }
        service.hostToolEnded(run)
        for second in stride(from: 1_550.0, through: 2_150, by: 50) { service.checkAgentResponds(at: start.addingTimeInterval(second)) }
        #expect(service.agentIsUnresponsive)
    }

    @Test("Partial signals move only the last sign of life, and the answering model is stored with its turn")
    func lifeSignsAndModelRecord() async throws {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        defer { service.cancel() }
        #expect(service.send(text: "First", mentions: []))
        await waitUntil { runtime.sendRequests.count == 1 }
        let request = try #require(runtime.sendRequests.first)
        let messages = service.messages.count
        let events = service.activityEvents
        runtime.emit(.lifeSign, for: request)
        await waitUntil { service.activityLifeSignAt != nil }
        #expect(service.activityLastEventAt == nil)
        #expect(service.messages.count == messages)
        #expect(service.activityEvents == events)

        runtime.emit(.modelReported("claude-opus-5-6"), for: request)
        runtime.emit(.modelReported("claude-opus-5-6"), for: request)
        await waitUntil { service.currentModelRecords.first?.modelIDs.isEmpty == false }
        #expect(service.currentModelRecords.map(\.modelIDs) == [["claude-opus-5-6"]])
        #expect(service.currentModelRecords.first?.inputMessageID == service.messages.first?.id)
        #expect(service.currentModelRecords.first?.seconds == nil)
        service.cancel()
        #expect(service.currentModelRecords.first?.seconds != nil)
    }

    @Test("Continue without an available backend reveals recovery and starts no task")
    func productionContinueRevealsUnavailableBackend() {
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .authenticationRequired })
        let editor = EditorViewModel(agentService: service)
        #expect(!editor.continueProductionPhase("bible"))
        #expect(editor.showsAgentActivity)
        #expect(service.streamError != nil)
        #expect(!service.isStreaming)
        #expect(service.messages.isEmpty)
    }

    @Test("The production Continue action names its phase once in activity")
    func productionContinuationActivityTitle() {
        let runtime = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: runtime)
        let editor = EditorViewModel(agentService: service)
        defer { service.cancel() }
        #expect(editor.continueProductionPhase("bible"))
        #expect(AgentTaskActivityPresentation(task: service.currentTaskActivity).title == "Continue References")
    }

    @Test("both backends receive the same canonical messages and host-owned context")
    func backendNeutralCanonicalTurnAndContext() async throws {
        let language = AgentInterfaceLanguage(identifier: "de-DE", displayName: "German")
        let schema = AgentRuntimeToolSchema(
            name: "host_tool",
            description: "Host-owned tool",
            inputSchema: [
                "type": "object",
                "properties": ["value": ["type": "string"]],
                "required": ["value"],
                "additionalProperties": false,
            ]
        )
        let context = AgentRuntimeHostContext(
            interfaceLanguage: language,
            baseInstructions: "BASE\n\(language.instruction)",
            pack: .init(
                id: "musicvideo",
                version: "3.2.1",
                projectSchema: "7",
                currentPhase: "story"
            ),
            phaseInstructions: "Write the canonical story artifact.",
            toolSchemas: [schema],
            authority: [
                .toolSchemas,
                .toolExecution,
                .structuredDialogs,
                .outputApprovals,
                .gateRefusals,
            ]
        )
        let history = [
            AgentMessage(role: .user, blocks: [.text("Earlier question")]),
            AgentMessage(role: .assistant, blocks: [
                .text("Earlier answer"),
                .toolUse(id: "old-tool", name: "host_tool", inputJSON: #"{"value":"old"}"#),
            ]),
            AgentMessage(role: .user, blocks: [
                .toolResult(
                    toolUseId: "old-tool",
                    content: [.text("Old result")],
                    isError: false
                ),
            ]),
        ]
        var fixtures: [(service: AgentService, adapter: FakeRuntimeAdapter)] = []

        for backend in AgentBackend.allCases {
            let adapter = FakeRuntimeAdapter(backend: backend, toolNames: [schema.name])
            let service = makeService(backend: backend, adapter: adapter, context: context)
            service.messages = history

            #expect(service.send(text: "Continue", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            fixtures.append((service, adapter))
        }

        let claudeRequest = try #require(
            fixtures.first(where: { $0.service.backend == .claudeCode })?.adapter.sendRequests.first
        )
        let anthropicRequest = try #require(
            fixtures.first(where: { $0.service.backend == .anthropicAPI })?.adapter.sendRequests.first
        )
        let codexRequest = try #require(
            fixtures.first(where: { $0.service.backend == .codexAppServer })?.adapter.sendRequests.first
        )
        #expect(claudeRequest.messages == anthropicRequest.messages)
        #expect(claudeRequest.currentMessage == anthropicRequest.currentMessage)
        #expect(codexRequest.messages == anthropicRequest.messages)
        #expect(codexRequest.currentMessage == anthropicRequest.currentMessage)
        #expect(claudeRequest.currentMessage == .init(
            role: .user,
            content: [
                .text("Continue"),
            ]
        ))

        for fixture in fixtures {
            let session = try #require(fixture.adapter.resumeRequests.first)
            #expect(fixture.adapter.startRequests.isEmpty)
            #expect(session.priorMessages.count == history.count + 1)
            #expect(session.hostContext.interfaceLanguage == language)
            #expect(session.hostContext.pack == context.pack)
            #expect(session.hostContext.phaseInstructions == context.phaseInstructions)
            #expect(session.hostContext.systemInstructions == context.systemInstructions)
            #expect(session.hostContext.authority == context.authority)
            #expect(session.hostContext.toolSchemas.map(\.name) == [schema.name])
            #expect(session.hostContext.toolSchemas.map(\.description) == [schema.description])
            #expect(
                canonicalJSON(session.hostContext.toolSchemas[0].inputSchema)
                    == canonicalJSON(schema.inputSchema)
            )

            let turn = try #require(fixture.adapter.sendRequests.first)
            fixture.adapter.emit(.terminal(.completed(.endTurn)), for: turn)
            fixture.adapter.finish(turn)
            await waitUntil { !fixture.service.isStreaming }
        }
    }

    @Test("hidden seeds stay out of the transcript while remaining model-visible")
    func hiddenSeedVisibility() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)

        #expect(service.send(text: "Private kickoff", mentions: [], hidden: true))
        await waitUntil { adapter.sendRequests.count == 1 }

        let turn = try #require(adapter.sendRequests.first)
        #expect(turn.currentMessage == .init(
            role: .user,
            content: [
                .text("Private kickoff"),
            ]
        ))
        #expect(service.messages.first?.hidden == true)
        #expect(AgentTranscriptProjection.turns(
            messages: service.messages,
            isStreaming: service.isStreaming
        ).isEmpty)

        adapter.emit(
            .text(messageID: "answer", value: "Started.", isDelta: true),
            for: turn
        )
        adapter.emit(.terminal(.completed(.endTurn)), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }

        let turns = AgentTranscriptProjection.turns(messages: service.messages, isStreaming: false)
        #expect(turns.count == 1)
        #expect(!turns.flatMap(\.items).contains(where: { item in
            if case .userIntent = item { return true }
            return false
        }))
    }

    @Test("foreign session, foreign turn, and post-terminal events cannot repaint the transcript")
    func staleRuntimeEventsAreFenced() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)

        #expect(service.send(text: "Current turn", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)

        adapter.emit(
            .text(messageID: nil, value: "foreign session", isDelta: true),
            for: turn,
            sessionID: UUID()
        )
        adapter.emit(
            .text(messageID: nil, value: "foreign turn", isDelta: true),
            for: turn,
            turnID: UUID()
        )
        adapter.emit(.text(messageID: nil, value: "fresh", isDelta: true), for: turn)
        adapter.emit(.terminal(.completed(.endTurn)), for: turn)
        adapter.emit(.text(messageID: nil, value: "after terminal", isDelta: true), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }

        #expect(assistantText(in: service.messages) == "fresh")
        #expect(service.messages.count == 2)
        #expect(service.streamError == nil)
    }

    @Test("cancel is routed to the active adapter exactly once")
    func cancellationRoutesExactlyOnce() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)

        #expect(service.send(text: "Keep running", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)

        service.cancel()
        service.cancel()
        await Task.yield()

        #expect(adapter.cancelledSessionIDs == [turn.sessionID])
        #expect(!service.isStreaming)
    }

    @Test("cancelled turn completion cannot clear a replacement turn in the same chat")
    func cancelledTurnCannotFinishReplacementTurn() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)

        #expect(service.send(text: "First turn", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let firstTurn = try #require(adapter.sendRequests.first)
        adapter.emit(
            .text(messageID: "first-answer", value: "Partial", isDelta: true),
            for: firstTurn
        )
        await waitUntil { assistantText(in: service.messages) == "Partial" }

        service.cancel()
        let sessionID = try #require(service.currentSessionId)
        let storedSession = try #require(service.sessions.first { $0.id == sessionID })
        #expect(assistantText(in: storedSession.messages) == "Partial")

        #expect(service.send(text: "Replacement turn", mentions: []))
        await waitUntil { adapter.sendRequests.count == 2 }
        let replacementTurn = adapter.sendRequests[1]
        await Task.yield()
        #expect(service.isStreaming)

        adapter.emit(
            .text(messageID: "replacement-answer", value: "Complete", isDelta: true),
            for: replacementTurn
        )
        adapter.emit(.terminal(.completed(.endTurn)), for: replacementTurn)
        adapter.finish(replacementTurn)
        await waitUntil { !service.isStreaming }

        #expect(assistantText(in: service.messages) == "PartialComplete")
    }

    @Test("a second send cannot replace an in-flight runtime turn")
    func backToBackSendIsRejectedWithoutChangingTranscript() async {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        defer { service.cancel() }

        #expect(service.send(text: "First turn", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        #expect(service.isStreaming)
        let transcript = service.messages

        #expect(!service.send(text: "Second turn", mentions: []))

        #expect(service.messages == transcript)
        #expect(service.messages.filter { $0.role == .user }.count == 1)
        #expect(adapter.sendRequests.count == 1)
    }

    @Test("runtime descriptor keeps host capabilities before startup and after rotation")
    func runtimeDescriptorIsStableWithoutAnActiveAdapter() async throws {
        let toolNames = Set(ToolDefinitions.all.map { $0.name.rawValue })
        let context = AgentRuntimeHostContext.hostOwned(tools: ToolDefinitions.all)

        for backend in AgentBackend.allCases {
            let extensions = configuredProviderExtensions(for: backend)
            let adapter = FakeRuntimeAdapter(
                backend: backend,
                toolNames: toolNames,
                providerExtensions: extensions
            )
            let service = makeService(backend: backend, adapter: adapter, context: context)
            let editor = EditorViewModel()
            service.editor = editor

            assertHostCapabilities(
                service.runtimeDescriptor,
                backend: backend,
                toolNames: toolNames,
                providerExtensions: extensions
            )

            #expect(service.send(text: "Start", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            let session = try #require(adapter.startRequests.first)
            #expect(Set(session.hostContext.toolSchemas.map(\.name)) == toolNames)
            #expect(session.providerExtensions == extensions)

            service.cancel()

            assertHostCapabilities(
                service.runtimeDescriptor,
                backend: backend,
                toolNames: toolNames,
                providerExtensions: extensions
            )
        }
    }

    @Test("normalized runtime events project text, tools, results, usage, session, and terminal state")
    func normalizedEventsProjectIntoServiceState() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI, toolNames: ["inspect_project"])
        let service = makeService(backend: .anthropicAPI, adapter: adapter)

        #expect(service.send(text: "Inspect it", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)

        adapter.emit(.providerSessionStarted("provider-session-42"), for: turn)
        adapter.emit(.text(messageID: "message-1", value: "Plan ", isDelta: false), for: turn)
        adapter.emit(.text(messageID: "message-1", value: "ready", isDelta: true), for: turn)
        adapter.emit(.toolCall(
            messageID: "message-1",
            id: "tool-1",
            name: "inspect_project",
            inputJSON: #"{"scope":"timeline"}"#
        ), for: turn)
        adapter.emit(.toolResult(
            id: "tool-1",
            content: [.text("Timeline ready")],
            isError: false
        ), for: turn)
        adapter.emit(.usage(.init(
            inputTokens: 120,
            cacheCreationInputTokens: 30
        )), for: turn)
        adapter.emit(.usage(.init(
            outputTokens: 45,
            cacheReadInputTokens: 80,
            costUSD: 0.012
        )), for: turn)
        adapter.emit(.terminal(.completed(.toolUse)), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }

        #expect(service.messages.count == 3)
        #expect(service.messages[1].role == .assistant)
        #expect(service.messages[1].blocks == [
            .text("Plan ready"),
            .toolUse(
                id: "tool-1",
                name: "inspect_project",
                inputJSON: #"{"scope":"timeline"}"#
            ),
        ])
        #expect(service.messages[2].role == .user)
        #expect(service.messages[2].blocks == [
            .toolResult(
                toolUseId: "tool-1",
                content: [.text("Timeline ready")],
                isError: false
            ),
        ])
        #expect(service.lastRuntimeUsage == .init(
            inputTokens: 120,
            outputTokens: 45,
            cacheCreationInputTokens: 30,
            cacheReadInputTokens: 80,
            costUSD: 0.012
        ))
        #expect(service.sessions.first?.claudeSessionId == "provider-session-42")
        #expect(service.runtimeDescriptor == adapter.descriptor)
        #expect(!service.isStreaming)
        #expect(service.streamError == nil)
    }

    @Test("API-key chats sum each request's final usage; other runtimes record none")
    func tokenUsageAccumulatesPerRequest() async throws {
        for backend in [AgentBackend.anthropicAPI, .claudeCode] {
            let adapter = FakeRuntimeAdapter(backend: backend)
            let service = makeService(backend: backend, adapter: adapter)

            #expect(service.send(text: "Plan", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            let turn = try #require(adapter.sendRequests.first)
            adapter.emit(.providerRequest(prefixDigest: "first-request"), for: turn)
            adapter.emit(.usage(AgentRuntimeUsage(
                inputTokens: 100, outputTokens: 1, cacheCreationInputTokens: 2_000, cacheReadInputTokens: 0
            )), for: turn)
            adapter.emit(.usage(AgentRuntimeUsage(outputTokens: 40)), for: turn)
            adapter.emit(.toolCall(messageID: nil, id: "tool-1", name: "inspect", inputJSON: "{}"), for: turn)
            adapter.emit(.toolResult(id: "tool-1", content: [.text("ok")], isError: false), for: turn)
            adapter.emit(.providerRequest(prefixDigest: "second-request"), for: turn)
            adapter.emit(.usage(AgentRuntimeUsage(
                inputTokens: 50, outputTokens: 1, cacheCreationInputTokens: 0, cacheReadInputTokens: 2_000
            )), for: turn)
            adapter.emit(.usage(AgentRuntimeUsage(outputTokens: 10)), for: turn)
            adapter.emit(.terminal(.completed(.endTurn)), for: turn)
            adapter.finish(turn)
            await waitUntil { !service.isStreaming }

            let stored = service.sessions.first { $0.id == service.currentSessionId }?.tokenUsage
            guard backend == .anthropicAPI else {
                #expect(stored == nil)
                #expect(service.currentTokenUsage == nil)
                continue
            }
            let usage = try #require(stored)
            #expect(usage.inputTokens == 150)
            #expect(usage.outputTokens == 50)
            #expect(usage.cacheCreationInputTokens == 2_000)
            #expect(usage.cacheReadInputTokens == 2_000)
            #expect(usage.cacheReadShare == 2_000.0 / 4_150.0)
            #expect(service.currentTokenUsage == usage)
        }
    }

    @Test("the Claude subscription runs on Opus, and a changed choice restarts the same chat with the new model")
    func claudeCodeModelReachesTheRuntime() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in adapter },
            runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) },
            modelCatalogDefaults: AnthropicModelFixtures.isolatedDefaults()
        )
        service.loadSessions(from: nil)
        for (index, model) in [ClaudeCodeModel.opus, .opus, .sonnet].enumerated() {
            if model != service.claudeCodeModel { service.selectClaudeCodeModel(model) }
            #expect(service.send(text: "Continue", mentions: []))
            await waitUntil { adapter.sendRequests.count == index + 1 }
            let turn = try #require(adapter.sendRequests.last)
            adapter.emit(.providerSessionStarted("provider-session"), for: turn)
            adapter.emit(.terminal(.completed(.endTurn)), for: turn)
            adapter.finish(turn)
            await waitUntil { !service.isStreaming }
        }
        #expect(adapter.startRequests.map(\.providerModel) == ["opus"])
        #expect(adapter.resumeRequests.map(\.providerModel) == ["sonnet"])
        #expect(adapter.resumeRequests.first?.providerSessionID == "provider-session")
    }

    @Test("an updated or moved Claude Code starts a fresh runtime on the next turn")
    func changedClaudeCodeRebuildsTheRuntime() async throws {
        var adapters: [FakeRuntimeAdapter] = []
        let service = AgentService(
            backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in
                let adapter = FakeRuntimeAdapter(backend: .claudeCode)
                adapters.append(adapter)
                return adapter
            },
            runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) },
            modelCatalogDefaults: AnthropicModelFixtures.isolatedDefaults()
        )
        service.loadSessions(from: nil)
        let bin = URL(fileURLWithPath: "/fixture/bin/claude"), brew = URL(fileURLWithPath: "/fixture/brew/claude")
        let steps = [(bin, "2.1.0", 1), (bin, "2.1.0", 1), (bin, "2.2.0", 2), (brew, "2.2.0", 3)]
        for (index, (executable, version, runtimes)) in steps.enumerated() {
            service.applyClaudeCodeStatus(.init(executableURL: executable, version: version, isAuthenticated: true))
            #expect(service.send(text: "Continue", mentions: []))
            await waitUntil { adapters.reduce(0) { $0 + $1.sendRequests.count } == index + 1 }
            let adapter = try #require(adapters.last)
            let turn = try #require(adapter.sendRequests.last)
            adapter.emit(.terminal(.completed(.endTurn)), for: turn)
            adapter.finish(turn)
            await waitUntil { !service.isStreaming }
            #expect(adapters.count == runtimes)
        }
    }

    @Test("a chat entering tool search freezes the tools it already called, across turns and reloads")
    func toolSearchPinnedToolsAreFrozenPerChat() async throws {
        for legacy in [true, false] {
            let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
            let service = AgentService(
                backend: .anthropicAPI,
                refreshBackendStatusOnInit: false,
                runtimeAdapterFactory: { _ in adapter },
                runtimeReadinessOverride: { nil },
                runtimeHostContextOverride: { .hostOwned(tools: []) },
                modelCatalogDefaults: AnthropicModelFixtures.isolatedDefaults()
            )
            service.loadSessions(from: nil)
            service.selectModel(AnthropicModelFixtures.info(AnthropicModelFixtures.opus55))
            if legacy {
                service.messages = [
                    AgentMessage(role: .user, blocks: [.text("Write the brief")]),
                    AgentMessage(role: .assistant, blocks: [.toolUse(id: "t1", name: "write_brief", inputJSON: "{}")]),
                    AgentMessage(role: .user, blocks: [
                        .toolResult(toolUseId: "t1", content: [.text("ok")], isError: false),
                    ]),
                    AgentMessage(role: .assistant, blocks: [.text("Brief written.")]),
                ]
            }
            let expected: Set<String> = legacy ? ["write_brief"] : []

            #expect(service.send(text: "Next phase", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            let first = try #require(adapter.sendRequests.first)
            #expect(first.toolSearch)
            #expect(first.toolSearchPinnedTools == expected)
            let surfaced = try AnthropicServerToolBlock(json: [
                "type": "tool_search_tool_result", "tool_use_id": "srvtoolu_1",
                "content": [
                    "type": "tool_search_tool_search_result",
                    "tool_references": [["type": "tool_reference", "tool_name": "write_treatment"]],
                ],
            ])
            adapter.emit(.serverTool(messageID: nil, block: surfaced), for: first)
            adapter.emit(.toolCall(messageID: nil, id: "t2", name: "write_treatment", inputJSON: "{}"), for: first)
            adapter.emit(.toolResult(id: "t2", content: [.text("ok")], isError: false), for: first)
            adapter.emit(.terminal(.completed(.endTurn)), for: first)
            adapter.finish(first)
            await waitUntil { !service.isStreaming }

            #expect(service.send(text: "Continue", mentions: []))
            await waitUntil { adapter.sendRequests.count == 2 }
            let second = adapter.sendRequests[1]
            #expect(second.toolSearchPinnedTools == expected)
            adapter.emit(.terminal(.completed(.endTurn)), for: second)
            adapter.finish(second)
            await waitUntil { !service.isStreaming }

            let session = try #require(service.sessions.first { $0.id == service.currentSessionId })
            #expect(session.toolSearchPinnedTools == expected.sorted())
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let restored = try decoder.decode(
                ChatSession.self,
                from: try #require(ChatSessionStore.encodeSession(session))
            )
            #expect(restored.toolSearchPinnedTools == expected.sorted())
        }
    }

    @Test(
        "a host follow-up hands its images to a stateful runtime and to the API replay exactly once",
        arguments: [AgentBackend.anthropicAPI, .claudeCode, .codexAppServer]
    )
    func followUpImagesReachEveryBackend(backend: AgentBackend) async throws {
        let adapter = FakeRuntimeAdapter(backend: backend)
        let service = makeService(backend: backend, adapter: adapter)
        let editor = EditorViewModel()
        service.editor = editor
        let chatSessionID = try #require(service.currentSessionId)
        let image = AgentRuntimeImage(mediaType: "image/png", base64: "aW1hZ2U=")
        let selected = SpendOption(
            modelId: "m1",
            modelName: "Model One",
            target: ResolvedGenerationTarget(
                modelId: "m1",
                provider: .fal,
                endpoint: "m1",
                binding: ProviderBinding(provider: .fal, transport: .api, kind: .generation,
                    providerRef: "m1", billing: .perCall)
            ),
            requiresCatalogAvailability: false
        )
        let suspended = "The spend approval card is open. End this turn and wait for the host result; do not retry this tool call."
        service.messages = [
            AgentMessage(role: .user, blocks: [.text("Make the frame")]),
            AgentMessage(role: .assistant, blocks: [
                .toolUse(id: "image-tool", name: ToolName.generateImage.rawValue, inputJSON: "{}"),
            ]),
            AgentMessage(role: .user, blocks: [
                .toolResult(toolUseId: "image-tool", content: [.text(suspended)], isError: false),
            ]),
        ]
        _ = try service.requestSpendApproval(
            SpendApproval(id: "follow-up-images", recommendedOptionId: selected.id, options: [selected],
                actionLabel: "Generate image"),
            origin: .inAppChat(sessionID: chatSessionID),
            editor: editor,
            execute: { _, _ in
                ToolResult(
                    content: [.text("Generation completed."), .image(base64: image.base64, mediaType: image.mediaType)],
                    isError: false
                )
            }
        )
        await service.approveSpend(selected)
        await waitUntil { adapter.sendRequests.count == 1 }

        let request = try #require(adapter.sendRequests.first)
        var imagesInHistory = 0
        for content in request.messages.flatMap(\.content) {
            switch content {
            case .image(let item) where item == image:
                imagesInHistory += 1
            case .toolResult(_, let blocks, _):
                for case .image(let base64, _) in blocks where base64 == image.base64 { imagesInHistory += 1 }
            default:
                break
            }
        }
        if backend == .anthropicAPI {
            #expect(!request.currentMessage.content.contains(.image(image)))
            #expect(imagesInHistory == 1)
        } else {
            #expect(request.currentMessage.content.contains(.image(image)))
        }
        adapter.emit(.terminal(.completed(.endTurn)), for: request)
        adapter.finish(request)
        await waitUntil { !service.isStreaming }
    }

    @Test("the request digest binds the assistant turn it produced, once")
    func requestDigestStampsAssistantTurn() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)
        let thinking = try AnthropicThinkingBlock(json: ["type": "thinking", "thinking": "", "signature": "s=="])

        #expect(service.send(text: "Plan", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        adapter.emit(.providerRequest(prefixDigest: "first-request"), for: turn)
        adapter.emit(.thinking(messageID: nil, block: thinking), for: turn)
        adapter.emit(.toolCall(messageID: nil, id: "tool-1", name: "inspect", inputJSON: "{}"), for: turn)
        adapter.emit(.toolResult(id: "tool-1", content: [.text("ok")], isError: false), for: turn)
        adapter.emit(.providerRequest(prefixDigest: "second-request"), for: turn)
        adapter.emit(.text(messageID: nil, value: "Done.", isDelta: true), for: turn)
        adapter.emit(.terminal(.completed(.endTurn)), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }

        let assistants = service.messages.filter { $0.role == .assistant }
        #expect(assistants.map(\.providerPrefixDigest) == ["first-request", "second-request"])
        let saved = try JSONDecoder().decode(
            AgentMessage.self,
            from: JSONEncoder().encode(try #require(assistants.first))
        )
        #expect(saved.providerPrefixDigest == "first-request")
    }

    @Test("a refusal stop reason is surfaced instead of ending silently")
    func refusalIsSurfaced() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)

        #expect(service.send(text: "Start", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        adapter.emit(.text(messageID: nil, value: "Partial", isDelta: true), for: turn)
        adapter.emit(.terminal(.completed(.refusal)), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }

        #expect(service.streamError?.errorDescription == AgentService.refusalMessage)
        #expect(service.messages.last?.isIncompleteAPIResponse == true)
    }

    @Test("Anthropic API authentication failures preserve the API error")
    func anthropicAuthenticationFailureIsNotRelabeledAsClaudeCode() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)

        #expect(service.send(text: "Start", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        adapter.emit(.error(.init(
            kind: .authenticationRequired,
            message: "Anthropic API rejected the configured key."
        )), for: turn)
        adapter.emit(.terminal(.failed), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }

        #expect(service.streamError?.errorDescription == "Anthropic API rejected the configured key.")
    }

    @Test("writer host state preserves one tool result and rich follow-up on both backends")
    func writerHostStateKeepsCanonicalHistory() async throws {
        for backend in AgentBackend.allCases {
            let cleanup = FileManager.default.temporaryDirectory
                .appendingPathComponent("runtime-host-state-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: cleanup) }
            let adapter = FakeRuntimeAdapter(
                backend: backend,
                toolNames: Set(ToolDefinitions.all.map { $0.name.rawValue })
            )
            let service = makeService(
                backend: backend,
                adapter: adapter,
                context: .hostOwned(tools: ToolDefinitions.all)
            )
            let editor = EditorViewModel(agentService: service)
            defer { editor.releaseWorkingCopy() }
            let dataRoot = try editor.openCoreBrief(at: cleanup.appendingPathComponent("project"))
            let writerArgs: [String: Any] = [
                "project_dir": dataRoot.path,
                "mission": "single_release",
                "target_platform": "YouTube",
                "aspect_ratio": "16:9",
                "project_mode": "section",
                "concept_type": "narrative",
                "visual_medium": "live_action_realistic",
                "figures": "artist_only",
                "lyrics_integration": "literal",
            ]
            let writerJSON = String(decoding: try JSONSerialization.data(
                withJSONObject: writerArgs,
                options: [.sortedKeys]
            ), as: UTF8.self)

            #expect(service.send(text: "Write the brief.", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            let turn = try #require(adapter.sendRequests.first)
            if backend != .claudeCode {
                adapter.emit(.toolCall(
                    messageID: "writer-message",
                    id: "writer",
                    name: "write_brief",
                    inputJSON: writerJSON
                ), for: turn)
                await waitUntil {
                    service.messages.contains { message in
                        message.blocks.contains {
                            if case .toolUse(let id, _, _) = $0 { return id == "writer" }
                            return false
                        }
                    }
                }
            }
            let session = try #require(
                adapter.startRequests.first ?? adapter.resumeRequests.first
            )
            let writerResult: ToolResult
            if backend == .claudeCode {
                writerResult = await ToolExecutor(editor: editor).execute(
                    name: "write_brief",
                    args: writerArgs,
                    origin: .embeddedRuntime(
                        chatSessionID: turn.sessionID,
                        runtimeGenerationID: session.runtimeGenerationID
                    )
                )
            } else {
                writerResult = await session.executeTool(
                    "writer",
                    "write_brief",
                    writerJSON
                )
            }
            #expect(!writerResult.isError)
            if backend == .claudeCode {
                adapter.emit(.toolCall(
                    messageID: "writer-message",
                    id: "writer",
                    name: "write_brief",
                    inputJSON: writerJSON
                ), for: turn)
                await waitUntil {
                    service.messages.flatMap(\.hostStateRecords).contains {
                        $0.state == .persisted
                    }
                }
            }
            adapter.emit(.toolResult(
                id: "writer",
                content: writerResult.content,
                isError: writerResult.isError
            ), for: turn)
            adapter.emit(.text(
                messageID: "final-message",
                value: "The brief keeps the performance central.",
                isDelta: false
            ), for: turn)
            let richJSON = #"{"version":"1","blocks":[{"type":"text","body":"Review the performance direction."}]}"#
            adapter.emit(.toolCall(
                messageID: "final-message",
                id: "rich",
                name: ToolName.showBlocks.rawValue,
                inputJSON: richJSON
            ), for: turn)
            let richResult = await session.executeTool(
                "rich",
                ToolName.showBlocks.rawValue,
                richJSON
            )
            #expect(!richResult.isError)
            adapter.emit(.toolResult(
                id: "rich",
                content: richResult.content,
                isError: richResult.isError
            ), for: turn)
            adapter.emit(.terminal(.completed(.endTurn)), for: turn)
            adapter.finish(turn)
            await waitUntil { !service.isStreaming }

            #expect(service.messages.flatMap(\.hostStateRecords).map(\.state) == [.persisted])
            let hostMessage = try #require(service.messages.first {
                !$0.hostStateRecords.isEmpty
            })
            if backend == .claudeCode {
                #expect(hostMessage.role == .user)
                #expect(hostMessage.id == service.messages.first?.id)
                #expect(hostMessage.hostStateRecords.first?.toolUseID == nil)
            } else {
                #expect(hostMessage.role == .assistant)
                #expect(hostMessage.hostStateRecords.first?.toolUseID == "writer")
            }
            #expect(!service.messages.contains { $0.role == .user && $0.blocks.isEmpty })
            let projected = AgentTranscriptProjection.turns(
                messages: service.messages,
                isStreaming: false
            ).flatMap(\.items)
            let assistant = try #require(projected.compactMap { item -> AgentMessage? in
                guard case .assistantResult(let message) = item else { return nil }
                return message
            }.first)
            #expect(assistant.blocks.contains(.text("The brief keeps the performance central.")))
            #expect(assistant.blocks.contains {
                if case .toolUse(let id, let name, _) = $0 {
                    return id == "rich" && name == ToolName.showBlocks.rawValue
                }
                return false
            })

            #expect(service.send(text: "Continue.", mentions: []))
            await waitUntil { adapter.sendRequests.count == 2 }
            let followUp = adapter.sendRequests[1]
            let writerResults = followUp.messages.flatMap(\.content).compactMap {
                content -> AgentRuntimeContent? in
                guard case .toolResult(let id, _, _) = content, id == "writer" else {
                    return nil
                }
                return content
            }
            #expect(writerResults.count == 1)
            #expect(!followUp.messages.flatMap(\.content).contains { content in
                guard case .toolResult(_, let blocks, _) = content else { return false }
                return blocks.contains(.text("Cancelled"))
            })
            adapter.emit(.terminal(.completed(.endTurn)), for: followUp)
            adapter.finish(followUp)
            await waitUntil { !service.isStreaming }
            withExtendedLifetime(editor) {}
        }
    }

    @Test("legacy empty host records do not orphan completed tool calls")
    func legacyHostRecordDoesNotCreateCancelledResult() async throws {
        for backend in AgentBackend.allCases {
            let adapter = FakeRuntimeAdapter(backend: backend)
            let service = makeService(backend: backend, adapter: adapter)
            let legacyState = AgentHostStateRecord(
                state: .persisted,
                phase: "brief",
                toolName: "write_brief",
                action: .reviewForApproval,
                artifactPath: PipelineLayout.briefFile,
                byteComparison: .changed,
                previousSHA256: nil,
                currentSHA256: String(repeating: "a", count: 64)
            )
            service.messages = [
                AgentMessage(role: .user, blocks: [.text("Earlier")]),
                AgentMessage(role: .assistant, blocks: [
                    .toolUse(id: "legacy-writer", name: "write_brief", inputJSON: "{}"),
                ]),
                AgentMessage(
                    role: .user,
                    blocks: [],
                    userPresentation: .init(
                        choiceRecord: nil,
                        typedText: nil,
                        hostStateRecord: legacyState
                    )
                ),
                AgentMessage(role: .user, blocks: [
                    .toolResult(
                        toolUseId: "legacy-writer",
                        content: [.text("written")],
                        isError: false
                    ),
                ]),
            ]

            #expect(service.send(text: "Resume.", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            let request = try #require(adapter.sendRequests.first)
            let results = request.messages.flatMap(\.content).filter {
                if case .toolResult(let id, _, _) = $0 { return id == "legacy-writer" }
                return false
            }
            #expect(results.count == 1)
            #expect(!results.contains { content in
                guard case .toolResult(_, let blocks, _) = content else { return false }
                return blocks.contains(.text("Cancelled"))
            })
            adapter.emit(.terminal(.completed(.endTurn)), for: request)
            adapter.finish(request)
            await waitUntil { !service.isStreaming }
        }
    }

    @Test("an MCP-first writer in a resumed legacy chat stays on its new turn")
    func legacyWriterCannotCaptureAnMCPFirstHostState() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        let legacyAssistant = AgentMessage(role: .assistant, blocks: [
            .toolUse(id: "legacy-writer", name: "write_brief", inputJSON: "{}"),
        ])
        service.messages = [
            AgentMessage(role: .user, blocks: [.text("Earlier turn")]),
            legacyAssistant,
            AgentMessage(role: .user, blocks: [
                .toolResult(
                    toolUseId: "legacy-writer",
                    content: [.text("legacy result")],
                    isError: false
                ),
            ]),
        ]

        #expect(service.send(text: "Write the new brief.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let runtime = try #require(adapter.resumeRequests.first)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: turn.sessionID,
            runtimeGenerationID: runtime.runtimeGenerationID
        )
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        let record = hostRecord(state: .persisted, suffix: "new")

        service.recordHostState(
            record,
            origin: origin,
            turnReference: reference
        )
        adapter.emit(.toolCall(
            messageID: "new-writer-message",
            id: "new-writer",
            name: "write_brief",
            inputJSON: "{}"
        ), for: turn)
        await waitUntil {
            service.messages.contains { message in
                message.blocks.contains {
                    if case .toolUse(let id, _, _) = $0 { return id == "new-writer" }
                    return false
                }
            }
        }

        let old = try #require(service.messages.first { $0.id == legacyAssistant.id })
        #expect(old.hostStateRecords.isEmpty)
        let owner = try #require(service.messages.first { $0.id == reference.inputMessageID })
        #expect(owner.role == .user)
        #expect(owner.hostStateRecords == [record])
        #expect(owner.hostStateRecords.first?.toolUseID == nil)

        adapter.emit(.terminal(.completed(.endTurn)), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }
    }

    @Test("an API host event keeps its real id inside the owning turn")
    func apiHostStateCannotCaptureAReusedLegacyToolID() async throws {
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)
        let legacyAssistant = AgentMessage(role: .assistant, blocks: [
            .toolUse(id: "reused", name: "write_brief", inputJSON: "{}"),
        ])
        service.messages = [
            AgentMessage(role: .user, blocks: [.text("Earlier turn")]),
            legacyAssistant,
            AgentMessage(role: .user, blocks: [
                .toolResult(
                    toolUseId: "reused",
                    content: [.text("legacy result")],
                    isError: false
                ),
            ]),
        ]

        #expect(service.send(text: "Write again.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let origin = ToolCallOrigin.inAppChat(sessionID: turn.sessionID)
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        let record = hostRecord(state: .persisted, suffix: "api")
        service.recordHostState(
            record,
            origin: origin,
            toolUseID: "reused",
            turnReference: reference
        )
        adapter.emit(.toolCall(
            messageID: "current-writer",
            id: "reused",
            name: "write_brief",
            inputJSON: "{}"
        ), for: turn)

        let old = try #require(service.messages.first { $0.id == legacyAssistant.id })
        let owner = try #require(service.messages.first {
            $0.id == reference.inputMessageID
        })
        #expect(old.hostStateRecords.isEmpty)
        #expect(owner.hostStateRecords.map(\.id) == [record.id])
        #expect(owner.hostStateRecords.first?.toolUseID == "reused")

        adapter.emit(.terminal(.completed(.endTurn)), for: turn)
        adapter.finish(turn)
        await waitUntil { !service.isStreaming }
    }

    @Test("same-name calls keep real API ids while MCP records claim no id")
    func reorderedSameNameHostEventsKeepProvenIdentity() async throws {
        for backend in AgentBackend.allCases {
            let adapter = FakeRuntimeAdapter(backend: backend)
            let service = makeService(backend: backend, adapter: adapter)
            #expect(service.send(text: "Write twice.", mentions: []))
            await waitUntil { adapter.sendRequests.count == 1 }
            let turn = try #require(adapter.sendRequests.first)
            adapter.emit(.toolCall(
                messageID: "writers",
                id: "first",
                name: "write_brief",
                inputJSON: "{}"
            ), for: turn)
            adapter.emit(.toolCall(
                messageID: "writers",
                id: "second",
                name: "write_brief",
                inputJSON: "{}"
            ), for: turn)
            await waitUntil {
                service.messages.flatMap(\.blocks).filter {
                    if case .toolUse = $0 { return true }
                    return false
                }.count == 2
            }
            let first = hostRecord(state: .writeRejected, suffix: "first")
            let second = hostRecord(state: .persisted, suffix: "second")

            if backend != .claudeCode {
                let origin = ToolCallOrigin.inAppChat(sessionID: turn.sessionID)
                service.recordHostState(second, origin: origin, toolUseID: "second")
                service.recordHostState(first, origin: origin, toolUseID: "first")

                let records = service.messages
                    .filter { $0.role == .assistant }
                    .flatMap(\.hostStateRecords)
                #expect(Dictionary(uniqueKeysWithValues: records.compactMap {
                    record in record.toolUseID.map { ($0, record.id) }
                }) == ["first": first.id, "second": second.id])
            } else {
                let runtime = try #require(
                    adapter.startRequests.first ?? adapter.resumeRequests.first
                )
                let origin = ToolCallOrigin.embeddedRuntime(
                    chatSessionID: turn.sessionID,
                    runtimeGenerationID: runtime.runtimeGenerationID
                )
                let reference = try #require(
                    service.captureHostTurnReference(origin: origin)
                )
                service.recordHostState(
                    second,
                    origin: origin,
                    turnReference: reference
                )
                service.recordHostState(
                    first,
                    origin: origin,
                    turnReference: reference
                )

                let owner = try #require(service.messages.first {
                    $0.id == reference.inputMessageID
                })
                #expect(owner.hostStateRecords.map(\.id) == [second.id, first.id])
                #expect(owner.hostStateRecords.allSatisfy { $0.toolUseID == nil })
                #expect(service.messages.filter { $0.role == .assistant }
                    .flatMap(\.hostStateRecords).isEmpty)
            }

            adapter.emit(.terminal(.completed(.endTurn)), for: turn)
            adapter.finish(turn)
            await waitUntil { !service.isStreaming }
        }
    }

    @Test("late MCP completion after cancel remains on the cancelled turn")
    func cancelLateCompletionAndResendStaySeparated() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        #expect(service.send(text: "Original request", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let originalTurn = try #require(adapter.sendRequests.first)
        let originalRuntime = try #require(adapter.startRequests.first)
        let originalOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: originalTurn.sessionID,
            runtimeGenerationID: originalRuntime.runtimeGenerationID
        )
        let originalReference = try #require(
            service.captureHostTurnReference(origin: originalOrigin)
        )

        service.cancel()
        let completed = hostRecord(state: .persisted, suffix: "late")
        service.recordHostState(
            completed,
            origin: originalOrigin,
            turnReference: originalReference
        )

        #expect(service.send(text: "Resend request", mentions: []))
        await waitUntil { adapter.sendRequests.count == 2 }
        let resendTurn = adapter.sendRequests[1]
        let resendRuntime = try #require(adapter.resumeRequests.last)
        let resendOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: resendTurn.sessionID,
            runtimeGenerationID: resendRuntime.runtimeGenerationID
        )
        let resendReference = try #require(
            service.captureHostTurnReference(origin: resendOrigin)
        )
        let rejected = hostRecord(state: .writeRejected, suffix: "resend")
        service.recordHostState(
            rejected,
            origin: resendOrigin,
            turnReference: resendReference
        )
        adapter.emit(.toolCall(
            messageID: "resend-writer-message",
            id: "resend-writer",
            name: "write_brief",
            inputJSON: "{}"
        ), for: resendTurn)

        let originalOwner = try #require(service.messages.first {
            $0.id == originalReference.inputMessageID
        })
        let resendOwner = try #require(service.messages.first {
            $0.id == resendReference.inputMessageID
        })
        #expect(originalOwner.hostStateRecords.map(\.id) == [completed.id])
        #expect(resendOwner.hostStateRecords.map(\.id) == [rejected.id])
        #expect(originalOwner.hostStateRecords.first?.toolUseID == nil)
        #expect(resendOwner.hostStateRecords.first?.toolUseID == nil)
        #expect(originalReference.runtimeGenerationID != resendReference.runtimeGenerationID)
        #expect(originalReference.logicalTurnID != resendReference.logicalTurnID)

        adapter.emit(.terminal(.completed(.endTurn)), for: resendTurn)
        adapter.finish(resendTurn)
        await waitUntil { !service.isStreaming }
    }

    @Test("host turn references cannot cross chat or project generations")
    func hostTurnReferenceRespectsSessionAndProjectBoundaries() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        #expect(service.send(text: "Project-scoped request", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let runtime = try #require(adapter.startRequests.first)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: turn.sessionID,
            runtimeGenerationID: runtime.runtimeGenerationID
        )
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        let wrongSessionOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: UUID(),
            runtimeGenerationID: runtime.runtimeGenerationID
        )
        #expect(service.captureHostTurnReference(origin: wrongSessionOrigin) == nil)

        service.loadSessions(from: nil)
        service.recordHostState(
            hostRecord(state: .persisted, suffix: "stale-project"),
            origin: origin,
            turnReference: reference
        )

        #expect(service.messages.flatMap(\.hostStateRecords).isEmpty)
        #expect(service.sessions.flatMap(\.messages)
            .flatMap(\.hostStateRecords).isEmpty)
    }

    @Test("cancel closes fresh host attribution without discarding captured completions")
    func cancellationInvalidatesNewHostTurnCaptures() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        #expect(service.send(text: "Project-scoped request", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let runtime = try #require(adapter.startRequests.first)
        let origin = ToolCallOrigin.embeddedRuntime(chatSessionID: turn.sessionID, runtimeGenerationID: runtime.runtimeGenerationID)
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        service.cancel()
        #expect(service.captureHostTurnReference(origin: origin) == nil)
        let record = hostRecord(state: .persisted, suffix: "completed-before-cancel")
        service.recordHostState(record, origin: origin, turnReference: reference)
        #expect(service.messages.flatMap(\.hostStateRecords).contains { $0.id == record.id })
    }

    @Test("a reloaded embedded draft rejects its old project-generation completion")
    func reloadedEmbeddedDraftRejectsStaleCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ngv-host-state-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        #expect(service.send(text: "Write the brief.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let runtime = try #require(adapter.startRequests.first)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: turn.sessionID,
            runtimeGenerationID: runtime.runtimeGenerationID
        )
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        let draft = hostRecord(state: .draft, suffix: "draft")
        service.recordHostState(draft, origin: origin, turnReference: reference)
        let stored = try #require(service.sessions.first { $0.id == turn.sessionID })
        try persistSession(stored, at: root)

        service.loadSessions(from: root)
        let before = try #require(service.sessions.first {
            $0.id == turn.sessionID
        }).messages
        var changeNotifications = 0
        service.onSessionsChanged = { changeNotifications += 1 }
        service.recordHostState(
            hostRecord(state: .persisted, suffix: "late", id: draft.id),
            origin: origin,
            turnReference: reference
        )

        let after = try #require(service.sessions.first {
            $0.id == turn.sessionID
        }).messages
        #expect(after == before)
        #expect(changeNotifications == 0)
    }

    @Test("a reloaded API tool use rejects its old project-generation completion")
    func reloadedAPIToolUseRejectsStaleCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ngv-host-state-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let adapter = FakeRuntimeAdapter(backend: .anthropicAPI)
        let service = makeService(backend: .anthropicAPI, adapter: adapter)
        #expect(service.send(text: "Write the brief.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let origin = ToolCallOrigin.inAppChat(sessionID: turn.sessionID)
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        adapter.emit(.toolCall(
            messageID: "writer-message",
            id: "real-writer-id",
            name: "write_brief",
            inputJSON: "{}"
        ), for: turn)
        await waitUntil {
            service.messages.flatMap(\.blocks).contains {
                if case .toolUse(let id, _, _) = $0 { return id == "real-writer-id" }
                return false
            }
        }
        try persistSession(
            ChatSession(id: turn.sessionID, messages: service.messages),
            at: root
        )

        service.loadSessions(from: root)
        let before = try #require(service.sessions.first {
            $0.id == turn.sessionID
        }).messages
        var changeNotifications = 0
        service.onSessionsChanged = { changeNotifications += 1 }
        service.recordHostState(
            hostRecord(state: .persisted, suffix: "late-api"),
            origin: origin,
            toolUseID: "real-writer-id",
            turnReference: reference
        )

        let after = try #require(service.sessions.first {
            $0.id == turn.sessionID
        }).messages
        #expect(after == before)
        #expect(changeNotifications == 0)
    }

    @Test("an exact host record id remains inside its referenced turn")
    func exactHostRecordIDIsTurnScoped() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        #expect(service.send(text: "First write.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let firstTurn = try #require(adapter.sendRequests.first)
        let firstRuntime = try #require(adapter.startRequests.first)
        let firstOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: firstTurn.sessionID,
            runtimeGenerationID: firstRuntime.runtimeGenerationID
        )
        let firstReference = try #require(
            service.captureHostTurnReference(origin: firstOrigin)
        )
        let first = hostRecord(state: .persisted, suffix: "first")
        service.recordHostState(first, origin: firstOrigin, turnReference: firstReference)
        adapter.emit(.terminal(.completed(.endTurn)), for: firstTurn)
        adapter.finish(firstTurn)
        await waitUntil { !service.isStreaming }

        #expect(service.send(text: "Second write.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 2 }
        let secondTurn = adapter.sendRequests[1]
        let secondOrigin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: secondTurn.sessionID,
            runtimeGenerationID: firstRuntime.runtimeGenerationID
        )
        let secondReference = try #require(
            service.captureHostTurnReference(origin: secondOrigin)
        )
        let second = hostRecord(
            state: .writeRejected,
            suffix: "second",
            id: first.id
        )
        service.recordHostState(second, origin: secondOrigin, turnReference: secondReference)

        let firstOwner = try #require(service.messages.first {
            $0.id == firstReference.inputMessageID
        })
        let secondOwner = try #require(service.messages.first {
            $0.id == secondReference.inputMessageID
        })
        #expect(firstOwner.hostStateRecords == [first])
        #expect(secondOwner.hostStateRecords == [second])

        adapter.emit(.terminal(.completed(.endTurn)), for: secondTurn)
        adapter.finish(secondTurn)
        await waitUntil { !service.isStreaming }
    }

    @Test("same-project session switching preserves a late completion on its owner")
    func sessionSwitchKeepsLateCompletionOnOwningTurn() async throws {
        let adapter = FakeRuntimeAdapter(backend: .claudeCode)
        let service = makeService(backend: .claudeCode, adapter: adapter)
        #expect(service.send(text: "Write before switching.", mentions: []))
        await waitUntil { adapter.sendRequests.count == 1 }
        let turn = try #require(adapter.sendRequests.first)
        let runtime = try #require(adapter.startRequests.first)
        let origin = ToolCallOrigin.embeddedRuntime(
            chatSessionID: turn.sessionID,
            runtimeGenerationID: runtime.runtimeGenerationID
        )
        let reference = try #require(service.captureHostTurnReference(origin: origin))
        let draft = hostRecord(state: .draft, suffix: "draft")
        service.recordHostState(draft, origin: origin, turnReference: reference)

        service.newChat()
        let newSessionID = try #require(service.currentSessionId)
        service.recordHostState(
            hostRecord(state: .persisted, suffix: "late", id: draft.id),
            origin: origin,
            turnReference: reference
        )

        #expect(service.currentSessionId == newSessionID)
        #expect(service.messages.isEmpty)
        let oldSession = try #require(service.sessions.first { $0.id == turn.sessionID })
        #expect(oldSession.messages.flatMap(\.hostStateRecords).map(\.state) == [.persisted])
    }

    @Test("fresh projection sees only the final same-record service state")
    func projectionUsesFinalServiceRecordState() throws {
        func projectedStates(_ service: AgentService) -> [AgentHostStateRecord.State] {
            AgentTranscriptProjection.turns(
                messages: service.messages,
                isStreaming: false
            ).flatMap(\.items).compactMap { item in
                guard case .hostState(let state) = item else { return nil }
                return state.record.state
            }
        }

        let persistedService = AgentService(refreshBackendStatusOnInit: false)
        persistedService.loadSessions(from: nil)
        let persistedSessionID = try #require(persistedService.currentSessionId)
        persistedService.messages = [
            AgentMessage(role: .user, blocks: [.text("Write twice.")]),
            AgentMessage(role: .assistant, blocks: [
                .toolUse(id: "repair", name: "write_brief", inputJSON: "{}"),
                .toolUse(id: "retry", name: "write_brief", inputJSON: "{}"),
            ]),
        ]
        persistedService.recordHostState(
            hostRecord(state: .persistedPhaseRecordFailed, suffix: "repair"),
            origin: .inAppChat(sessionID: persistedSessionID),
            toolUseID: "repair"
        )
        #expect(projectedStates(persistedService) == [.persistedPhaseRecordFailed])
        let retryDraft = hostRecord(state: .draft, suffix: "retry")
        persistedService.recordHostState(
            retryDraft,
            origin: .inAppChat(sessionID: persistedSessionID),
            toolUseID: "retry"
        )
        #expect(projectedStates(persistedService) == [.persistedPhaseRecordFailed, .draft])
        persistedService.recordHostState(
            hostRecord(state: .persisted, suffix: "retry", id: retryDraft.id),
            origin: .inAppChat(sessionID: persistedSessionID),
            toolUseID: "retry"
        )
        #expect(projectedStates(persistedService) == [.persisted])

        let uncertainService = AgentService(refreshBackendStatusOnInit: false)
        uncertainService.loadSessions(from: nil)
        let uncertainSessionID = try #require(uncertainService.currentSessionId)
        uncertainService.messages = [
            AgentMessage(role: .user, blocks: [.text("Check then retry.")]),
            AgentMessage(role: .assistant, blocks: [
                .toolUse(id: "checked", name: "write_brief", inputJSON: "{}"),
                .toolUse(id: "uncertain", name: "write_brief", inputJSON: "{}"),
            ]),
        ]
        uncertainService.recordHostState(
            hostRecord(state: .checked, suffix: "checked"),
            origin: .inAppChat(sessionID: uncertainSessionID),
            toolUseID: "checked"
        )
        #expect(projectedStates(uncertainService) == [.checked])
        let uncertainDraft = hostRecord(state: .draft, suffix: "uncertain")
        uncertainService.recordHostState(
            uncertainDraft,
            origin: .inAppChat(sessionID: uncertainSessionID),
            toolUseID: "uncertain"
        )
        #expect(projectedStates(uncertainService) == [.checked, .draft])
        uncertainService.recordHostState(
            hostRecord(
                state: .writeOutcomeUnavailable,
                suffix: "uncertain",
                id: uncertainDraft.id
            ),
            origin: .inAppChat(sessionID: uncertainSessionID),
            toolUseID: "uncertain"
        )
        #expect(projectedStates(uncertainService) == [.writeOutcomeUnavailable])
    }

    private func hostRecord(
        state: AgentHostStateRecord.State,
        suffix: String,
        id: UUID = UUID()
    ) -> AgentHostStateRecord {
        AgentHostStateRecord(
            id: id,
            state: state,
            phase: "brief",
            toolName: "write_brief",
            action: state == .persisted ? .reviewForApproval : .agentCorrection,
            artifactPath: PipelineLayout.briefFile,
            byteComparison: state == .persisted ? .changed : .unchanged,
            previousSHA256: String(repeating: "a", count: 64),
            currentSHA256: String(repeating: suffix == "second" ? "c" : "b", count: 64)
        )
    }

    private func persistSession(_ session: ChatSession, at root: URL) throws {
        let chat = root.appendingPathComponent(ChatSessionStore.dirName, isDirectory: true)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        let data = try #require(ChatSessionStore.encodeSession(session))
        try data.write(
            to: chat.appendingPathComponent("\(session.id.uuidString).json"),
            options: .atomic
        )
    }

    private func makeService(
        backend: AgentBackend,
        adapter: FakeRuntimeAdapter,
        context: AgentRuntimeHostContext = .hostOwned(tools: [])
    ) -> AgentService {
        let service = AgentService(
            backend: backend,
            refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { requestedBackend in
                #expect(requestedBackend == backend)
                return adapter
            },
            runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { context }
        )
        service.loadSessions(from: nil)
        return service
    }

    private func assertHostCapabilities(
        _ descriptor: AgentRuntimeDescriptor,
        backend: AgentBackend,
        toolNames: Set<String>,
        providerExtensions: Set<String>
    ) {
        #expect(descriptor.identity == backend.runtimeIdentity)
        #expect(descriptor.capabilities.toolNames == toolNames)
        #expect(descriptor.capabilities.providerExtensions == providerExtensions)
        #expect(descriptor.capabilities.supports(.executeHostTools))
        #expect(descriptor.capabilities.supports(.structuredDialogs))
        #expect(descriptor.capabilities.supports(.approvalSuspension))

        switch backend {
        case .anthropicAPI:
            #expect(descriptor.toolExecutionTransport == .hostRoundTrip)
            #expect(descriptor.capabilities.supports(.resumeFromTranscript))
            #expect(descriptor.capabilities.supports(.reportTokenUsage))
            #expect(!descriptor.capabilities.supports(.resumeNativeSession))
            #expect(!descriptor.capabilities.supports(.externalClaudeCodePlugins))
        case .claudeCode:
            #expect(descriptor.toolExecutionTransport == .providerManagedMCP)
            #expect(descriptor.capabilities.supports(.resumeNativeSession))
            #expect(descriptor.capabilities.supports(.reportCostUsage))
            #expect(descriptor.capabilities.supports(.readProjectFiles))
            #expect(
                descriptor.capabilities.supports(.externalClaudeCodePlugins)
                    == !providerExtensions.isEmpty
            )
            #expect(!descriptor.capabilities.supports(.resumeFromTranscript))
        case .codexAppServer:
            #expect(descriptor.toolExecutionTransport == .hostRoundTrip)
            #expect(!descriptor.capabilities.supports(.resumeNativeSession))
            #expect(descriptor.capabilities.supports(.resumeFromTranscript))
            #expect(descriptor.capabilities.supports(.reportTokenUsage))
            #expect(!descriptor.capabilities.supports(.reportCostUsage))
            #expect(!descriptor.capabilities.supports(.readProjectFiles))
            #expect(!descriptor.capabilities.supports(.externalClaudeCodePlugins))
        }
    }

    private func configuredProviderExtensions(for backend: AgentBackend) -> Set<String> {
        guard backend == .claudeCode else { return [] }
        var extensions = Set(
            ClaudeCodeRuntime.externalMcpServers().keys.map { "mcp:\($0)" }
        )
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "claudeRuntimePluginDir"),
           !path.isEmpty {
            extensions.insert(
                "claude-code-plugin:\(URL(fileURLWithPath: path).lastPathComponent)"
            )
        }
        #endif
        return extensions
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<1_000 {
            if predicate() { return }
            await Task.yield()
        }
        Issue.record("Timed out waiting for AgentService runtime state")
    }
}

@MainActor
private final class FakeRuntimeAdapter: AgentRuntimeAdapter {
    let descriptor: AgentRuntimeDescriptor
    private(set) var state: AgentRuntimeState = .idle
    private(set) var startRequests: [AgentRuntimeSessionRequest] = []
    private(set) var resumeRequests: [AgentRuntimeSessionRequest] = []
    private(set) var sendRequests: [AgentRuntimeTurnRequest] = []
    private(set) var cancelledSessionIDs: [UUID] = []
    private(set) var endedSessionIDs: [UUID] = []

    private var continuations: [UUID: AsyncStream<AgentRuntimeEventEnvelope>.Continuation] = [:]
    private var activeTurnID: UUID?

    init(
        backend: AgentBackend,
        toolNames: Set<String> = [],
        providerExtensions: Set<String> = []
    ) {
        descriptor = backend.runtimeDescriptor(
            toolNames: toolNames,
            providerExtensions: providerExtensions
        )
    }

    func start(_ request: AgentRuntimeSessionRequest) throws {
        startRequests.append(request)
        state = .ready(sessionID: request.sessionID)
    }

    func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
        sendRequests.append(request)
        state = .running(sessionID: request.sessionID, turnID: request.turnID)
        activeTurnID = request.turnID
        var captured: AsyncStream<AgentRuntimeEventEnvelope>.Continuation?
        let stream = AsyncStream<AgentRuntimeEventEnvelope> { captured = $0 }
        continuations[request.turnID] = captured
        return stream
    }

    func cancel(sessionID: UUID) {
        cancelledSessionIDs.append(sessionID)
        if let activeTurnID {
            continuations[activeTurnID]?.finish()
            continuations[activeTurnID] = nil
            self.activeTurnID = nil
        }
        state = .ready(sessionID: sessionID)
    }

    func resume(_ request: AgentRuntimeSessionRequest) throws {
        resumeRequests.append(request)
        state = .ready(sessionID: request.sessionID)
    }

    func end(sessionID: UUID) {
        endedSessionIDs.append(sessionID)
        continuations.values.forEach { $0.finish() }
        continuations.removeAll()
        activeTurnID = nil
        state = .ended(sessionID: sessionID)
    }

    func emit(
        _ event: AgentRuntimeEvent,
        for request: AgentRuntimeTurnRequest,
        sessionID: UUID? = nil,
        turnID: UUID? = nil
    ) {
        continuations[request.turnID]?.yield(.init(
            sessionID: sessionID ?? request.sessionID,
            turnID: turnID ?? request.turnID,
            event: event
        ))
    }

    func finish(_ request: AgentRuntimeTurnRequest) {
        continuations[request.turnID]?.finish()
        continuations[request.turnID] = nil
        if activeTurnID == request.turnID {
            activeTurnID = nil
        }
        state = .ready(sessionID: request.sessionID)
    }
}

private func canonicalJSON(_ object: [String: Any]) -> Data? {
    try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func assistantText(in messages: [AgentMessage]) -> String {
    messages
        .filter { $0.role == .assistant }
        .flatMap(\.blocks)
        .compactMap { block in
            guard case .text(let text) = block else { return nil }
            return text
        }
        .joined()
}
