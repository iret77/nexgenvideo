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
        editor.mediaPanelVisible = true
        editor.inspectorPanelVisible = true
        editor.showsAgentActivity = true
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "production-activity-history")
        func requireBothColumns(_ moment: String) throws {
            guard window.contentView?.bounds.size == AppTheme.Window.projectMin, editor.isSidebarPresented, editor.isInspectorPresented else {
                throw failed("The \(moment) was not read with both side columns open at 960 pt.")
            }
        }
        try await driver.waitForPresentation(of: window, requiredViewport: AppTheme.Window.projectMin) {
            window.isKeyWindow && editor.isSidebarPresented && editor.isInspectorPresented
        }
        let prior = AgentMessage(role: .assistant, blocks: [.toolUse(id: "recorded-analysis", name: "show_result_summary",
            inputJSON: #"{"title":"Audio analysis interpreted","outcome":"done","facts":[{"kind":"tempo","label":"Tempo","value":"112 BPM","state":"ok"},{"kind":"key","label":"Key","value":"G major","state":"ok"},{"kind":"structure","label":"Sections","value":"1:51 found by alignment only","state":"attention","note":"Cuts may miss the section change"},{"kind":"note","label":"Irregular bars","value":"Around 0:14–0:19","state":"attention","note":"Cuts may drift from the beat there"},{"kind":"note","label":"Music understanding","value":"Not available","state":"info"}]}"#)])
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
            driver.text("agent.live.detail", in: window) == "Correcting the treatment"
                && driver.text("production.working.step", in: window) == "Correcting the treatment"
        }
        // While Treatment runs, every finished result is a collapsed Earlier row and none reads as the current result.
        guard driver.text("agent.result.title", in: window) == nil, driver.text("agent.earlier.title", in: window) != nil else {
            throw failed("The running Treatment was presented as a completed result.")
        }
        try requireBothColumns("task status")
        try driver.visible(["agent.live.detail", "production.working.step"], in: window)
        try driver.capture("rejected-write-planning-960", target: window)
        // The input stays open while Treatment runs; what it sends answers the newest finished result.
        let reply = "Keep the camera direction."
        try await driver.fill("agent.composer.input", value: reply, in: window)
        let target = service.composerTask.replyToMessageID
        let title: String? = service.composerTask.title
        let input = driver.text("agent.composer.input", in: window)
        let send = driver.state("agent.composer.send", in: window)
        let reason = driver.text("agent.reply.blocker", in: window)
        try driver.record("reply during Treatment", fields: [
            "target": target?.uuidString ?? "", "title": title ?? "", "draft": service.draft, "input": input ?? "",
            "sendEnabled": send as Any? ?? NSNull(), "reason": reason ?? ""
        ])
        try driver.capture("retained-reply-during-retry-960", target: window)
        guard target == prior.id, title == "Reply to Audio analysis interpreted" else {
            throw failed("Reply did not target the named, finished Audio Analysis result.")
        }
        guard input == reply else { throw failed("The reply field lost the typed text.") }
        guard service.draft == reply else { throw failed("The session did not retain the reply draft.") }
        guard let send else { throw failed("The staged reply has no Send button.") }
        guard !send else { throw failed("Send is enabled while Treatment is running.") }
        guard reason == "Wait for the current task to finish before sending this reply." else {
            throw failed("The reply does not explain why Send must wait for the current task.")
        }
        try requireBothColumns("reply")
        try driver.visible(["agent.composer.input", "agent.composer.send", "agent.reply.blocker"], in: window)
        try ProductionPlanningAcceptanceFixture.recordStoryChoice(in: context)
        let retry = try await runtime.perform(id: "retried-treatment", name: "write_treatment",
            args: ProductionPlanningAcceptanceFixture.treatmentArguments(), service: service)
        guard !retry.isError else { throw failed("The second actual Treatment write failed: " + text(retry)) }
        let receipt = try JSONSerialization.jsonObject(with: Data(text(retry).utf8)) as? [String: Any]
        guard let path = receipt?["path"] as? String, path == "treatment/v1.md" else {
            throw failed("The retry did not report the saved Treatment v1 path.")
        }
        let saved = try TreatmentStore.load(dataRoot: context.dataRoot)
        guard saved.meta.version == 1, saved.bodyMarkdown == ProductionPlanningAcceptanceFixture.actions.joined(separator: "\n\n") else {
            throw failed("The canonical Treatment writer did not preserve the independently expected text and version.")
        }
        let result = try await runtime.perform(id: "treatment-result", name: "show_result_summary", args: [
            "title": "Treatment v1 written", "outcome": "done",
            "facts": [["kind": "file", "label": "Version", "value": path, "state": "ok"]]], service: service)
        guard !result.isError else { throw failed("The Treatment result was refused: " + text(result)) }
        runtime.finish()
        try await driver.wait("finished result after actual successful retry") {
            !service.isStreaming && driver.text("agent.result.title", in: window) == "Treatment v1 written"
        }
        guard service.draft == reply, driver.state("agent.composer.send", in: window) == true,
              driver.text("agent.reply.blocker", in: window) == nil else {
            throw failed("Finishing the current task discarded the typed reply or kept Send blocked.")
        }
        guard let newest = service.composerTask.replyToMessageID, newest != prior.id,
              service.composerTask.title == "Reply to Treatment v1 written" else {
            throw failed("After the task finished, the input did not answer the newest result.")
        }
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
        guard expectedChecks.map(\.id) == ["recorded-init", "recorded-analysis"], expectedChecks.allSatisfy({ $0.summary.facts.count == 2 }) else {
            throw failed("Both imported check groups must have exactly two passed facts.")
        }
        guard let analysis = diagnostics.notes.first(where: { $0.id == "recorded-analysis" }),
              analysis.summary.facts.map(\.state) == [.attention, .attention, .info],
              analysis.summary.facts.first?.value == "1:51 found by alignment only" else {
            throw failed("Diagnostics did not preserve the three recorded audio notes.")
        }
        try requireBothColumns("diagnostics")
        try driver.capture("focused-diagnostics-960", target: window)
        try await checkDiagnostics(initID: "recorded-init", audioID: "recorded-analysis", driver: driver)
        try await driver.reveal("agent.diagnostics.log", in: window)
        try await driver.click("agent.diagnostics.log", in: window)
        try await driver.reveal("agent.diagnostics.copy", in: window)
        try await driver.click("agent.diagnostics.copy", in: window)
        guard let log = NSPasteboard.general.string(forType: .string), log.contains(rejectedID), log.contains(text(retry)),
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
        try requireBothColumns("decision rows")
        for answer in ["agent.decision.answer.brief|video.value", "agent.decision.answer.brief|preview.value"] {
            try await driver.reveal(answer, in: window)
            try driver.visible([answer], in: window)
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
        try await checkDirection(direction.id.uuidString, expected: words, driver: driver)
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
        try await checkStoredProject(output.appendingPathComponent("structure-sample"), service: service, driver: driver)
        return ["viewport": "960pt", "scale": scale, "bothSideColumns": true, "firstWriteRejected": true, "retryWroteVersion": saved.meta.version,
            "sharedPlanningStep": true, "resolvedProblems": 1, "recordedNotes": 3, "copiedCollapsedDetails": true,
            "decisionQuestionsPreserved": true, "retainedReplyDuringRetry": true, "errorBeforeFirstAnswer": true]
    }

    private static func checkDiagnostics(initID: String, audioID: String, driver: ProductionVisualSourcesDriver) async throws {
        let window = driver.window
        let result = "agent.diagnostics.result.\(audioID)"
        let note = result + ".fact.0.value"
        try await driver.reveal(result, in: window)
        try await driver.click(result, in: window)
        try await driver.reveal(note, in: window)
        try driver.visible([note], in: window)
        try await driver.wait("accessible alignment note") {
            guard let host = window.contentView else { return false }
            return WorkspaceUIAcceptance.renderedAccessibilityText(in: host).contains { $0.contains("1:51 found by alignment only") }
        }
        try await driver.click(result, in: window)
        for (id, title) in [(initID, "Project Init ready"), (audioID, "Audio analysis interpreted")] {
            let disclosure = "agent.diagnostics.result." + id
            try await driver.reveal(disclosure, in: window)
            try driver.visible([disclosure], in: window)
            for state in ["expanded", "collapsed"] {
                try await driver.clickButton(disclosure, title: title, in: window, settledTarget: .hoveredPublicButton)
                try await driver.wait("diagnostic result " + state) { driver.text(disclosure, in: window) == state }
            }
        }
    }

    private static func checkDirection(_ id: String, expected: String, driver: ProductionVisualSourcesDriver) async throws {
        let window = driver.window
        let disclosure = "agent.decision.words." + id
        let body = disclosure + ".text"
        try await driver.click(disclosure, in: window)
        try await driver.reveal(body, in: window)
        try driver.visible([body], in: window)
        try await driver.wait("expanded direction " + id) {
            guard let host = window.contentView else { return false }
            return driver.text(disclosure, in: window) == "expanded" && driver.text(body, in: window) == expected
                && WorkspaceUIAcceptance.renderedAccessibilityText(in: host).contains(expected)
        }
    }

    private static func checkStoredProject(_ root: URL, service: AgentService, driver: ProductionVisualSourcesDriver) async throws {
        let sessions = try ChatSessionStore.loadThrowing(from: root)
        guard sessions.map({ $0.messages.count }) == [258, 8],
              DecisionHistoryProjection(messages: sessions[1].messages).answers.compactMap(\.userText) == ["Direction 1", "Direction 2"] else {
            throw failed("The two stored sessions did not decode with their respective directions.")
        }
        service.loadSessions(from: root)
        let window = driver.window
        let projection = DecisionHistoryProjection(messages: service.messages)
        let earlier = projection.answers.filter { $0.phase == nil }
        let choices = earlier.filter { !$0.values.isEmpty }
        let words = "Seedance oder Minimax H3?"
        guard choices.count == 15, Set(choices.map(\.id)).count == 15, earlier.count == 16,
              earlier.first(where: { $0.id == "materials|legacy" })?.materials.count == 8,
              let answer = choices.first(where: { $0.userText == words }),
              answer.value == "Choice 1: Attached material" else {
            throw failed("Recorded decisions were lost, duplicated or exposed a material filename.")
        }
        try await driver.click("agent.decisions", in: window)
        try await checkDirection(answer.id, expected: words, driver: driver)
        try driver.capture("stored-session-direction", target: window)
        let diagnostics = DiagnosticsProjection(messages: service.messages)
        guard diagnostics.checks.map({ $0.summary.facts.count }) == [2, 2, 3, 3, 3, 3, 3],
              diagnostics.notes.count == 7,
              diagnostics.notes[1].summary.facts.map(\.state) == [.attention, .attention, .info, .info],
              diagnostics.notes[1].summary.facts.contains(where: { $0.value == "1:51 found by alignment only" }) else {
            throw failed("The stored summaries lost their passed checks, informative notes or alignment warning.")
        }
        try await driver.click("agent.diagnostics", in: window)
        try await checkDiagnostics(initID: diagnostics.checks[0].id, audioID: diagnostics.checks[1].id, driver: driver)
        try driver.capture("stored-session-diagnostics", target: window)
        let shortSession = sessions[1]
        try await driver.click("agent.sessions", in: window)
        try await driver.click("agent.history.select." + shortSession.id.uuidString, in: window)
        try await driver.wait("earlier stored session selected") { service.currentSessionId == shortSession.id }
        try await driver.click("agent.decisions", in: window)
        for (index, answer) in DecisionHistoryProjection(messages: shortSession.messages).answers.enumerated() {
            let expected = "Direction " + String(index + 1)
            try await checkDirection(answer.id, expected: expected, driver: driver)
        }
        try driver.capture("stored-earlier-session", target: window)
        try await checkStoredTreatments(root, driver: driver)
    }

    private static func checkStoredTreatments(_ root: URL, driver: ProductionVisualSourcesDriver) async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript(stopBeforeTreatment: true)
        defer { context.document.close() }
        guard let window = context.document.windowControllers.first?.window else {
            throw failed("The archived Treatment comparison needs a Production window.")
        }
        let editor = context.editor
        let destination = context.dataRoot
        window.setContentSize(AppTheme.Window.projectMin)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        editor.mediaPanelVisible = true
        editor.inspectorPanelVisible = true
        editor.setWorkspaceFocus(.production)
        try await driver.waitForPresentation(of: window, requiredViewport: AppTheme.Window.projectMin) {
            window.isKeyWindow && editor.isSidebarPresented && editor.isInspectorPresented
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destination.appendingPathComponent("treatment/causality"), withIntermediateDirectories: true)
        // The document reads the latest revision. Restore each synthetic snapshot as it existed at that version.
        for version in [1, 2] {
            let path = PipelineLayout.treatmentVersionFile(version)
            let planPath = TreatmentCausalityV2.versionPath(version)
            let bytes = try Data(contentsOf: root.appendingPathComponent(path))
            try bytes.write(to: destination.appendingPathComponent(path), options: .withoutOverwriting)
            try bytes.write(to: destination.appendingPathComponent(PipelineLayout.treatmentCurrentFile), options: .atomic)
            try fm.copyItem(at: root.appendingPathComponent(planPath), to: destination.appendingPathComponent(planPath))
            await editor.refreshEngineState()
            try await driver.click("pipeline.overview.select.treatment", in: window, enabled: false)
            try await driver.wait("restored Treatment with collapsed prose and no open points in the document") {
                driver.text("treatment.version", in: window) == String(version)
                    && driver.text("treatment.full", in: window) == "collapsed"
                    && driver.text("treatment.open-points", in: window) == nil
                    && driver.text("treatment.document.block.3", in: window) == nil
                    && window.contentView?.bounds.size == AppTheme.Window.projectMin
            }
            try await driver.reveal("treatment.full", in: window)
            try driver.capture("stored-treatment-v" + String(version) + "-summary", target: window)
            try await driver.click("treatment.full", in: window, enabled: false)
            try await driver.wait("restored Treatment passage") {
                driver.text("treatment.full", in: window) == "expanded"
                    && driver.text("treatment.document.block.3", in: window) == "The square turns."
            }
            try await driver.reveal("treatment.document.block.3", in: window)
            try driver.visible(["treatment.document.block.3"], in: window)
            try await driver.reveal("treatment.document.block.5", in: window)
            try driver.visible(["treatment.document.block.5"], in: window)
            guard driver.text("treatment.document.block.5", in: window) == "A shadow settles.",
                  driver.text("treatment.document.time.4", in: window) == nil else {
                throw failed("The archived Treatment did not show the unplanned Coda.")
            }
            try driver.capture("stored-treatment-v" + String(version) + "-coda", target: window)
        }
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
            let input = String(decoding: try JSONSerialization.data(withJSONObject: args,
                options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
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
