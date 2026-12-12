import AppKit
import NexGenEngine

@MainActor
enum ProductionActivityHistoryAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested else { throw failed("Native acceptance must be requested.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let runtime = Runtime()
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil })
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: service, stopBeforeTreatment: true)
        defer { service.cancel(); context.document.close() }
        guard let window = context.document.windowControllers.first?.window else { throw failed("The document window is missing.") }
        let editor = context.editor
        window.setContentSize(AppTheme.Window.projectMin)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        editor.revealReviewSurface(for: "treatment")
        editor.showsAgentActivity = true
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "production-activity-history")
        let prior = AgentMessage(role: .assistant, blocks: [.toolUse(id: "recorded-analysis", name: "show_result_summary",
            inputJSON: #"{"title":"Audio analysis interpreted","outcome":"done","facts":[{"kind":"tempo","label":"Tempo","value":"112 BPM","state":"ok"},{"kind":"key","label":"Key","value":"G major","state":"ok"},{"kind":"structure","label":"Sections","value":"1:51 found by alignment only","state":"attention"},{"kind":"note","label":"Irregular bars","value":"Around 0:14–0:19","state":"attention"},{"kind":"note","label":"Music understanding","value":"Not available","state":"info"}]}"#)])
        let answer = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Video model", values: ["Recorded model"], questionKey: "video"),
                .init(label: "Preview", values: ["Draft"], questionKey: "preview")], attachmentNames: [], confirmed: false,
            dialogTitle: "Video setup", phase: "brief"), typedText: nil))
        let priorResult = AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "recorded-analysis",
            content: [.text("Shown")], isError: false)])
        let initCall = AgentMessage(role: .assistant, blocks: [.toolUse(id: "recorded-init", name: "show_result_summary",
            inputJSON: #"{"title":"Project Init ready","outcome":"done","facts":[{"kind":"format","label":"Layout","value":"Prepared","state":"ok"},{"kind":"count","label":"Tracks","value":"One","state":"ok"}]}"#)])
        let initResult = AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "recorded-init", content: [.text("Shown")], isError: false)])
        let task = AgentChoiceRecord(selections: [.init(label: "Task", values: ["Continue Production Design"])], attachmentNames: [], confirmed: true)
        let hiddenTask = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: task, typedText: nil))
        let words = "Seedance oder Minimax H3?"
        let direction = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: task, typedText: words))
        let legacy = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: .init(
            selections: [.init(label: "Reference", values: ["Synthetic-board.png"])], attachmentNames: ["Synthetic-board.png"],
            confirmed: false), typedText: nil))
        let material = AgentMessage(role: .user, blocks: [], userPresentation: .init(choiceRecord: nil, typedText: nil,
            workflowRecord: .init(title: "Story material", symbol: "paperclip", detail: nil, attachmentNames: ["Synthetic-board.png"], outcome: .attached)))
        let session = ChatSession(title: "Recorded production decisions", messages: [initCall, initResult, hiddenTask, direction,
            legacy, material, answer, prior, priorResult])
        let sessionRoot = output.appendingPathComponent("recorded-session")
        let chat = sessionRoot.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        guard let bytes = ChatSessionStore.encodeSession(session) else { throw failed("The stored session could not be encoded.") }
        try bytes.write(to: chat.appendingPathComponent(session.id.uuidString + ".json"))
        try bytes.write(to: output.appendingPathComponent("synthetic-session.json"))
        service.loadSessions(from: sessionRoot)
        guard editor.continueProductionPhase("treatment") else { throw failed("The real Treatment work order was refused.") }
        try await driver.wait("Treatment task streaming") { service.isStreaming && runtime.request != nil }
        let rejectedID = "rejected-treatment"
        let refusal = try await runtime.perform(id: rejectedID, name: "write_treatment", args: ["unexpected_field": "rejected"], service: service)
        guard refusal.isError, (try? TreatmentStore.load(dataRoot: context.dataRoot)) == nil else {
            throw failed("The first actual Treatment write was not refused without producing an artifact.")
        }
        try await driver.wait("shared planning step after actual rejection") {
            driver.text("agent.live.detail", in: window) == "Planning the next step"
                && driver.text("production.working.step", in: window) == "Planning the next step"
        }
        guard driver.text("agent.result.title", in: window) == "Audio analysis interpreted" else {
            throw failed("The running Treatment was presented as a completed result.")
        }
        try driver.capture("rejected-write-planning-960", target: window)
        try await driver.click("agent.transcript.reply", in: window)
        try await driver.fill("agent.composer.input", value: "Keep the camera direction.", in: window)
        guard driver.state("agent.composer.send", in: window) == false,
              service.draft == "Keep the camera direction.",
              driver.text("agent.reply.blocker", in: window)?.contains("current task") == true else {
            throw failed("Reply drafting did not retain the text beside the disabled Send reason.")
        }
        try driver.capture("retained-reply-during-retry-960", target: window)
        let retry = try await runtime.perform(id: "retried-treatment", name: "write_treatment",
            args: ProductionPlanningAcceptanceFixture.treatmentArguments(), service: service)
        guard !retry.isError else { throw failed("The second actual Treatment write failed: " + text(retry)) }
        let saved = try TreatmentStore.load(dataRoot: context.dataRoot)
        guard saved.meta.version == 1, saved.bodyMarkdown == ProductionPlanningAcceptanceFixture.actions.joined(separator: "\n\n") else {
            throw failed("The canonical Treatment writer did not preserve the independently expected text and version.")
        }
        _ = try await runtime.perform(id: "treatment-result", name: "show_result_summary", args: [
            "title": "Treatment v1 written", "outcome": "done",
            "facts": [["kind": "file", "label": "Version", "value": "treatment/v1.md", "state": "ok"]]], service: service)
        runtime.finish()
        try await driver.wait("finished result after actual successful retry") {
            !service.isStreaming && driver.text("agent.result.title", in: window) == "Treatment v1 written"
        }
        guard service.draft == "Keep the camera direction." else { throw failed("Finishing the current task discarded the staged reply.") }
        service.pendingFunction = nil
        service.draft = ""
        try driver.capture("successful-treatment-960", target: window)
        try await driver.click("agent.diagnostics", in: window)
        try await driver.wait("focused diagnostics") {
            driver.text("agent.diagnostics.status", in: window) == "No open problems · 1 resolved · 3 notes"
        }
        guard driver.text("agent.diagnostics.log", in: window) == "collapsed",
              WorkspaceUIAcceptance.probeFrame(identifier: "agent.toolrow.write_treatment", in: window) == nil else {
            throw failed("Technical transcript content is visible before expanding its disclosure.")
        }
        let diagnostics = DiagnosticsProjection(messages: service.messages)
        let expectedChecks = diagnostics.checks.filter { ["recorded-init", "recorded-analysis"].contains($0.id) }
        guard expectedChecks.map(\.id) == ["recorded-init", "recorded-analysis"], expectedChecks.allSatisfy({ $0.summary.facts.count == 2 }),
              let host = window.contentView else { throw failed("Both imported check groups must have exactly two passed facts.") }
        let labels = WorkspaceUIAcceptance.renderedAccessibilityText(in: host)
        guard labels.contains(where: { $0.contains("Project Init ready · 2 passed") }),
              labels.contains(where: { $0.contains("Audio analysis interpreted · 2 passed") }),
              let analysis = diagnostics.notes.first(where: { $0.id == "recorded-analysis" }),
              analysis.summary.facts.map(\.state) == [.attention, .attention, .info],
              analysis.summary.facts.first?.value == "1:51 found by alignment only" else {
            throw failed("Diagnostics did not preserve the two check counts and the three recorded audio notes.")
        }
        try driver.capture("focused-diagnostics-960", target: window)
        try await driver.reveal("agent.diagnostics.log", in: window)
        try await driver.click("agent.diagnostics.log", in: window)
        try await driver.reveal("agent.diagnostics.copy", in: window)
        try await driver.click("agent.diagnostics.copy", in: window)
        guard let log = NSPasteboard.general.string(forType: .string), log.contains(rejectedID),
              log.contains("unexpected_field"), log.contains("treatment/v1.md") else {
            throw failed("Copy log omitted a collapsed rejection, tool identity, or saved artifact path.")
        }
        try Data(log.utf8).write(to: output.appendingPathComponent("copied-technical-log.txt"))
        try await driver.click("agent.decisions", in: window)
        try await driver.wait("phase decisions") { driver.text("agent.decisions.phase.brief", in: window) == "collapsed" }
        try await driver.click("agent.decisions.phase.brief", in: window)
        try await driver.reveal("agent.decision.answer.brief|video.value", in: window)
        guard driver.text("agent.decision.answer.brief|video.value", in: window) == "Recorded model",
              driver.text("agent.decision.answer.brief|preview.value", in: window) == "Draft" else {
            throw failed("Recorded decisions lost their question identity or value.")
        }
        try driver.capture("phase-decisions-960", target: window)
        let earlier = DecisionHistoryProjection(messages: service.messages).answers.filter { $0.phase == nil }
        guard earlier.map(\.id) == [direction.id.uuidString, legacy.id.uuidString, "materials|legacy"],
              earlier[0].userText == words, earlier[1].value == "Reference: Attached material",
              earlier[2].materials.flatMap(\.attachmentNames) == ["Synthetic-board.png"] else {
            throw failed("Earlier decisions lost a record, leaked a filename into its row or displayed a task-only entry.")
        }
        let row = "agent.decision.answer." + legacy.id.uuidString + ".value"
        try await driver.reveal(row, in: window)
        guard driver.text(row, in: window) == "Reference: Attached material" else {
            throw failed("The earlier decision row exposed its stored attachment name.")
        }
        let disclosure = "agent.decision.words." + direction.id.uuidString
        try await driver.reveal(disclosure, in: window)
        try await driver.click(disclosure, in: window)
        try await driver.wait("typed direction is expanded") { driver.text(disclosure, in: window) == "expanded" }
        guard WorkspaceUIAcceptance.renderedAccessibilityText(in: host).contains(words) else {
            throw failed("Expanding the direction did not reveal the stored typed question.")
        }
        try driver.capture("earlier-session-words", target: window)
        try PlanningWriterIO.json(service.messages).write(to: output.appendingPathComponent("actual-transcript.json"))
        let events = service.activityEvents.map { ["label": $0.label, "detail": $0.detail ?? ""] }
        try JSONSerialization.data(withJSONObject: events, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("actual-step-events.json"))
        guard service.activityEvents.contains(where: { $0.callID == rejectedID && $0.rejected && $0.retried }) else {
            throw failed("Show activity has no matching rejection and retry evidence.")
        }
        service.startNewConversation()
        guard editor.continueProductionPhase("treatment") else { throw failed("The error-before-answer task could not start.") }
        try await driver.wait("new stream before its first answer") { service.isStreaming && runtime.request != nil }
        runtime.failBeforeAnswer()
        try await driver.click("agent.diagnostics", in: window)
        try await driver.wait("stream error before first answer above diagnostics") {
            driver.text("agent.failure.message", in: window)?.contains("Activity transport fixture failed") == true
        }
        try driver.capture("error-before-first-answer-960", target: window)
        return ["viewport": "960pt", "scale": scale, "firstWriteRejected": true, "retryWroteVersion": saved.meta.version,
            "sharedPlanningStep": true, "resolvedProblems": 1, "recordedNotes": 3, "copiedCollapsedDetails": true,
            "decisionQuestionsPreserved": true, "retainedReplyDuringRetry": true, "errorBeforeFirstAnswer": true]
    }

    private static func text(_ result: ToolResult) -> String {
        result.content.compactMap { if case .text(let value) = $0 { return value }; return nil }.joined(separator: "\n")
    }
    private static func failed(_ message: String) -> GateBlocked { GateBlocked("Production Activity acceptance: " + message) }

    private final class Runtime: AgentRuntimeAdapter {
        let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: [], providerExtensions: [])
        private(set) var state: AgentRuntimeState = .idle
        private(set) var request: AgentRuntimeTurnRequest?
        private var execute: AgentRuntimeToolExecutor?
        private var continuation: AsyncStream<AgentRuntimeEventEnvelope>.Continuation?
        func start(_ request: AgentRuntimeSessionRequest) throws { execute = request.executeTool; state = .ready(sessionID: request.sessionID) }
        func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }
        func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
            let pair = AsyncStream<AgentRuntimeEventEnvelope>.makeStream()
            self.request = request; continuation = pair.continuation
            state = .running(sessionID: request.sessionID, turnID: request.turnID)
            return pair.stream
        }
        func perform(id: String, name: String, args: [String: Any], service: AgentService) async throws -> ToolResult {
            guard let request, let execute, let continuation else { throw ProductionActivityHistoryAcceptance.failed("The runtime has no active turn.") }
            let input = String(decoding: try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]), as: UTF8.self)
            continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID,
                event: .toolCall(messageID: id, id: id, name: name, inputJSON: input)))
            try await AgentActivityAcceptance.waitUntil { service.activityEvents.contains { $0.callID == id } }
            let result = await execute(id, name, input)
            continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID,
                event: .toolResult(id: id, content: result.content, isError: result.isError)))
            try await AgentActivityAcceptance.waitUntil {
                service.messages.contains { message in message.blocks.contains {
                    if case .toolResult(let callID, _, _) = $0 { return callID == id }; return false
                } }
            }
            return result
        }
        func finish() {
            if let request {
                continuation?.yield(.init(sessionID: request.sessionID, turnID: request.turnID, event: .terminal(.completed(.endTurn))))
            }
            continuation?.finish()
            if let request { state = .ready(sessionID: request.sessionID) }
            request = nil
        }
        func failBeforeAnswer() {
            if let request {
                continuation?.yield(.init(sessionID: request.sessionID, turnID: request.turnID,
                    event: .error(.init(kind: .transport, message: "Activity transport fixture failed"))))
                continuation?.yield(.init(sessionID: request.sessionID, turnID: request.turnID, event: .terminal(.failed)))
                state = .ready(sessionID: request.sessionID)
            }
            continuation?.finish()
            request = nil
        }
        func cancel(sessionID: UUID) { continuation?.finish(); state = .ready(sessionID: sessionID) }
        func end(sessionID: UUID) { cancel(sessionID: sessionID); state = .ended(sessionID: sessionID) }
    }
}
