import AppKit
import Foundation
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Production shown surface")
struct ProductionShownSurfaceTests {
    @MainActor
    private final class Shown { var work = false }

    @Test("a surface that shows the running work says so, and only then the dock gives way")
    func onlyAShownWorkingStateHidesTheDock() async throws {
        func shows(_ view: some View) async throws -> Bool {
            let shown = Shown()
            let host = NSHostingView(rootView: view.frame(width: 640, height: 480)
                .onPreferenceChange(PhaseWorkShownKey.self) { shown.work = $0 })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            window.orderFront(nil)
            for _ in 0..<100 where !shown.work {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            return shown.work
        }
        _ = NSApplication.shared
        let running = PhaseWorkActivity(phase: "storyboard", source: .agent, step: "Drafting scenes", startedAt: .now, canStop: true)
        let editor = EditorViewModel()
        #expect(try await shows(PhaseWorkingView(work: running).environment(editor)))
        #expect(try await shows(PhaseWorkingBanner(work: running).environment(editor)))
        // Beside a surface that says nothing the announcement survives.
        #expect(try await shows(VStack { PhaseWorkingBanner(work: running); Text("Saved result") }.environment(editor)))
    }

    @Test("Prepare names the input reading instead of a generic action")
    func prepareNamesTheInputReading() {
        #expect(AgentReviewProgressView.busyReason(readingInputs: true, hasRunningJobs: true) == AgentReviewProgressView.readingInputsText)
        #expect(AgentReviewProgressView.busyReason(readingInputs: false, hasRunningJobs: true)?.contains("production action") == true)
        #expect(AgentReviewProgressView.busyReason(readingInputs: false, hasRunningJobs: false) == nil)
    }

    @Test("the Brief's open edits are answered before the phases load")
    func briefEditsDoNotWaitForTheLoad() {
        func phase(loaded: String?, known: String?, selected: String? = nil, decision: Bool = true) -> String? {
            PipelinePanelView.dockPhase(loaded: loaded, known: known, selected: selected, gate: nil, hasHostDecision: decision)
        }
        #expect(phase(loaded: nil, known: "brief") == "brief")
        #expect(phase(loaded: "treatment", known: "brief") == "treatment")
        #expect(phase(loaded: "treatment", known: nil, selected: "brief") == "treatment")
        #expect(phase(loaded: "treatment", known: nil, selected: "brief", decision: false) == "brief")
        #expect(phase(loaded: nil, known: nil) == nil)
    }

    @Test("an AI request that is ready for approval stays as quiet as the phase's own dock")
    func readyApprovalNeedsNoLine() {
        func line(failure: String? = nil, reopen: String? = nil, blocked: Bool = false, waiting: String? = nil, facts: [String] = []) -> String? {
            GateApprovalCard.compactLine(failure: failure, reopenSummary: reopen, isBlocked: blocked, waiting: waiting, facts: facts)?.text
        }
        #expect(line() == nil)
        #expect(line(facts: ["Unchanged.", "Two sketches unused."]) == "Unchanged.\nTwo sketches unused.")
        #expect(line(waiting: "Checking…", facts: ["Unchanged."]) == "Checking…")
        #expect(line(blocked: true) == "Finish the running phase before approving.")
        #expect(line(failure: "Refused", reopen: "Why", blocked: true) == "Refused")
    }

    @Test("an empty Treatment keeps its surface with Let AI Write It")
    func emptyTreatmentKeepsItsWayOn() {
        func replaced(_ phase: String, _ status: PipelinePhasePresentation, _ tab: CockpitTab, pack: Bool = false) -> Bool {
            ProductionCenterContent.replacesSurface(phase: phase, status: status, tab: tab, showsPackSurface: pack)
        }
        #expect(!replaced("treatment", .notStarted, .treatment))
        #expect(replaced("treatment", .unreadable, .treatment))
        #expect(replaced("treatment", .notStarted, .treatment, pack: true))
        #expect(replaced("script", .notStarted, .script))
        #expect(!replaced("render_review", .notStarted, .renderReview))
        #expect(!replaced("brief", .unreadable, .story))
        #expect(!replaced("script", .ready, .script))
    }

    @Test("only the shown Storyboard in Production can offer approval")
    func storyboardReviewRequiresVisibleDocument() async throws {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("shown-surface-\(UUID().uuidString).ngv", isDirectory: true)
        let editor = EditorViewModel()
        defer {
            editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: package)
        }
        try Fixtures.prepareProjectPackage(at: package)
        _ = try ProjectScaffold.initProject(home: package, name: "shown-surface")
        editor.projectURL = package
        await editor.refreshEngineState()

        editor.revealReviewSurface(for: "storyboard")
        #expect(editor.shownProductionPhase == "storyboard")
        #expect(!editor.offersReviewSurface(for: "storyboard"))

        for workspace in [EditorViewModel.WorkspaceFocus.edit, .media] {
            editor.setWorkspaceFocus(workspace)
            #expect(editor.productionSelectedPhase == "storyboard")
            #expect(editor.cockpitTab == .storyboard)
            #expect(editor.offersReviewSurface(for: "storyboard"))
            editor.revealReviewSurface(for: "storyboard")
            #expect(editor.workspaceFocus == .production)
            #expect(!editor.offersReviewSurface(for: "storyboard"))
        }

        editor.cockpitTab = .project
        editor.cockpitPackSurfaceID = nil
        #expect(editor.productionSelectedPhase == "storyboard")
        #expect(editor.shownProductionPhase == nil)
        #expect(editor.offersReviewSurface(for: "storyboard"))

        editor.revealReviewSurface(for: "storyboard")
        #expect(!editor.offersReviewSurface(for: "storyboard"))
    }
}
