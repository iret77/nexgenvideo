import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Production shown surface")
struct ProductionShownSurfaceTests {
    @Test("only surfaces that show a running phase themselves hide the dock")
    func workingStateBelongsToPhaseSurfaces() {
        for tab in [CockpitTab.project, .review, .renderReview] {
            #expect(!ProductionCenterContent.showsWorkingState(tab: tab, showsPackSurface: false))
        }
        #expect(!ProductionCenterContent.showsWorkingState(tab: .pipeline, showsPackSurface: true))
        for tab in [CockpitTab.pipeline, .story, .treatment, .script, .storyboard, .shotPlanning, .bible, .shotlist] {
            #expect(ProductionCenterContent.showsWorkingState(tab: tab, showsPackSurface: false))
        }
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
