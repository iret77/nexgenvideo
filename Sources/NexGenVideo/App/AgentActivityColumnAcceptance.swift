import AppKit
import NexGenEngine
import SwiftUI

/// Activity cards in the Production inspector column: no text clipped, cut or broken in a word, none under a button.
@MainActor
enum AgentActivityColumnAcceptance {
    typealias Failure = AgentActivityAcceptance.Failure

    /// The reported Audio Analysis result: rows with and without a state glyph, wrapped values and notes.
    static let summaryJSON = #"{"title":"Audio analysed","outcome":"done","facts":["#
        + #"{"kind":"track","label":"Track","value":"claude-mouse.mp3","state":"ok"},"#
        + #"{"kind":"title","label":"Title","value":"Claude Mouse","state":"info","note":"aus Projekt- und Dateiname"},"#
        + #"{"kind":"structure","label":"2. Refrain","value":"Beginn 110,96 s","state":"info","note":"nur über Lyrics belegt"},"#
        + #"{"kind":"key","label":"Tonart","value":"G# major","state":"ok"},"#
        + #"{"kind":"tempo","label":"Tempo","value":"112 BPM","state":"attention","note":"aus Beat-Raster geschätzt"}]}"#
    static let factCount = 5
    /// The runner reports the zero-based index of the stage it entered.
    static let stageReport = (completed: 5, total: 7)

    private static let factPrefix = "agent.result.fact."
    private static let cards = ["agent.card.live", "agent.card.decision", "agent.card.result"]
    private static let buttons = ["agent.stop", "agent.go-to-decision", "agent.open-production"]
    private static let tolerance: CGFloat = 1

    static func run(evidenceURL: URL, scale: Double) async throws -> [String] {
        var screenshots: [String] = []
        try await withFixture(scale: scale) { fixture in
            guard fixture.editor.continueProductionPhase(fixture.phase) else {
                throw Failure("Could not start the current phase work order")
            }
            try await AgentActivityAcceptance.waitUntil {
                fixture.service.isStreaming && fixture.service.currentTaskPhase == fixture.phase
            }
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            let phaseTask = Task { @MainActor in
                await fixture.editor.pipelinePhaseRunCoordinator.run(projectRoot: fixture.root, phase: fixture.phase,
                    sourceFilename: nil, runner: { _ in
                        guard release.wait(timeout: .now() + 120) == .success else {
                            throw Failure("The bounded phase fixture was not released")
                        }
                    }, progressRunner: nil, state: fixture.editor.pipelinePhaseExecution)
            }
            try await AgentActivityAcceptance.waitUntil {
                fixture.editor.pipelinePhaseExecution.snapshot?.isRunning == true
            }
            guard let runID = fixture.editor.pipelinePhaseExecution.snapshot?.runID,
                  let stage = AgentStageProgress(completed: stageReport.completed, total: stageReport.total) else {
                throw Failure("The phase fixture has no running snapshot")
            }
            fixture.editor.pipelinePhaseExecution.update(runID: runID, progress: PhaseProgress(stageID: "measure_structure",
                completedUnitCount: stageReport.completed, totalUnitCount: stageReport.total))
            // While work runs, the finished result is one collapsed Earlier row; the live card is the only framed card.
            screenshots += try await check(fixture, state: "running phase", scale: scale, evidenceURL: evidenceURL,
                showsResultCard: false) { host in
                let stops = shown(in: host, id: "agent.stop")
                let stages = shown(in: host, id: "agent.live.stage")
                let earlier = allShown(in: host).filter {
                    $0.identifier?.rawValue.hasPrefix("agent.earlier.") == true && $0.identifier?.rawValue != "agent.earlier.title"
                }
                return shown(in: host, id: "agent.card.live").count == 1
                    && stops.count == 1 && stops.first?.acceptanceText == "Stop agent"
                    && stages.count == 1 && stages.first?.acceptanceText == stage.label
                    && shown(in: host, id: "agent.earlier.title").map(\.acceptanceText) == ["Audio analysed"]
                    // The disclosure alone, collapsed: an open row would add its fact rows here.
                    && earlier.map(\.acceptanceText) == ["collapsed"]
            }
            fixture.editor.pipelinePhaseExecution.update(runID: runID, progress: PhaseProgress(stageID: "measure_structure",
                completedUnitCount: stageReport.completed, totalUnitCount: stageReport.total), at: Date().addingTimeInterval(-70))
            try await AgentActivityAcceptance.waitUntil {
                shown(in: fixture.host, id: "agent.activity.state").map(\.acceptanceText) == ["quiet"]
                    && shown(in: fixture.host, id: "agent.activity.disclosure").first?.acceptanceText == "collapsed"
            }
            screenshots.append(try AgentActivityAcceptance.capture(fixture.host, name: "agent-column-stale-with-closed-activity",
                scale: scale, directory: evidenceURL))
            fixture.service.cancel()
            release.signal()
            _ = await phaseTask.value
        }
        try await withFixture(scale: scale) { fixture in
            let option = SpendOption(modelId: "fixture-image", modelName: "Fixture image",
                target: .init(modelId: "fixture-image", provider: .fal, endpoint: "fixture-only", binding: nil),
                requiresCatalogAvailability: false)
            guard let scope = try ToolExecutor(editor: fixture.editor).spendPipelineScope(tool: .generateImage,
                editor: fixture.editor), scope.phase == fixture.phase else {
                throw Failure("The generation tool did not bind the fixture project's current phase")
            }
            _ = try fixture.service.requestSpendApproval(.init(id: "fixture-column-spend", recommendedOptionId: option.id,
                options: [option], actionLabel: "Generate image"), origin: .direct, editor: fixture.editor,
                pipelineScope: scope, execute: { _, _ in .ok("Fixture complete") })
            screenshots += try await check(fixture, state: "open decision", scale: scale, evidenceURL: evidenceURL) { host in
                shown(in: host, id: "agent.card.decision").count == 1 && shown(in: host, id: "agent.go-to-decision").count == 1
                    && shown(in: host, id: "agent.decision.detail").count == 1
            }
        }
        return screenshots
    }

    /// Geometry defects of the activity cards in `host`, empty when every card reads cleanly.
    static func defects(in host: NSView, scale: Double) -> [String] {
        host.layoutSubtreeIfNeeded()
        let probes = allShown(in: host)
        func frame(_ probe: AppRelaunchClickProbeView) -> NSRect { probe.convert(probe.bounds, to: host) }
        func named(_ id: String) -> [AppRelaunchClickProbeView] { probes.filter { $0.identifier?.rawValue == id } }
        func top(_ rect: NSRect) -> CGFloat { host.isFlipped ? rect.minY : host.bounds.maxY - rect.maxY }
        func bottom(_ rect: NSRect) -> CGFloat { host.isFlipped ? rect.maxY : host.bounds.maxY - rect.minY }
        func inside(_ inner: NSRect, _ outer: NSRect) -> Bool { outer.insetBy(dx: -tolerance, dy: -tolerance).contains(inner) }
        func overlaps(_ first: NSRect, _ second: NSRect) -> Bool {
            let overlap = first.intersection(second)
            return !overlap.isNull && overlap.width > tolerance && overlap.height > tolerance
        }
        var problems: [String] = []
        let cardFrames = cards.flatMap { id in named(id).map { (id: id, frame: frame($0)) } }
        for card in cardFrames where card.frame.minX < -tolerance || card.frame.maxX > host.bounds.width + tolerance {
            problems.append("\(card.id) \(NSStringFromRect(card.frame)) leaves the column width \(host.bounds.width)")
        }
        let buttonFrames = buttons.flatMap { id in named(id).map { (id: id, frame: frame($0)) } }
        for button in buttonFrames where !cardFrames.contains(where: { inside(button.frame, $0.frame) }) {
            problems.append("\(button.id) \(NSStringFromRect(button.frame)) is clipped by its card")
        }
        var specs: [TextSpec] = [
            .init(id: "agent.live.title", size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold),
            .init(id: "agent.live.stage", size: AppTheme.Typography.ui, maxLines: 1, mayTruncate: true),
            .init(id: "agent.live.detail", size: AppTheme.Typography.ui, maxLines: 2),
            .init(id: "agent.decision.title", size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold),
            .init(id: "agent.decision.detail", size: AppTheme.Typography.ui, maxLines: 2),
            .init(id: "agent.result.title", size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold),
            .init(id: "agent.result.eyebrow", size: AppTheme.Typography.metadata, maxLines: 1),
        ]
        let rows = probes.compactMap { probe -> (index: Int, id: String, frame: NSRect)? in
            guard let id = probe.identifier?.rawValue, id.hasPrefix(factPrefix),
                  let index = Int(id.dropFirst(factPrefix.count)) else { return nil }
            return (index, id, frame(probe))
        }.sorted { $0.index < $1.index }
        for row in rows {
            specs.append(.init(id: "\(row.id).label", size: AppTheme.FontSize.sm))
            let value = named("\(row.id).value").first?.acceptanceText ?? ""
            specs.append(.init(id: "\(row.id).value", size: AppTheme.FontSize.sm,
                mayTruncate: AgentResultFactRow.keepsValueOnOneLine(value)))
            specs.append(.init(id: "\(row.id).note", size: AppTheme.Typography.metadata))
        }
        let lineHeight = measure("Ag", size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.regular, scale: scale).height
        for spec in specs {
            for probe in named(spec.id) {
                let rect = frame(probe)
                let text = probe.acceptanceText ?? ""
                let name = "\(spec.id) \"\(text)\" \(NSStringFromRect(rect))"
                guard let card = cardFrames.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }) else {
                    problems.append("\(name) lies outside every card")
                    continue
                }
                if !inside(rect, card.frame) { problems.append("\(name) is clipped by \(card.id)") }
                for button in buttonFrames where overlaps(rect, button.frame) {
                    problems.append("\(name) overlaps \(button.id) \(NSStringFromRect(button.frame))")
                }
                let line = measure("Ag", size: spec.size, weight: spec.weight, scale: scale).height
                let lines = Int((rect.height / line).rounded())
                // The live card's title keeps two lines; the decision title may wrap further.
                let maxLines = spec.id == "agent.live.title" && card.id == "agent.card.live" ? 2 : spec.maxLines
                if lines <= 1 {
                    if !spec.mayTruncate, rect.width < measure(text, size: spec.size, weight: spec.weight, scale: scale).width - tolerance {
                        problems.append("\(name) is cut off on one line")
                    }
                } else {
                    if let maxLines, lines > maxLines { problems.append("\(name) takes \(lines) lines instead of at most \(maxLines)") }
                    // A line may break between words and after a hyphen (Unicode line breaking), so a hyphenated
                    // compound such as "Beat-Raster" wraps between its parts without breaking a word.
                    let longest = text.replacingOccurrences(of: "-", with: "- ").split(whereSeparator: \.isWhitespace)
                        .map { measure(String($0), size: spec.size, weight: spec.weight, scale: scale).width }.max() ?? 0
                    if longest > rect.width + tolerance { problems.append("\(name) wraps inside a word") }
                }
            }
        }
        let resultCard = cardFrames.first { $0.id == "agent.card.result" }?.frame
        var previousBottom: CGFloat?
        for row in rows {
            let name = "\(row.id) \(NSStringFromRect(row.frame))"
            if let resultCard, !inside(row.frame, resultCard) { problems.append("\(name) is clipped by the result card") }
            if let previousBottom, top(row.frame) < previousBottom - tolerance {
                problems.append("\(name) overlaps the row above it")
            }
            previousBottom = bottom(row.frame)
            let parts = ["label", "value", "note"].flatMap { part in named("\(row.id).\(part)").map { (part, frame($0)) } }
            for (part, rect) in parts where !inside(rect, row.frame) {
                problems.append("\(name): its \(part) \(NSStringFromRect(rect)) is drawn outside the row")
            }
            for (index, first) in parts.enumerated() {
                for second in parts.dropFirst(index + 1) where overlaps(first.1, second.1) {
                    problems.append("\(name): its \(first.0) overlaps its \(second.0)")
                }
            }
            if let label = parts.first(where: { $0.0 == "label" })?.1, top(label) - top(row.frame) > lineHeight / 2 {
                problems.append("\(name): its label starts \(top(label) - top(row.frame)) pt below the row's top")
            }
        }
        return problems
    }

    static func factRows(in view: NSView) -> Int {
        allShown(in: view).filter { probe in
            guard let id = probe.identifier?.rawValue, id.hasPrefix(factPrefix) else { return false }
            return Int(id.dropFirst(factPrefix.count)) != nil
        }.count
    }

    static func shown(in view: NSView, id: String) -> [AppRelaunchClickProbeView] {
        allShown(in: view).filter { $0.identifier?.rawValue == id }
    }

    private struct TextSpec {
        let id: String
        let size: CGFloat
        var weight: Font.Weight = AppTheme.FontWeight.regular
        var maxLines: Int?
        var mayTruncate = false
    }

    private struct Fixture {
        let service: AgentService
        let editor: EditorViewModel
        let root: URL
        let phase: String
        let host: NSHostingView<AnyView>
        let window: NSWindow
    }

    /// SwiftUI's own single-line size of `text`, independent of the font metrics a view reserves.
    private static func measure(_ text: String, size: CGFloat, weight: Font.Weight, scale: Double) -> CGSize {
        NSHostingView(rootView: Text(verbatim: text).font(.system(size: size * scale, weight: weight)).fixedSize()).fittingSize
    }

    // Layouts that measure variants can keep an unused probe; only placed, unhidden ones count.
    private static func allShown(in view: NSView) -> [AppRelaunchClickProbeView] {
        var found: [AppRelaunchClickProbeView] = []
        if let probe = view as? AppRelaunchClickProbeView, !probe.isHiddenOrHasHiddenAncestor, !probe.bounds.isEmpty {
            found.append(probe)
        }
        return found + view.subviews.flatMap { allShown(in: $0) }
    }

    private static func check(_ fixture: Fixture, state: String, scale: Double, evidenceURL: URL,
                              showsResultCard: Bool = true, ready: (NSView) -> Bool) async throws -> [String] {
        var screenshots: [String] = []
        for (name, width) in [("minimum", AppTheme.Layout.productionInspectorMin),
                              ("default", AppTheme.Layout.productionInspectorDefault)] {
            fixture.window.setContentSize(NSSize(width: width, height: AppTheme.Window.projectMin.height))
            let host = fixture.host
            do {
                try await AgentActivityAcceptance.waitUntil {
                    host.layoutSubtreeIfNeeded()
                    return abs(host.bounds.width - width) < tolerance && ready(host)
                        && shown(in: host, id: "agent.card.result").count == (showsResultCard ? 1 : 0)
                        && factRows(in: host) == (showsResultCard ? factCount : 0)
                }
            } catch {
                _ = try? AgentActivityAcceptance.capture(host, name: "agent-column-\(state.replacingOccurrences(of: " ", with: "-"))-\(name)-missing",
                    scale: scale, directory: evidenceURL)
                throw Failure(showsResultCard
                    ? "The \(state) activity at the \(name) inspector width did not show its cards and \(factCount) result rows"
                    : "The \(state) activity at the \(name) inspector width did not show its live card with the result collapsed under Earlier")
            }
            // Cards settle after measuring their width; the last layout is the one judged.
            _ = try? await AgentActivityAcceptance.waitUntil { defects(in: host, scale: scale).isEmpty }
            let problems = defects(in: host, scale: scale)
            let file = try AgentActivityAcceptance.capture(host,
                name: "agent-column-\(state.replacingOccurrences(of: " ", with: "-"))-\(name)", scale: scale, directory: evidenceURL)
            screenshots.append(file)
            if !problems.isEmpty {
                throw Failure("The \(state) activity at the \(name) inspector width (\(Int(width)) pt): "
                    + problems.joined(separator: "; "))
            }
        }
        return screenshots
    }

    private static func withFixture(scale: Double, _ body: @MainActor (Fixture) async throws -> Void) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("AgentColumn-\(UUID().uuidString)")
        let chat = home.appendingPathComponent(ChatSessionStore.dirName)
        try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let summaryID = "fixture-column-summary"
        let answer = AgentMessage(role: .assistant, blocks: [.text("Audio analysis is complete."),
            .toolUse(id: summaryID, name: "mcp__nexgen__" + ToolName.showResultSummary.rawValue, inputJSON: summaryJSON)])
        let shownResult = AgentMessage(role: .user, blocks: [.toolResult(toolUseId: summaryID, content: [.text("Shown")], isError: false)])
        let saved = ChatSession(title: "Audio analysis", messages: [answer, shownResult])
        guard let bytes = ChatSessionStore.encodeSession(saved) else { throw Failure("Could not save the column fixture") }
        try bytes.write(to: chat.appendingPathComponent("\(saved.id.uuidString).json"))
        let runtime = AgentActivityAcceptance.FixtureRuntime()
        let service = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
            runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil },
            runtimeHostContextOverride: { .hostOwned(tools: []) })
        let package = home.appendingPathComponent("Column.ngv", isDirectory: true)
        _ = try CurrentProductionProjectFixture.create(at: package, name: "Column")
        let editor = EditorViewModel(agentService: service)
        editor.projectURL = package
        defer { editor.releaseWorkingCopy() }
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw Failure("The column fixture has no project data root")
        }
        await editor.refreshEngineState()
        let phase = try await AgentActivityAcceptance.advanceToProductionDesign(editor: editor)
        runtime.readPath = root.appendingPathComponent(PipelineLayout.briefFile).path
        service.loadSessions(from: home)
        guard AgentTranscriptProjection.lastResult(messages: service.messages, isStreaming: false)?
            .summary?.facts.count == factCount else {
            throw Failure("The column fixture's last result does not carry its \(factCount) checked facts")
        }
        editor.setWorkspaceFocus(.production)
        editor.showsAgentActivity = true
        let host = NSHostingView(rootView: AnyView(ProductionInspectorView()
            .environment(editor).environment(\.interfaceScale, scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.Background.surfaceColor)))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: AppTheme.Layout.productionInspectorMin,
            height: AppTheme.Window.projectMin.height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            editor.showsAgentActivity = false
            service.cancelRunningSpend()
            service.cancel()
            window.orderOut(nil)
            window.contentView = nil
        }
        try await body(Fixture(service: service, editor: editor, root: root, phase: phase, host: host, window: window))
    }
}
