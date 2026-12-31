import AppKit
import NexGenEngine

@MainActor
enum ProductionPhaseStateOwnerAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let runtime = Runtime()
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil }, apiKeyLoader: { nil })
        var captures: [[String: Any]] = []
        var designInput: [String: Any] = [:]
        let direction = "Keep the lighting restrained.\n\nUse the approved references exactly.\n"
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: service,
            beforeDesignStart: { context in
                let editor = context.editor
                let window = try prepare(context)
                let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "phase-states-design")
                service.newChat()
                let gatesBefore = try Data(contentsOf: context.dataRoot.appendingPathComponent(PipelineLayout.gatesFile))
                try gatesBefore.write(to: output.appendingPathComponent("design-gates-before.bin"))
                try await expectStart("production_design", editor: editor, driver: driver, window: window)
                captures.append(try capture("design-not-started", driver: driver, window: window, phase: "production_design"))
                editor.revealReviewSurface(for: "shotlist")
                try await driver.wait("future Shot List names its prerequisite") {
                    driver.text("production.phase.empty", in: window)?.contains("Starts after Production Design is approved") == true
                        && WorkspaceUIAcceptance.probeFrame(identifier: "pipeline.overview.dock.continue", in: window) == nil
                }
                try await driver.click("production.phase.go-current", in: window)
                try await expectStart("production_design", editor: editor, driver: driver, window: window)
                try await driver.click("pipeline.overview.dock.continue", in: window)
                try await driver.wait("Start reaches the actual runtime") { runtime.requests.count == 1 && !service.isStreaming }
                guard runtime.requests[0].contains("Start the current production_design phase"),
                      !runtime.requests[0].contains("Resolve its missing evidence") else { throw GateBlocked("Start sent the old continuation order.") }
                try await driver.click("production.direction", in: window)
                try await driver.fill("production.note.field", value: direction, in: window)
                try await driver.click("production.note.send", in: window)
                try await driver.wait("Start with direction reaches the runtime") { runtime.requests.count == 2 && !service.isStreaming }
                guard runtime.requests[1].contains("User direction (verbatim):\n" + direction + "\nEnd of user direction.") else {
                    throw GateBlocked("Start changed the direction text.")
                }
                let designURL = context.dataRoot.appendingPathComponent(PipelineLayout.productionDesignFile)
                try Data("[not closed".utf8).write(to: designURL)
                await editor.refreshEngineState()
                editor.phaseApprovalReadiness.refresh(phase: "production_design", editor: editor, force: true)
                try await driver.wait("unreadable Design offers Repair, never Start") {
                    driver.text("production.phase.header", in: window) == "Failed"
                        && driver.text("pipeline.overview.dock.continue", in: window) == "Repair"
                }
                captures.append(try capture("design-unreadable", driver: driver, window: window, phase: "production_design"))
                try await driver.click("pipeline.overview.dock.continue", in: window)
                try await driver.wait("Repair reaches the runtime") { runtime.requests.count == 3 && !service.isStreaming }
                guard runtime.requests[2].contains("Repair the current production_design phase") else { throw GateBlocked("Repair sent a start order.") }
                let incomplete = try ProductionDesign(project: ProductionPlanningAcceptanceFixture.projectName,
                    generated: "2026-12-12", generator: "Acceptance fixture", visualMedium: .liveActionRealistic,
                    refs: [.init(path: "production_design/refs/not-created.png")])
                try YAMLArtifactStore(dataRoot: context.dataRoot).save(incomplete, to: PipelineLayout.productionDesignFile)
                await editor.refreshEngineState()
                editor.phaseApprovalReadiness.refresh(phase: "production_design", editor: editor, force: true)
                try await driver.wait("an existing incomplete Design stays Incomplete") {
                    driver.text("production.phase.header", in: window) == "Incomplete"
                        && driver.text("pipeline.overview.dock.continue", in: window) == "Continue"
                }
                captures.append(try capture("design-incomplete", driver: driver, window: window, phase: "production_design"))
                let gatesAfter = try Data(contentsOf: context.dataRoot.appendingPathComponent(PipelineLayout.gatesFile))
                guard gatesAfter == gatesBefore else { throw GateBlocked("A phase work order changed an approval.") }
                try gatesAfter.write(to: output.appendingPathComponent("design-gates-after.bin"))
                designInput = driver.result()
                try PlanningWriterIO.json(service.messages).write(to: output.appendingPathComponent("messages.json"))
            })
        fixture.document.close()
        let bible = try await ProductionPlanningAcceptanceFixture.makeBible(agentService: service)
        defer { bible.document.close() }
        _ = try await ProductionPlanningAcceptanceFixture.prepareAssets(in: bible)
        try await ProductionPlanningAcceptanceFixture.approve("bible", in: bible)
        let window = try prepare(bible)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "phase-states-shotlist")
        try await expectStart("shotlist", editor: bible.editor, driver: driver, window: window)
        captures.append(try capture("shotlist-not-started", driver: driver, window: window, phase: "shotlist"))
        let gatesBefore = try Data(contentsOf: bible.dataRoot.appendingPathComponent(PipelineLayout.gatesFile))
        try gatesBefore.write(to: output.appendingPathComponent("shotlist-gates-before.bin"))
        try await driver.click("pipeline.overview.dock.continue", in: window)
        try await driver.wait("Shot List Start reaches the runtime") { runtime.requests.count == 4 && !service.isStreaming }
        guard runtime.requests[3].contains("Start the current shotlist phase") else { throw GateBlocked("Shot List sent a continuation order before its first result.") }
        let gatesAfter = try Data(contentsOf: bible.dataRoot.appendingPathComponent(PipelineLayout.gatesFile))
        guard gatesAfter == gatesBefore else { throw GateBlocked("Shot List Start changed an approval.") }
        try gatesAfter.write(to: output.appendingPathComponent("shotlist-gates-after.bin"))
        try JSONEncoder().encode(runtime.requests).write(to: output.appendingPathComponent("runtime-requests.json"))
        return ["scale": scale, "actualScale": AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)),
                "captures": captures, "direction": direction,
                "designInput": designInput, "shotlistInput": driver.result(), "viewport": ["width": window.contentView?.bounds.width ?? 0, "height": window.contentView?.bounds.height ?? 0]]
    }

    private static func prepare(_ context: ProductionPlanningAcceptanceFixture.Context) throws -> NSWindow {
        guard let window = context.document.windowControllers.first?.window else { throw GateBlocked("The production fixture has no native window.") }
        window.setContentSize(AppTheme.Window.projectMin)
        context.document.showWindows()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        context.editor.setWorkspaceFocus(.production)
        context.editor.showsAgentActivity = true; context.editor.inspectorPanelVisible = true
        return window
    }

    private static func expectStart(_ phase: String, editor: EditorViewModel, driver: ProductionVisualSourcesDriver, window: NSWindow) async throws {
        editor.revealReviewSurface(for: phase)
        let showsStart = {
            driver.text("production.phase.header", in: window) == "Not started"
                && driver.text("pipeline.overview.dock.continue", in: window) == "Start"
                && driver.text("pipeline.overview.select." + phase, in: window) == "Not started"
        }
        try await driver.wait("the new phase shows Start", showsStart)
        // A background check may show Checking again; the settled window and the texts below belong to one moment.
        try await driver.waitForPresentation(of: window, control: "pipeline.overview.dock.continue",
            requiredViewport: AppTheme.Window.projectMin, ready: showsStart)
        guard WorkspaceUIAcceptance.probeFrame(identifier: "pipeline.overview.approve." + phase, in: window) == nil,
              let reason = driver.text("pipeline.overview.dock.reason", in: window),
              reason == driver.text("production.phase.empty", in: window), !reason.contains("missing"), !reason.contains("incomplete") else {
            throw GateBlocked("A new phase offered approval or an artifact error.")
        }
        try driver.visible(["pipeline.overview.dock.continue", "production.direction"], in: window)
    }

    private static func capture(_ name: String, driver: ProductionVisualSourcesDriver, window: NSWindow, phase: String) throws -> [String: Any] {
        try driver.capture(name, target: window)
        return ["name": name, "phase": phase, "header": driver.text("production.phase.header", in: window) ?? "",
                "row": driver.text("pipeline.overview.select." + phase, in: window) ?? "",
                "primary": driver.text("pipeline.overview.dock.continue", in: window) ?? "",
                "approvePresent": WorkspaceUIAcceptance.probeFrame(identifier: "pipeline.overview.approve." + phase, in: window) != nil,
                "reason": driver.text("pipeline.overview.dock.reason", in: window) ?? "",
                "center": driver.text("production.phase.empty", in: window) ?? "", "screenshots": driver.result()["screenshots"] ?? []]
    }

    private final class Runtime: AgentRuntimeAdapter {
        let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: [], providerExtensions: [])
        var state: AgentRuntimeState = .idle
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
