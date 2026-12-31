import AppKit
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

/// The Production dock shows an open question at once, while the workflow's phases still load behind it.
@Suite("Decision dock identity", .serialized)
@MainActor
struct DecisionDockIdentityTests {
    private static let missing = "agent.dialog.missing"
    private static let loaded = "pipeline.overview.dock.status"

    /// The heights at 150 % text in a pane as low as the smallest window leaves.
    private func heights(_ owner: AgentSurfaceState.DockOwner, writesNote: Bool = false, pending: Bool = false,
                         placeholder: Bool = false) -> ProductionDockHeights {
        .resolve(contentHeight: 500, scale: 1.5, owner: owner, writesNote: writesNote, hostDecisionPending: pending,
                 showsPlaceholder: placeholder, reviewsImages: false, viewsImage: false)
    }

    @Test func anOpenNoteOrApprovalLeavesRoomForTheStepsContent() {
        let kept = AppTheme.ComponentSize.productionArtifactMinHeight * 1.5
        #expect(heights(.handover, writesNote: true).maximum == 250)
        #expect(heights(.gateApproval, writesNote: true, pending: true).maximum == 250)
        #expect(heights(.gateApproval, pending: true).maximum == 500 - kept)
        #expect(heights(.dialog, pending: true).maximum == 500 - kept)
        #expect(heights(.handover, writesNote: true, placeholder: true).maximum > 250, "nothing to look at, so the note may grow")
    }

    @Test func theNoteFieldShrinksToTheRoomButNeverBelowItsMinimum() {
        let range = DecisionNoteEditor.lineRange
        #expect(DecisionNoteEditor.visibleLines(room: 0, scale: 1.5) == range.lowerBound...range.lowerBound)
        #expect(DecisionNoteEditor.visibleLines(room: 2000, scale: 1.5) == range)
        let middle = DecisionNoteEditor.visibleLines(room: 130, scale: 1.5).upperBound
        #expect(middle < range.upperBound && middle >= range.lowerBound)
    }

    /// A quick Return after the keyboard moved on belongs to the other field, even before SwiftUI reports the change.
    @Test func returnBelongsToTheNoteOnlyWhileItsOwnFieldIsEdited() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)
        let note = NSTextField(frame: NSRect(x: 20, y: 120, width: 300, height: 40))
        let other = NSTextField(frame: NSRect(x: 20, y: 40, width: 300, height: 40))
        let marker = NSView(frame: note.frame)
        for view in [marker, note, other] { content.addSubview(view) }
        let anchor = NoteFieldAnchor()
        anchor.view = marker
        try #require(window.makeFirstResponder(note))
        let noteEditor = try #require(note.currentEditor())
        #expect(anchor.holds(noteEditor))
        try #require(window.makeFirstResponder(other))
        let otherEditor = try #require(other.currentEditor())
        #expect(!anchor.holds(otherEditor))
    }

    @Test func theOpenQuestionStaysTheSameCardWhenThePhasesFinishLoading() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("decision-dock-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        try openProduction(harness, at: directory.appendingPathComponent("proj", isDirectory: true))
        try harness.editor.agentService.presentDialog(AgentDialog(id: "dock-question", title: "Create a second variant?", symbol: "photo",
            intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [
                AgentDialog.Section(id: "variant", label: "Create a second variant?",
                    kind: .choices(options: [.init(id: "yes", label: "Yes"), .init(id: "no", label: "No")], multiSelect: false), required: true)
            ]))

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: PipelinePanelView(presentation: .dock)
            .environment(harness.editor).environment(\.pipelineAcceptanceProbes, true)
            .frame(maxHeight: .infinity, alignment: .top))
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()

        // The question is on screen before the first load can finish: this test holds the main actor until here.
        let before = try #require(AgentActivityColumnAcceptance.shown(in: host, id: Self.missing).first)
        try #require(AgentActivityColumnAcceptance.shown(in: host, id: Self.loaded).isEmpty)
        let frame = before.convert(before.bounds, to: host)

        for _ in 0..<500 where AgentActivityColumnAcceptance.shown(in: host, id: Self.loaded).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        try #require(!AgentActivityColumnAcceptance.shown(in: host, id: Self.loaded).isEmpty, "The phases never loaded.")
        let after = try #require(AgentActivityColumnAcceptance.shown(in: host, id: Self.missing).first)
        #expect(after === before, "The card was rebuilt when the phases finished loading.")
        #expect(after.convert(after.bounds, to: host) == frame, "The card moved when the phases finished loading.")
    }

    /// The question takes the place of the phase's own, much lower dock: its actions must be on screen without scrolling.
    @Test func aQuestionTallerThanTheDockBeforeItShowsItsActions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("decision-dock-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        try openProduction(harness, at: directory.appendingPathComponent("proj", isDirectory: true))

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ProjectCockpitView(production: true)
            .environment(harness.editor).environment(\.pipelineAcceptanceProbes, true))
        window.contentView = host
        window.orderFront(nil)
        func settle(until ready: () -> Bool) async throws {
            for _ in 0..<500 {
                host.layoutSubtreeIfNeeded()
                if ready() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func dockHeight(_ id: String) -> CGFloat? {
            AgentActivityColumnAcceptance.shown(in: host, id: id).first?.enclosingScrollView?.frame.height
        }
        try await settle { dockHeight(Self.loaded).map { $0 > 0 } == true }
        let before = try #require(dockHeight(Self.loaded), "The phase's own dock never appeared.")

        try harness.editor.agentService.presentDialog(AgentDialog(id: "tall-question", title: "Which scenes return?", symbol: "photo",
            intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [
                AgentDialog.Section(id: "scenes", label: "Which scenes return?",
                    kind: .choices(options: (1...24).map { .init(id: "scene-\($0)", label: "Scene number \($0)") }, multiSelect: false), required: true)
            ]))
        func actionsShown() -> Bool {
            [Self.missing, "agent.dialog.confirm"].allSatisfy { id in
                AgentActivityColumnAcceptance.shown(in: host, id: id).first.map { !$0.bounds.isEmpty && $0.visibleRect.contains($0.bounds) } == true
            }
        }
        try await settle(until: actionsShown)
        let after = try #require(dockHeight(Self.missing), "The question never appeared.")
        #expect(actionsShown(), "The question's actions are cut off: the dock is \(after) pt high, the one before was \(before) pt.")
        #expect(after > before, "The question is not taller than the dock before it, so this test proves nothing.")
    }

    /// With room in the window, a card of three written questions shows the last answer field without scrolling.
    @Test func aQuestionUsesTheFreeHeightOfTheWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("decision-dock-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        try openProduction(harness, at: directory.appendingPathComponent("proj", isDirectory: true))
        try harness.editor.agentService.presentDialog(AgentDialog(id: "three-questions", title: "Settle the story", symbol: "book",
            intro: "A courier brings a parcel back.", costHint: nil, confirmLabel: "Continue", textField: nil,
            sections: ["start", "middle", "end"].map {
                AgentDialog.Section(id: $0, label: "What happens at the \($0)?",
                    kind: .text(multiline: false, offersProposals: true), required: true)
            }))

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 1100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ProjectCockpitView(production: true)
            .environment(harness.editor).environment(\.pipelineAcceptanceProbes, true))
        window.contentView = host
        window.orderFront(nil)
        func field(_ id: String) -> NSView? {
            AgentActivityColumnAcceptance.shown(in: host, id: "agent.dialog.custom.\(id)").first
        }
        func isWhole(_ view: NSView?) -> Bool { view.map { $0.visibleRect.contains($0.bounds) } == true }
        for _ in 0..<500 where !isWhole(field("end")) {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(isWhole(field("start")))
        #expect(isWhole(field("end")), "The last question is cut off although the window has room.")
        #expect(isWhole(AgentActivityColumnAcceptance.shown(in: host, id: Self.missing).first))
    }

    /// At the largest text size the content being judged keeps its height, and long hints take no room from the answers.
    @Test func aLongQuestionLeavesRoomForTheContentAndItsAnswersAtTheLargestTextSize() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("decision-dock-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        try openProduction(harness, at: directory.appendingPathComponent("proj", isDirectory: true))
        try harness.editor.agentService.presentDialog(AgentDialog(id: "long-question", title: "How does the courier's evening end?", symbol: "book",
            intro: nil, costHint: String(repeating: "The answer changes the scenes that follow. ", count: 14), confirmLabel: "Continue",
            textField: nil, sections: [
                AgentDialog.Section(id: "ending", label: "How does the courier's evening end?",
                    kind: .text(multiline: false, offersProposals: true), required: true)
            ]))

        let scale = AppTheme.Typography.largestScale
        let height: CGFloat = 600
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ProjectCockpitView(production: true)
            .environment(harness.editor).environment(\.interfaceScale, scale).environment(\.pipelineAcceptanceProbes, true))
        window.contentView = host
        window.orderFront(nil)
        func shown(_ id: String) -> NSView? { AgentActivityColumnAcceptance.shown(in: host, id: id).first }
        for _ in 0..<500 where shown(Self.missing) == nil || shown("agent.dialog.custom.ending") == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()

        let hint = try #require(shown(Self.missing), "The question never appeared.")
        let dock = try #require(hint.enclosingScrollView)
        let content = height - AppTheme.Layout.workspaceHeaderHeight * scale - AppTheme.BorderWidth.thin - dock.frame.height
        #expect(content >= AppTheme.ComponentSize.productionArtifactMinHeight * scale - 0.5, "Only \(content) pt remain for the content.")
        let answers = try #require(shown("agent.dialog.custom.ending")?.enclosingScrollView, "The hints left no room for the answer.")
        #expect(answers !== dock)
        #expect(answers.frame.height >= AppTheme.ComponentSize.productionDecisionSummaryMinHeight * scale - 0.5,
                "Only \(answers.frame.height) pt remain for the answer.")
        let document = try #require(dock.documentView)
        let actions = hint.convert(hint.bounds, to: document)
        #expect(document.bounds.insetBy(dx: -0.5, dy: -0.5).contains(actions), "The actions at \(actions) lie outside \(document.bounds).")
    }

    /// A long cost note takes no room from the images the user chooses between.
    @Test func aLongCostNoteLeavesTheImageChoiceInView() async throws {
        let home = URL(fileURLWithPath: "/fixture/project")
        let outputs: [GeneratedImageQuestion.Output] = (1...3).map { index in
            .init(image: ProductionImage(id: "image-\(index)", home: home, root: home, path: "media/\(index).png",
                title: "Harbor · view \(index)", group: "Location"), subject: nil)
        }
        var dialog = AgentDialog(id: "image-question", title: "Which images stay?", symbol: "photo", intro: nil,
            costHint: String(repeating: "Regenerating an image asks for your approval first. ", count: 14),
            confirmLabel: "Continue", textField: nil, sections: [], imageBatchID: "batch")
        dialog.generatedImageQuestion = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: outputs)

        let scale = AppTheme.Typography.largestScale
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // About what the dock offers an image question in a window of this size.
        let offered: CGFloat = 240
        let host = NSHostingView(rootView: AgentDialogCard(dialog: dialog, onSubmit: { _ in }, onComplete: {}, onCancel: {})
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(EditorViewModel())
            .environment(\.generationDecisionMaximumHeight, offered)
            .environment(\.interfaceScale, scale)
            .environment(\.pipelineAcceptanceProbes, true))
        window.contentView = host
        window.orderFront(nil)
        func images() -> NSView? { AgentActivityColumnAcceptance.shown(in: host, id: "agent.dialog.images").first }
        for _ in 0..<500 where images() == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let choice = try #require(images()?.enclosingScrollView, "The image choice never appeared.")
        #expect(choice.frame.height >= AppTheme.ComponentSize.productionDecisionSummaryMinHeight * scale - 0.5,
                "Only \(choice.frame.height) pt remain for the images.")
    }

    /// Every image is reached by scrolling the card vertically; the counts and the choice stay outside the scrolling part.
    @Test func reviewImagesWrapIntoTheCardsOwnScroll() async throws {
        let home = URL(fileURLWithPath: "/fixture/project")
        let outputs: [GeneratedImageQuestion.Output] = (1...12).map { index in
            .init(image: ProductionImage(id: "image-\(index)", home: home, root: home, path: "media/\(index).png",
                title: "Harbor · view \(index)", group: "Location"), subject: nil, verdict: .match,
                recommendation: index == 12 ? .init(reason: "Horizon tilts.") : nil)
        }
        var dialog = AgentDialog(id: "image-question", title: "Which images stay?", symbol: "photo", intro: nil,
            costHint: nil, confirmLabel: "Continue", textField: nil, sections: [], imageBatchID: "batch")
        let question = GeneratedImageQuestion(batchID: "batch", projectKey: "project", phase: "bible", outputs: outputs)
        dialog.generatedImageQuestion = question
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let offered: CGFloat = 420
        let host = NSHostingView(rootView: AgentDialogCard(dialog: dialog, preselected: [GeneratedImageQuestion.selectionKey: question.preselected],
                onSubmit: { _ in }, onComplete: {}, onCancel: {})
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(EditorViewModel())
            .environment(\.generationDecisionMaximumHeight, offered)
            .environment(\.pipelineAcceptanceProbes, true))
        window.contentView = host
        window.orderFront(nil)
        func shown(_ id: String) -> AppRelaunchClickProbeView? { AgentActivityColumnAcceptance.shown(in: host, id: id).first }
        for _ in 0..<500 where shown("agent.dialog.images.selected") == nil || shown("agent.dialog.image.suggested.image-12") == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let scroll = try #require(shown("agent.dialog.images")?.enclosingScrollView)
        let suggested = try #require(shown("agent.dialog.image.suggested.image-12"), "The recommended image is not among the first.")
        #expect(suggested.enclosingScrollView === scroll, "The images scroll inside a second area.")
        #expect(suggested.acceptanceText == "Suggested: Horizon tilts.")
        let document = try #require(scroll.documentView)
        #expect(document.frame.width <= scroll.contentView.bounds.width + 0.5)
        #expect(document.frame.height > scroll.contentView.bounds.height)
        for (id, text) in [("summary", "12 images · 1 suggested to regenerate"), ("selected", "Regenerate: Harbor · view 12")] {
            let line = try #require(shown("agent.dialog.images." + id))
            #expect(line.acceptanceText == text)
            #expect(line.enclosingScrollView == nil, "\(id) scrolls away with the images.")
        }
    }

    /// The acceptance expects a decoded picture only of a tile in view; the grid also builds the tiles below the fold.
    @Test func aTileBelowTheFoldIsNotOnScreen() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 334, height: 134), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 334, height: 134))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 334, height: 907))
        let upper = AppRelaunchClickProbeView(frame: NSRect(x: 14, y: 785, width: 306, height: 82))
        let lower = AppRelaunchClickProbeView(frame: NSRect(x: 14, y: 663, width: 306, height: 82))
        document.addSubview(upper)
        document.addSubview(lower)
        scroll.documentView = document
        window.contentView = scroll
        window.orderFront(nil)
        document.scroll(NSPoint(x: 0, y: 773))
        #expect(ProductionGeneratedImagesAcceptance.isOnScreen(upper))
        #expect(!ProductionGeneratedImagesAcceptance.isOnScreen(lower))
        document.scroll(NSPoint(x: 0, y: 640))
        #expect(ProductionGeneratedImagesAcceptance.isOnScreen(lower))
    }

    /// The owner acceptance reads the question from the dock, so the dock must hand out what it shows.
    @Test func theDockHandsOutTheReopenQuestionItShows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("decision-dock-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        defer {
            harness.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: directory)
        }
        try openProduction(harness, at: directory.appendingPathComponent("proj", isDirectory: true))
        let editor = harness.editor
        let root = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let gates = try FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.gatesFile, in: root))
        let approval = GateApproval(phase: "treatment",
            reopen: try PhaseReopenRequest(change: "Follow the singer.", reason: "Her return needs a clearer setup."),
            dataRoot: root, action: .rewind(gatesSHA256: gates, phases: ["treatment"]),
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract)

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: GateApprovalCard(approval: approval, error: nil, isWorking: false,
                                                            onApprove: { _ in }, onDecline: { _ in })
            .environment(editor).environment(\.productionDecisionCompact, true).environment(\.pipelineAcceptanceProbes, true))
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        let line = try #require(AgentActivityColumnAcceptance.shown(in: host, id: "agent.gate.line").first)
        #expect(line.acceptanceText == approval.reopenSummary)
        #expect(line.acceptanceText?.contains("Nothing generated is lost.") == true)
    }

    private func openProduction(_ harness: ToolHarness, at home: URL) throws {
        _ = try harness.openProject(dataRoot: CurrentProductionProjectFixture.create(at: home, name: "demo"))
    }
}
