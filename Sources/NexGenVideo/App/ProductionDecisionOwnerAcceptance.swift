import AppKit
import NexGenEngine

@MainActor
enum ProductionDecisionOwnerAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let runtime = Runtime()
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { runtime.refusal }, apiKeyLoader: { nil })
        var receipt: [String: Any] = [:]
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: service,
            beforeTreatmentApproval: { context in
                let editor = context.editor, root = context.dataRoot
                if context.document.windowControllers.isEmpty { context.document.makeWindowControllers() }
                guard let window = context.document.windowControllers.first?.window else { throw GateBlocked("The production document has no window.") }
                window.setContentSize(AppTheme.Window.projectMin)
                context.document.showWindows()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                editor.setWorkspaceFocus(.production); editor.revealReviewSurface(for: "treatment")
                editor.showsAgentActivity = true; editor.inspectorPanelVisible = true
                let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "decisions")
                service.newChat()
                let rootArgs: [String: Any] = ["project_dir": root.path, "phase": "treatment"]
                let originalBytes = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.treatmentVersionFile(1)))
                let external = ToolCallOrigin.externalMCP(sessionID: UUID())
                let pending = await context.executor.execute(name: "approve_gate", args: rootArgs, origin: external)
                guard !pending.isError, let firstID = service.pendingGateApproval?.id else { throw GateBlocked("Treatment approval was not requested.") }
                try await driver.wait("Treatment v1 approval") { driver.state("agent.gate.approve", in: window) == true }
                guard driver.text("agent.gate.title", in: window) == "Approve Treatment v1" else { throw GateBlocked("Approval did not identify Treatment v1.") }
                try driver.capture("approval-v1", target: window)
                try await driver.click("agent.gate.decline", in: window)
                try await driver.wait("Later without an agent turn") {
                    service.pendingGateApproval == nil && !service.hasPendingHostFollowUp && !service.isStreaming
                        && driver.text("pipeline.overview.dock.reason", in: window)?.hasPrefix("Approval postponed.") == true
                }
                guard runtime.requests.isEmpty else { throw GateBlocked("Later started a model turn.") }
                let read = await context.executor.execute(name: "get_project_state", args: ["project_dir": root.path], origin: external)
                let later = try object(read)
                guard let decisions = later["gate_decisions"] as? [[String: Any]], decisions.first?["request_id"] as? String == firstID,
                      decisions.first?["decision"] as? String == "later" else { throw GateBlocked("The external client lost Later's request binding.") }
                try PlanningWriterIO.json(service.messages).write(to: output.appendingPathComponent("later-messages.json"))
                try driver.capture("later", target: window)
                try await driver.click("production.changes", in: window)
                let note = Array(repeating: "Keep the two compositions. Clarify their light and the transition between them.", count: 16).joined(separator: "\n\n")
                try await driver.fill("production.note.field", value: note, in: window)
                editor.revealReviewSurface(for: "brief")
                editor.revealReviewSurface(for: "treatment")
                try await driver.wait("the phase-bound draft returns") { driver.text("production.note.field", in: window) == note }
                try driver.visible(["production.note.field", "production.note.cancel", "production.note.send"], in: window)
                try driver.capture("long-note", target: window)
                try await driver.click("production.note.send", in: window)
                try await driver.wait("the actual runtime accepts the direction") { runtime.requests.count == 1 && !service.isStreaming }
                guard runtime.requests[0].contains(note) else { throw GateBlocked("The runtime lost or trimmed the note.") }
                try await ProductionPlanningAcceptanceFixture.writeTreatment(in: context)
                let secondPath = PipelineLayout.treatmentVersionFile(2)
                let secondBytes = try Data(contentsOf: root.appendingPathComponent(secondPath))
                guard try Data(contentsOf: root.appendingPathComponent(PipelineLayout.treatmentVersionFile(1))) == originalBytes,
                      secondBytes != originalBytes else { throw GateBlocked("Revision did not retain v1 and publish v2.") }
                let externalChanges = ToolCallOrigin.externalMCP(sessionID: UUID())
                _ = await context.executor.execute(name: "approve_gate", args: rootArgs, origin: externalChanges)
                try await driver.wait("v2 changes can be requested") { driver.state("agent.gate.changes", in: window) == true }
                try await driver.click("agent.gate.changes", in: window)
                let exact = "Keep v2's compositions.\n\nChange the emphasis in the light."
                try await driver.fill("production.note.field", value: exact, in: window)
                try await driver.click("production.note.send", in: window)
                try await driver.wait("external changes accepted without an app turn") { service.pendingGateApproval == nil }
                let answer = try object(await context.executor.execute(name: "get_project_state", args: ["project_dir": root.path], origin: externalChanges))
                guard let returned = answer["gate_decisions"] as? [[String: Any]], returned.count == 1,
                      returned[0]["note"] as? String == exact, returned[0]["decision"] as? String == "changes_requested",
                      runtime.requests.count == 1 else { throw GateBlocked("External changes lost the note or started an unrelated app turn.") }
                let readAgain = try object(await context.executor.execute(name: "get_project_state", args: ["project_dir": root.path], origin: externalChanges))
                guard (readAgain["gate_decisions"] as? [[String: Any]])?.isEmpty == true else { throw GateBlocked("The decision was returned twice.") }
                guard let sessionID = service.currentSessionId else { throw GateBlocked("The app chat has no active session.") }
                let chatRequest = await context.executor.execute(name: "approve_gate", args: rootArgs, origin: .inAppChat(sessionID: sessionID))
                guard !chatRequest.isError, let chatID = service.pendingGateApproval?.id else { throw GateBlocked("The app chat could not request approval.") }
                try await driver.click("agent.gate.changes", in: window)
                let chatNote = "Keep the wide shot.\n\nLet the cut follow the last beat."
                try await driver.fill("production.note.field", value: chatNote, in: window)
                runtime.refusal = .upstream("The review session is temporarily unavailable.")
                try await driver.click("production.note.send", in: window)
                try await driver.wait("refused change keeps the same request and note") {
                    service.pendingGateApproval?.id == chatID && runtime.requests.count == 1
                        && driver.text("production.note.field", in: window) == chatNote
                        && driver.text("production.note.error", in: window) == runtime.refusal?.localizedDescription
                }
                runtime.refusal = nil
                try await driver.click("production.note.send", in: window)
                try await driver.wait("chat change reaches its runtime once") {
                    service.pendingGateApproval == nil && !service.hasPendingHostFollowUp && !service.isStreaming
                        && runtime.requests.count == 2 && runtime.requests.last?.contains(chatNote) == true
                }
                try await ProductionPlanningAcceptanceFixture.writeTreatment(in: context)
                _ = await context.executor.execute(name: "approve_gate", args: rootArgs, origin: externalChanges)
                editor.revealReviewSurface(for: "brief")
                try await driver.wait("foreign gate navigates before approval") {
                    driver.text("agent.gate.title", in: window) == "Approve Treatment v3"
                        && WorkspaceUIAcceptance.probeFrame(identifier: "agent.gate.show-phase", in: window) != nil
                        && WorkspaceUIAcceptance.probeFrame(identifier: "agent.gate.approve", in: window) == nil
                }
                try await driver.click("agent.gate.show-phase", in: window)
                try await driver.wait("shown v3 can be approved") { driver.state("agent.gate.approve", in: window) == true }
                try await driver.click("agent.gate.approve", in: window)
                try await driver.wait("the real gate advances") { editor.projectState?.nextPhaseName == "script" && service.pendingGateApproval == nil }
                let noReason = await context.executor.execute(name: "rewind", args: ["target_phase": "treatment"], origin: .direct)
                guard noReason.isError, service.pendingGateApproval == nil else { throw GateBlocked("A rewind without a reason reached the user.") }
                let gatesBefore = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile))
                _ = await context.executor.execute(name: "rewind", args: ["target_phase": "treatment", "reason": "Change the story emphasis."], origin: .direct)
                try await driver.wait("rewind has its own decision") { service.pendingGateApproval?.isRewind == true }
                try driver.capture("rewind", target: window)
                try await driver.click("agent.gate.decline", in: window)
                try await driver.wait("Keep leaves no continuation") { service.pendingGateApproval == nil && !service.hasPendingHostFollowUp }
                guard try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == gatesBefore else { throw GateBlocked("Keep reset an approval.") }
                service.recordUserDirection()
                _ = await context.executor.execute(name: "rewind", args: ["target_phase": "treatment", "reason": "Check the changed request binding."], origin: .direct)
                guard service.pendingGateApproval != nil else { throw GateBlocked("The stale-request fixture has no bound decision.") }
                try (gatesBefore + Data("\n".utf8)).write(to: root.appendingPathComponent(PipelineLayout.gatesFile))
                await editor.refreshEngineState()
                try await driver.wait("changed request is dismissable") { driver.text("agent.gate.title", in: window) == "This request is out of date" }
                try driver.capture("stale", target: window)
                try await driver.click("agent.gate.dismiss", in: window)
                try await driver.wait("stale request closes") { service.pendingGateApproval == nil }
                try gatesBefore.write(to: root.appendingPathComponent(PipelineLayout.gatesFile))
                await editor.refreshEngineState()
                try PlanningWriterIO.json(service.messages).write(to: output.appendingPathComponent("messages.json"))
                try JSONSerialization.data(withJSONObject: ["first": later, "changes": answer, "again": readAgain], options: [.sortedKeys, .prettyPrinted])
                    .write(to: output.appendingPathComponent("external-decisions.json"))
                try originalBytes.write(to: output.appendingPathComponent("treatment-v1.bin"))
                try secondBytes.write(to: output.appendingPathComponent("treatment-v2.bin"))
                try JSONEncoder().encode(runtime.requests).write(to: output.appendingPathComponent("runtime-requests.json"))
                receipt = driver.result()
                receipt["viewport"] = ["width": window.contentView?.bounds.width ?? 0, "height": window.contentView?.bounds.height ?? 0]
                receipt["laterRequestID"] = firstID
                receipt["note"] = note; receipt["externalNote"] = exact; receipt["chatNote"] = chatNote
            })
        let editor = fixture.editor
        guard let window = fixture.document.windowControllers.first?.window else { throw GateBlocked("The document window closed before batch review.") }
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "batch-decision")
        let package = try await GenerationBatchReviewSelfTest.package(editor: editor, priced: false)
        let batch = try GenerationBatchReviewSelfTest.batch(package: package,
            purposes: (1...7).map { "Location view \($0)" }, phase: "bible")
        try GenerationBatchReviewSelfTest.present(batch, editor: editor)
        try await driver.wait("seven request decision") {
            WorkspaceUIAcceptance.probeFrame(identifier: "generation-batch.review.open", in: window) != nil
        }
        try driver.visible(["generation-batch.review.open", "generation-batch.decline", "generation-batch.approve"], in: window)
        try driver.capture("seven-requests", target: window)
        try await driver.click("generation-batch.review.open", in: window)
        let sheet = try await driver.sheet("generation-batch.review", parent: window)
        var reached: [String] = []
        for item in batch.payload.items {
            let id = "generation-batch.details." + item.id
            try await driver.reveal(id, in: sheet)
            try await driver.click(id, in: sheet)
            try await driver.wait("request details") {
                WorkspaceUIAcceptance.probeFrame(identifier: "generation-batch.expanded." + item.id, in: sheet) != nil
            }
            reached.append(item.id)
            try await driver.click(id, in: sheet)
        }
        try driver.capture("all-request-review", target: sheet)
        try await driver.click("generation-batch.review.close", in: sheet)
        try await driver.click("generation-batch.decline", in: window)
        try await driver.wait("batch decision closes") { editor.generationBatchCoordinator.pending == nil }
        receipt["batch"] = driver.result(); receipt["batchItems"] = reached
        fixture.document.close()
        receipt["scale"] = scale
        return receipt
    }

    private static func object(_ result: ToolResult) throws -> [String: Any] {
        let text = result.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n")
        guard !result.isError, let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw GateBlocked("The actual gate read did not return project state.")
        }
        return value
    }

    @MainActor private final class Runtime: AgentRuntimeAdapter {
        let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: [], providerExtensions: [])
        var state: AgentRuntimeState = .idle
        var refusal: AgentStreamError?
        var requests: [String] = []
        func start(_ request: AgentRuntimeSessionRequest) throws { state = .ready(sessionID: request.sessionID) }
        func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }
        func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
            requests.append(request.currentMessage.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n"))
            return AsyncStream { continuation in
                continuation.yield(.init(sessionID: request.sessionID, turnID: request.turnID, event: .terminal(.completed(.endTurn))))
                continuation.finish()
            }
        }
        func cancel(sessionID: UUID) { state = .ready(sessionID: sessionID) }
        func end(sessionID: UUID) { state = .ended(sessionID: sessionID) }
    }
}
