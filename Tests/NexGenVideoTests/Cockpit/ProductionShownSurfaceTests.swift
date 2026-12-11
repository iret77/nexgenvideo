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

    @Test("project settings opened over a pending Storyboard approval keep Open Storyboard")
    func settingsOverStoryboardOffersOpen() async throws {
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

        editor.selectProductionPhase("storyboard")
        #expect(editor.shownProductionPhase == "storyboard")
        #expect(!editor.offersReviewSurface(for: "storyboard"))

        editor.cockpitTab = .project
        editor.cockpitPackSurfaceID = nil
        #expect(editor.productionSelectedPhase == "storyboard")
        #expect(editor.shownProductionPhase == nil)
        #expect(editor.offersReviewSurface(for: "storyboard"))

        editor.revealReviewSurface(for: "storyboard")
        #expect(!editor.offersReviewSurface(for: "storyboard"))
    }
}
