import AppKit
import NexGenEngine
import SwiftUI

@MainActor
enum AgentActivityAcceptance {
    static func run(evidenceURL: URL, scale: Double) async throws -> [String] {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("AgentResume-\(UUID().uuidString)")
        let chat = home.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let answer = AgentMessage(role: .assistant, blocks: [.text("The brief is approved. Production Design is ready for its look references.")])
        let saved = ChatSession(title: "Production Design references", messages: [answer])
        guard let bytes = ChatSessionStore.encodeSession(saved) else { throw Failure("Could not save resume fixture") }
        try bytes.write(to: chat.appendingPathComponent("\(saved.id.uuidString).json"))
        let runtime = FixtureRuntime()
        var needsAuthentication = false
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { needsAuthentication ? .authenticationRequired : nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) })
        let package = home.appendingPathComponent("Activity.ngv", isDirectory: true)
        _ = try CurrentProductionProjectFixture.create(at: package, name: "Activity")
        let editor = EditorViewModel(agentService: service)
        editor.projectURL = package
        defer { editor.releaseWorkingCopy() }
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw Failure("The activity fixture has no project data root")
        }
        await editor.refreshEngineState()
        guard editor.declaredProductionContract == .current, editor.declaredPluginName == nil,
              editor.hasProductionPipeline, editor.projectState?.nextPhaseName == "project_init" else {
            throw Failure("The activity fixture did not open as a new current production project")
        }
        let phase = try await advanceToProductionDesign(editor: editor)
        let briefPath = root.appendingPathComponent(PipelineLayout.briefFile)
        guard FileManager.default.fileExists(atPath: briefPath.path) else {
            throw Failure("The approved brief is missing from the activity fixture")
        }
        runtime.readPath = briefPath.path
        if let error = service.streamError {
            throw Failure("Opening the activity fixture reported an agent error: \(error.localizedDescription)")
        }
        editor.setWorkspaceFocus(.edit)
        service.loadSessions(from: home)
        guard service.currentSessionId == saved.id, service.messages.map(\.id) == [answer.id] else {
            throw Failure("Reopening the project lost its last answer")
        }
        let statusHost = NSHostingView(rootView: EditorWindowContentView()
            .environment(editor).environment(\.interfaceScale, scale)
            .background(AppTheme.Background.surfaceColor))
        statusHost.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero,
            size: AppTheme.Window.projectMin),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = statusHost
        let controller = EditorWindowController(editorViewModel: editor, window: window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer {
            editor.showsAgentActivity = false
            service.cancelRunningSpend()
            service.cancel()
            window.orderOut(nil)
            window.contentView = nil
        }
        let resultID = "agent.result.\(answer.id.uuidString)"
        try await openActivity(editor: editor, in: window, evidenceURL: evidenceURL, scale: scale)
        try await waitUntil { utilityWindow(resultID) != nil && utilityWindow("agent.stop") == nil }
        try await verifyUtilities(editor: editor, controller: controller, evidenceURL: evidenceURL, scale: scale)
        try await openActivity(editor: editor, in: window, evidenceURL: evidenceURL, scale: scale)
        guard let activityWindow = utilityWindow(resultID), let host = activityWindow.contentView else {
            throw Failure("The status bar did not present the restored activity popover")
        }
        guard let working = editor.workingRoot,
              case .success(let state?) = await CockpitDataService.projectState(projectDir: working,
                declaration: ProjectPackGate.MutationDeclaration(packName: editor.declaredPluginName, binding: editor.declaredPluginBinding,
                    productionContract: editor.declaredProductionContract)),
              !state.phases.isEmpty, state.nextPhaseName == phase else {
            throw Failure("The Pipeline panel cannot read the restored project's state")
        }
        guard editor.workspaceFocus == .production else {
            throw Failure("The restored activity opened in \(editor.workspaceFocus.rawValue) focus instead of production; "
                + "the Sessions menu action must switch to Production before the Workflow sidebar and Pipeline dock checks")
        }
        _ = try? await waitUntil {
            statusHost.layoutSubtreeIfNeeded()
            return resumedDefect(service: service, editorHost: statusHost, activityHost: host, phase: phase, resultID: resultID) == nil
        }
        if let defect = resumedDefect(service: service, editorHost: statusHost, activityHost: host, phase: phase, resultID: resultID) {
            throw Failure(defect)
        }
        let idleStop = visibleProbes("agent.stop", in: host).count
        let restoredAnswerVisible = visibleProbes(resultID, in: host).count == 1
        try await requireLiveStatus(in: host, state: "restored", stops: 0, withdraws: 0, scale: scale)
        var screenshots = [try capture(host, name: "agent-resumed", scale: scale, directory: evidenceURL)]
        guard editor.continueProductionPhase(phase) else {
            throw Failure("Could not start the current phase work order")
        }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return service.isStreaming && service.activityEvents.last?.label == "Reading · brief.yaml"
                && service.currentTaskPhase == phase
                && visibleProbes("agent.stop", in: host).count == 1
                && visibleProbes(resultID, in: host).count == 1
        }
        guard visibleProbes("agent.stop", in: host).first?.acceptanceText == "Stop task" else {
            throw Failure("The streaming action does not name the task")
        }
        try await requireLiveStatus(in: host, state: "streaming task", stops: 1, withdraws: 0, scale: scale)
        let streamingStop = visibleProbes("agent.stop", in: host).count
        let phaseRelease = DispatchSemaphore(value: 0)
        defer { phaseRelease.signal() }
        let phaseTask = Task { @MainActor in
            await editor.pipelinePhaseRunCoordinator.run(projectRoot: root, phase: phase, sourceFilename: nil,
                runner: { _ in
                    guard phaseRelease.wait(timeout: .now() + 15) == .success else {
                        throw Failure("The bounded phase fixture was not released")
                    }
                }, progressRunner: nil, state: editor.pipelinePhaseExecution)
        }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return editor.pipelinePhaseExecution.snapshot?.isRunning == true
                && visibleProbes("agent.stop", in: host).count == 1
                && visibleProbes("agent.stop", in: host).first?.acceptanceText == "Stop agent"
        }
        try await requireLiveStatus(in: host, state: "streaming phase", stops: 1, withdraws: 0, scale: scale)
        screenshots.append(try capture(host, name: "agent-streaming", scale: scale, directory: evidenceURL))
        try await activate("agent.stop", in: activityWindow, evidenceURL: evidenceURL, scale: scale)
        try await waitUntil { !service.isStreaming && service.currentTaskPhase == nil }
        guard editor.pipelinePhaseExecution.snapshot?.isRunning == true,
              editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == phase else {
            throw Failure("Stopping the agent changed the independent canonical phase job")
        }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return visibleProbes("agent.stop", in: host).isEmpty
        }
        phaseRelease.signal()
        guard await phaseTask.value == .completed else { throw Failure("The canonical phase did not complete after its runner was released") }

        let option = SpendOption(modelId: "fixture-image", modelName: "Fixture image",
            target: .init(modelId: "fixture-image", provider: .fal, endpoint: "fixture-only", binding: nil),
            requiresCatalogAvailability: false)
        guard let spendScope = try ToolExecutor(editor: editor).spendPipelineScope(tool: .generateImage, editor: editor),
              spendScope.dataRoot == root, spendScope.phase == phase else {
            throw Failure("The generation tool did not bind the fixture project's execution scope and current phase")
        }
        _ = try service.requestSpendApproval(.init(id: "fixture-spend", recommendedOptionId: option.id,
            options: [option], actionLabel: "Generate image"), origin: .direct, editor: editor,
            pipelineScope: spendScope,
            execute: { _, _ in
                try await Task.sleep(for: .seconds(30))
                return .ok("Fixture complete")
            })
        await service.approveSpendForPhase(option)
        if let refused = service.spendApprovalError { throw Failure("The approved generation did not start: \(refused)") }
        guard let grant = editor.phaseSpendApproval.current, grant.phase == phase, grant.runs.count == 1 else {
            throw Failure("Approving every paid run of \(phase) did not record a phase approval with its first run")
        }
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return service.currentSpendRun != nil && visibleProbes("agent.stop", in: host).count == 1
        }
        guard visibleProbes("agent.stop", in: host).first?.acceptanceText == "Stop generation" else {
            throw Failure("The generation action does not name generation")
        }
        let generationStop = visibleProbes("agent.stop", in: host).count
        try await requireLiveStatus(in: host, state: "generating", stops: 1, withdraws: 1, scale: scale)
        screenshots.append(try capture(host, name: "agent-generating", scale: scale, directory: evidenceURL))
        try await activate("agent.stop", in: activityWindow, evidenceURL: evidenceURL, scale: scale)
        try await waitUntil { service.currentSpendRun == nil }
        guard editor.phaseSpendApproval.current?.id == grant.id else {
            throw Failure("Stopping the generation ended the phase approval instead of leaving it to Withdraw")
        }
        try await activate("phase-approval.withdraw", in: activityWindow, evidenceURL: evidenceURL, scale: scale)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return editor.phaseSpendApproval.current == nil && shownProbes("phase-approval.withdraw", in: host).isEmpty
        }
        editor.showsAgentActivity = false
        try await waitUntil { utilityWindow(resultID) == nil }
        needsAuthentication = true
        guard !editor.continueProductionPhase(phase), editor.showsAgentActivity, !service.isStreaming else {
            throw Failure("Unavailable backend did not reveal recovery without starting a task")
        }
        try await waitUntil { utilityWindow("agent.backend-recovery") != nil }
        FileHandle.standardOutput.write(Data(("SELFTEST_AGENT_ACTIVITY_OK idleStop=\(idleStop) streamingStop=\(streamingStop) "
            + "generationStop=\(generationStop) restoredAnswerVisible=\(restoredAnswerVisible) phase=\(phase)\n").utf8))
        return screenshots
    }

    private static func advanceToProductionDesign(editor: EditorViewModel) async throws -> String {
        try await approve("project_init", editor: editor)
        try PipelineStorySourceWriter.confirmGreenfield(editor: editor)
        let brief = await ToolExecutor(editor: editor).execute(name: "write_brief", args: [
            "mission": "single_release", "target_platform": "Native acceptance film", "aspect_ratio": "16:9",
            "project_mode": "generic", "concept_type": "abstract", "visual_medium": "live_action_realistic",
            "figures": "none", "lyrics_integration": "literal",
        ])
        guard !brief.isError, brief.turnDisposition == .continueTurn else {
            let text = brief.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
            throw Failure("The activity fixture brief was refused: \(text)")
        }
        await editor.refreshEngineState()
        try await approve("brief", editor: editor)
        guard let phase = editor.projectState?.nextPhaseName, phase == "production_design" else {
            throw Failure("The activity fixture did not reach Production Design through its approved phases")
        }
        return phase
    }

    private static func approve(_ phase: String, editor: EditorViewModel) async throws {
        guard let home = editor.workingRoot else { throw Failure("The activity fixture working copy closed") }
        try await NativeGateWriter.approve(projectDir: home, phase: phase, declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract,
            editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator)
        await editor.refreshEngineState()
    }

    private static func resumedDefect(service: AgentService, editorHost: NSView, activityHost: NSView,
                                      phase: String, resultID: String) -> String? {
        if let error = service.streamError {
            return "The restored activity shows an agent error: \(error.localizedDescription)"
        }
        if !visibleProbes("production.core.enroll", in: editorHost).isEmpty {
            return "The restored project offers the legacy production workflow update"
        }
        if visibleProbes("pipeline.overview.select.\(phase)", in: editorHost).count != 1 {
            return "The Workflow sidebar did not load the current \(phase) phase"
        }
        if visibleProbes("pipeline.overview.dock.status", in: editorHost).isEmpty {
            return "The Pipeline dock did not load the project state"
        }
        if !visibleProbes("agent.stop", in: activityHost).isEmpty {
            return "The idle restored activity offers a stop action"
        }
        if visibleProbes(resultID, in: activityHost).count != 1 {
            return "The restored activity does not show its last answer"
        }
        return nil
    }

    // Measured before any reveal: a scroll would hide exactly the clipping this guards against.
    private static func requireLiveStatus(in host: NSView, state: String, stops: Int, withdraws: Int,
                                          scale: Double) async throws {
        _ = try? await waitUntil {
            liveStatusDefect(in: host, state: state, stops: stops, withdraws: withdraws, scale: scale) == nil
        }
        if let defect = liveStatusDefect(in: host, state: state, stops: stops, withdraws: withdraws, scale: scale) {
            throw Failure(defect)
        }
    }

    private static func liveStatusDefect(in host: NSView, state: String, stops: Int, withdraws: Int,
                                         scale: Double) -> String? {
        host.layoutSubtreeIfNeeded()
        // One device pixel absorbs coordinate rounding between the panel and its last row, nothing more.
        let pixel = 1 / max(host.window?.backingScaleFactor ?? 1, 1)
        func windowFrame(_ probe: AppRelaunchClickProbeView) -> NSRect { probe.convert(probe.bounds, to: host) }
        func unclipped(_ probe: AppRelaunchClickProbeView) -> NSRect? {
            let frame = windowFrame(probe)
            guard !probe.bounds.isEmpty, probe.visibleRect.contains(probe.bounds), host.bounds.contains(frame) else { return nil }
            return frame
        }
        func geometry(_ probe: AppRelaunchClickProbeView) -> String {
            "bounds \(NSStringFromRect(probe.bounds)), visible \(NSStringFromRect(probe.visibleRect)), "
                + "in window \(NSStringFromRect(windowFrame(probe))) of \(NSStringFromRect(host.bounds))"
        }
        // Distance below the host's top edge, whichever way the host is flipped.
        func top(_ frame: NSRect) -> CGFloat { host.isFlipped ? frame.minY : host.bounds.maxY - frame.maxY }
        func bottom(_ frame: NSRect) -> CGFloat { host.isFlipped ? frame.maxY : host.bounds.maxY - frame.minY }
        func overlaps(_ first: NSRect, _ second: NSRect) -> Bool {
            let overlap = first.intersection(second)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0
        }
        let titles = shownProbes("agent.live.title", in: host)
        guard titles.count == 1, let title = titles.first else {
            return "The \(state) activity shows \(titles.count) live status titles instead of one"
        }
        guard let titleFrame = unclipped(title) else {
            return "The \(state) live status title is clipped before any scroll: \(geometry(title))"
        }
        let panels = shownProbes("agent.panel", in: host).filter {
            windowFrame($0).contains(NSPoint(x: titleFrame.midX, y: titleFrame.midY))
        }
        guard panels.count == 1, let panelProbe = panels.first else {
            return "The \(state) live status title lies in \(panels.count) activity panels instead of one"
        }
        let panel = windowFrame(panelProbe)
        let panelLimit = panel.insetBy(dx: -pixel, dy: -pixel)
        // Probes of this panel's column; anything pushed past its bottom edge still belongs to it.
        func column(_ id: String) -> [AppRelaunchClickProbeView] {
            shownProbes(id, in: host).filter { windowFrame($0).midX >= panel.minX && windowFrame($0).midX <= panel.maxX }
        }
        func fitted(_ probe: AppRelaunchClickProbeView, _ id: String) -> Result<NSRect, Failure> {
            guard let frame = unclipped(probe), panelLimit.contains(frame) else {
                return .failure(Failure("The \(state) activity \(id) is not fully visible inside its panel "
                    + "\(NSStringFromRect(panel)) before any scroll: \(geometry(probe))"))
            }
            return .success(frame)
        }
        guard panelLimit.contains(titleFrame) else {
            return "The \(state) live status title lies outside its panel \(NSStringFromRect(panel)): \(geometry(title))"
        }
        let utilities = column("agent.utilities")
        guard utilities.count == 1 else {
            return "The \(state) activity header shows \(utilities.count) More actions instead of one"
        }
        for id in ["agent.utilities", "production.activity.close"] {
            for probe in column(id) {
                if case .failure(let failure) = fitted(probe, id) { return failure.message }
            }
        }
        let stopProbes = shownProbes("agent.stop", in: host)
        guard stopProbes.count == stops else {
            return "The \(state) activity shows \(stopProbes.count) stop actions instead of \(stops)"
        }
        let withdrawProbes = shownProbes("phase-approval.withdraw", in: host)
        guard withdrawProbes.count == withdraws else {
            return "The \(state) activity shows \(withdrawProbes.count) phase approval withdraw actions instead of \(withdraws)"
        }
        let signs = shownProbes("phase-approval.sign", in: host)
        guard signs.count == withdraws else {
            return "The \(state) activity shows \(signs.count) phase approval signs instead of \(withdraws)"
        }
        var actions: [(id: String, frame: NSRect)] = []
        for id in ["agent.stop", "agent.open-production", "agent.go-to-decision", "phase-approval.withdraw"] {
            for probe in shownProbes(id, in: host) {
                guard let frame = unclipped(probe) else {
                    return "The \(state) live status action \(id) is not fully visible before any scroll: \(geometry(probe))"
                }
                guard panelLimit.contains(frame) else {
                    return "The \(state) live status action \(id) lies outside its panel \(NSStringFromRect(panel)): \(geometry(probe))"
                }
                actions.append((id, frame))
            }
        }
        var texts: [(name: String, frame: NSRect)] = [("title", titleFrame)]
        for sign in signs {
            switch fitted(sign, "phase approval sign") {
            case .success(let frame): texts.append(("phase approval sign", frame))
            case .failure(let failure): return failure.message
            }
        }
        let titleEnd = ([titleFrame] + actions.filter { $0.id != "phase-approval.withdraw" }.map { $0.frame })
            .map(bottom).max() ?? bottom(titleFrame)
        // A detail, when the state has one, continues the title: its first line needs no scroll and no other status block sits between them.
        let details = column("agent.live.detail")
        guard details.count <= 1 else {
            return "The \(state) activity shows \(details.count) live status details instead of at most one"
        }
        if let detail = details.first {
            let detailFrame = windowFrame(detail)
            // Since macOS 14 visibleRect may extend past the view's own bounds.
            let shownLocal = detail.visibleRect.intersection(detail.bounds)
            let detailShown = detail.convert(shownLocal, to: host)
            // SwiftUI's own rendered line, independent of the font metrics the panel reserves from.
            let line = NSHostingView(rootView: Text(verbatim: "Ag").font(.system(size: AppTheme.Typography.ui * scale)).fixedSize())
            let firstLine = min(detailFrame.height, line.fittingSize.height)
            guard !detail.bounds.isEmpty, !shownLocal.isEmpty, abs(top(detailShown) - top(detailFrame)) <= pixel,
                  detailShown.height >= firstLine - pixel, host.bounds.contains(detailShown), panelLimit.contains(detailShown) else {
                return "The \(state) live status detail's first line is not visible inside its panel "
                    + "\(NSStringFromRect(panel)) before any scroll: \(geometry(detail))"
            }
            guard top(detailFrame) >= titleEnd - pixel else {
                return "The \(state) live status detail \(NSStringFromRect(detailFrame)) starts above the end of its title and actions"
            }
            for probe in column("phase-approval.sign") {
                let middle = (top(windowFrame(probe)) + bottom(windowFrame(probe))) / 2
                if middle > titleEnd, middle < top(detailFrame) {
                    return "The \(state) phase approval sign separates the live status title from its detail: \(geometry(probe))"
                }
            }
            texts.append(("detail", detailShown))
        }
        for text in texts {
            for action in actions where overlaps(text.frame, action.frame) {
                return "The \(state) live status \(text.name) \(NSStringFromRect(text.frame)) overlaps \(action.id) "
                    + "\(NSStringFromRect(action.frame))"
            }
        }
        // The section tabs sit above the live status, one of each, with Activity selected.
        for id in ["agent.activity", "agent.decisions", "agent.diagnostics", "agent.sessions"] {
            let probes = column(id)
            guard probes.count == 1, let probe = probes.first else {
                return "The \(state) activity shows \(probes.count) \(id) tabs instead of one"
            }
            switch fitted(probe, id) {
            case .success(let frame):
                guard bottom(frame) <= top(titleFrame) + pixel else {
                    return "The \(state) \(id) tab is not above the live status title: \(geometry(probe))"
                }
            case .failure(let failure): return failure.message
            }
        }
        guard column("agent.activity").first?.acceptanceText == "selected" else {
            return "The \(state) activity does not show the Activity tab as selected"
        }
        // Reply to the last result stays reachable without scrolling, below every status block; the full transcript lives in Diagnostics.
        guard column("agent.transcript.latest").isEmpty else {
            return "The \(state) activity repeats the transcript's Latest message action"
        }
        var affordances: [(id: String, frame: NSRect)] = []
        for id in ["agent.transcript.reply"] {
            let probes = column(id)
            guard probes.count == 1, let probe = probes.first else {
                return "The \(state) activity shows \(probes.count) \(id) actions instead of one"
            }
            switch fitted(probe, id) {
            case .success(let frame): affordances.append((id, frame))
            case .failure(let failure): return failure.message
            }
        }
        let statusBlocks = texts + actions.map { (name: $0.id, frame: $0.frame) }
        for affordance in affordances {
            for block in statusBlocks where overlaps(affordance.frame, block.frame) {
                return "The \(state) \(affordance.id) \(NSStringFromRect(affordance.frame)) overlaps the status \(block.name) "
                    + "\(NSStringFromRect(block.frame))"
            }
        }
        // The whole composer dock, including its bottom inset, ends inside the panel.
        let composers = column("agent.composer")
        guard composers.count == 1, let composer = composers.first else {
            return "The \(state) activity shows \(composers.count) composers instead of one"
        }
        let dock = windowFrame(composer)
        var composerParts: [(id: String, frame: NSRect)] = []
        for id in ["agent.composer", "agent.task.choose", "agent.composer.input", "agent.composer.send"] {
            let parts = id == "agent.composer" ? [composer]
                : column(id).filter { dock.contains(NSPoint(x: windowFrame($0).midX, y: windowFrame($0).midY)) }
            for probe in parts {
                switch fitted(probe, id) {
                case .success(let frame): composerParts.append((id, frame))
                case .failure(let failure): return failure.message
                }
            }
        }
        for part in composerParts {
            for block in statusBlocks + affordances.map({ (name: $0.id, frame: $0.frame) })
                where overlaps(part.frame, block.frame) {
                return "The \(state) \(part.id) \(NSStringFromRect(part.frame)) overlaps \(block.name) "
                    + "\(NSStringFromRect(block.frame))"
            }
        }
        return nil
    }

    private static func verifyUtilities(editor: EditorViewModel, controller: EditorWindowController,
                                        evidenceURL: URL, scale: Double) async throws {
        guard let statusWindow = controller.window else { throw Failure("The editor window is unavailable") }
        // Each section replaces the Activity tab inside the same panel; the Activity tab brings the live status back.
        for (utility, content) in [("sessions", "agent.sessions.new"), ("decisions", "agent.decisions.list"),
                                   ("diagnostics", "agent.diagnostics.transcript")] {
            let tab = "agent.\(utility)"
            try await openActivity(editor: editor, in: statusWindow, evidenceURL: evidenceURL, scale: scale)
            guard let window = utilityWindow("agent.live.title"), let flyout = window.contentView else {
                throw Failure("The activity flyout cannot open \(utility)")
            }
            if utility == "sessions" {
                try await requireLiveStatus(in: flyout, state: "restored edit-focus", stops: 0, withdraws: 0, scale: scale)
            }
            try await activate(tab, in: window, evidenceURL: evidenceURL, scale: scale)
            try await waitUntil { utilityWindow(content) != nil && utilityWindow("agent.live.title") == nil }
            guard let presented = utilityWindow(content), presented === window,
                  let selected = presented.contentView.flatMap({ visibleProbes(tab, in: $0).first }),
                  selected.acceptanceText == "selected" else {
                throw Failure("The activity panel did not show \(utility) in its own selected tab")
            }
            try await activate("agent.activity", in: presented, evidenceURL: evidenceURL, scale: scale)
            try await waitUntil { utilityWindow(content) == nil && utilityWindow("agent.live.title") != nil }
        }
        editor.showsAgentActivity = false
        try await waitUntil { utilityWindow("agent.sessions") == nil && utilityWindow("agent.sessions.new") == nil }
        statusWindow.makeKeyAndOrderFront(nil)
        guard NSApp.sendAction(#selector(EditorWindowController.showAgentConversationHistory(_:)),
            to: controller, from: nil) else {
            throw Failure("The Sessions menu action was not handled by the editor window")
        }
        try await waitUntil { utilityWindow("agent.sessions.new") != nil }
        guard let history = utilityWindow("agent.sessions.new"),
              history.contentView.flatMap({ visibleProbes("agent.sessions", in: $0).first })?.acceptanceText == "selected" else {
            throw Failure("The Sessions menu action did not open the Sessions tab from the closed flyout")
        }
        try await activate("agent.activity", in: history, evidenceURL: evidenceURL, scale: scale)
        try await waitUntil { utilityWindow("agent.sessions.new") == nil && !editor.agentConversationHistoryPresented }
    }

    // production.ai toggles, so an open panel is detected by its state and pinned title, never clicked shut.
    private static func openActivity(editor: EditorViewModel, in window: NSWindow, evidenceURL: URL, scale: Double) async throws {
        if !editor.showsAgentActivity {
            try await activate("production.ai", in: window, evidenceURL: evidenceURL, scale: scale)
        }
        try await waitUntil { editor.showsAgentActivity && utilityWindow("agent.live.title") != nil }
    }

    private static func activate(_ identifier: String, in window: NSWindow, evidenceURL: URL, scale: Double) async throws {
        var stage = "window activation"
        do {
            window.makeKeyAndOrderFront(nil)
            try await waitUntil { window.isVisible && window.isKeyWindow && !window.ignoresMouseEvents }
            stage = "control layout"
            guard await WorkspaceUIAcceptance.revealProbe(identifier, in: window) else {
                throw Failure("The control did not settle with its full click area inside the window")
            }
            stage = "native click"
            if let reason = WorkspaceUIAcceptance.click(identifier: identifier, in: window) {
                throw Failure(reason)
            }
        } catch {
            let root = window.contentView
            let probe = root.flatMap { WorkspaceUIAcceptance.findProbe(in: $0, identifier: identifier) }
            let screenshot = root.flatMap {
                try? capture($0, name: "agent-control-failed", scale: scale, directory: evidenceURL)
            }
            let diagnostic: [String: Any] = ["event": "agent-activity-control-diagnostic", "scale": scale,
                "controlID": identifier, "stage": stage, "reason": error.localizedDescription,
                "windowVisible": window.isVisible, "windowKey": window.isKeyWindow,
                "windowNumber": window.windowNumber, "keyWindowNumber": NSApp.keyWindow?.windowNumber ?? -1,
                "windowBounds": root.map { NSStringFromRect($0.bounds) } ?? "unavailable",
                "probeFound": probe != nil, "probeHidden": probe?.isHiddenOrHasHiddenAncestor ?? true,
                "probeFrameInWindow": probe.map { NSStringFromRect($0.convert($0.bounds, to: nil)) } ?? "unavailable",
                "probeVisibleRect": probe.map { NSStringFromRect($0.visibleRect) } ?? "unavailable",
                "screenshot": screenshot ?? "unavailable"]
            if let data = try? JSONSerialization.data(withJSONObject: diagnostic, options: [.sortedKeys]) {
                FileHandle.standardOutput.write(data + Data([10]))
            }
            throw Failure("The native control \(identifier) failed during \(stage): \(error.localizedDescription)")
        }
    }

    private static func utilityWindow(_ identifier: String) -> NSWindow? {
        NSApp.windows.first { window in
            guard window.isVisible, let content = window.contentView else { return false }
            return !visibleProbes(identifier, in: content).isEmpty
        }
    }

    private static func visibleProbes(_ id: String, in view: NSView) -> [AppRelaunchClickProbeView] {
        var found: [AppRelaunchClickProbeView] = []
        if let probe = view as? AppRelaunchClickProbeView, probe.identifier?.rawValue == id,
           !probe.isHiddenOrHasHiddenAncestor, !probe.visibleRect.isEmpty,
           probe.window?.isVisible == true {
            found.append(probe)
        }
        return found + view.subviews.flatMap { visibleProbes(id, in: $0) }
    }

    private static func shownProbes(_ id: String, in view: NSView) -> [AppRelaunchClickProbeView] {
        var found: [AppRelaunchClickProbeView] = []
        if let probe = view as? AppRelaunchClickProbeView, probe.identifier?.rawValue == id,
           !probe.isHiddenOrHasHiddenAncestor, probe.window?.isVisible == true {
            found.append(probe)
        }
        return found + view.subviews.flatMap { shownProbes(id, in: $0) }
    }

    private static func capture(_ view: NSView, name: String, scale: Double, directory: URL) throws -> String {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Could not capture agent state") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let bytes = bitmap.representation(using: .png, properties: [:]) else { throw Failure("Could not encode agent state") }
        let filename = "scale-\(Int((scale * 100).rounded()))-\(name).png"
        try bytes.write(to: directory.appendingPathComponent(filename), options: .atomic)
        return filename
    }

    private static func waitUntil(_ ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while clock.now < deadline {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure("The native agent state did not settle")
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private final class FixtureRuntime: AgentRuntimeAdapter {
        let descriptor = AgentBackend.claudeCode.runtimeDescriptor(toolNames: [], providerExtensions: [])
        var readPath = ""
        private(set) var state: AgentRuntimeState = .idle
        private var continuation: AsyncStream<AgentRuntimeEventEnvelope>.Continuation?

        func start(_ request: AgentRuntimeSessionRequest) throws { state = .ready(sessionID: request.sessionID) }
        func resume(_ request: AgentRuntimeSessionRequest) throws { try start(request) }

        func send(_ request: AgentRuntimeTurnRequest) throws -> AsyncStream<AgentRuntimeEventEnvelope> {
            let pair = AsyncStream<AgentRuntimeEventEnvelope>.makeStream()
            continuation = pair.continuation
            state = .running(sessionID: request.sessionID, turnID: request.turnID)
            let input = try JSONSerialization.data(withJSONObject: ["file_path": readPath])
            continuation?.yield(.init(sessionID: request.sessionID, turnID: request.turnID,
                event: .toolCall(messageID: "fixture", id: "fixture-read", name: "Read",
                    inputJSON: String(decoding: input, as: UTF8.self))))
            return pair.stream
        }

        func cancel(sessionID: UUID) {
            continuation?.finish()
            continuation = nil
            state = .ready(sessionID: sessionID)
        }

        func end(sessionID: UUID) {
            cancel(sessionID: sessionID)
            state = .ended(sessionID: sessionID)
        }
    }
}
