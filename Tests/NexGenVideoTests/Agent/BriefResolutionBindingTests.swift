import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Brief resolution binding")
struct BriefResolutionBindingTests {
    @Test func projectSizeSelectsTheCoveringGenerationResolution() {
        #expect(BriefResolutionBinding.resolution(width: 1280, height: 720) == .res720p)
        #expect(BriefResolutionBinding.resolution(width: 720, height: 1280) == .res720p)
        #expect(BriefResolutionBinding.resolution(width: 320, height: 180) == .res720p)
        #expect(BriefResolutionBinding.resolution(width: 1920, height: 1080) == .res1080p)
        #expect(BriefResolutionBinding.resolution(width: 2560, height: 1440) == nil)
        #expect(BriefResolutionBinding.resolution(width: 3840, height: 2160) == nil)
    }

    @Test func writeBriefTakesTheProjectResolution() throws {
        let omitted = try BriefResolutionBinding.bind(["mission": "demo"], width: 1280, height: 720)
        #expect(omitted["final_resolution"] as? String == "720p")
        #expect(omitted["mission"] as? String == "demo")
        let same = try BriefResolutionBinding.bind(["final_resolution": "720p"], width: 1280, height: 720)
        #expect(same["final_resolution"] as? String == "720p")
        #expect(throws: ToolError.self) {
            try BriefResolutionBinding.bind(["final_resolution": "1080p"], width: 1280, height: 720)
        }
        #expect(throws: ToolError.self) { try BriefResolutionBinding.bind([:], width: 3840, height: 2160) }
    }

    @Test func changedProjectResolutionIsReportedUntilTheBriefAgrees() {
        #expect(BriefResolutionBinding.mismatch(brief: .res720p, briefIsOpen: true, width: 1280, height: 720) == nil)
        #expect(BriefResolutionBinding.mismatch(brief: .res720p, briefIsOpen: true, width: 1920, height: 1080)?.contains("Update the Brief") == true)
        #expect(BriefResolutionBinding.mismatch(brief: .res1080p, briefIsOpen: false, width: 1280, height: 720)?.contains("reopen the Brief") == true)
        #expect(BriefResolutionBinding.mismatch(brief: .res1080p, briefIsOpen: true, width: 3840, height: 2160) != nil)
        #expect(BriefResolutionBinding.mismatch(brief: .res1080p, briefIsOpen: false, width: 3840, height: 2160) == nil)
    }

    @Test func resolutionChangeAfterTheBriefBlocksItsApproval() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brief-size-\(UUID().uuidString)", isDirectory: true)
        let harness = ToolHarness()
        let editor = harness.editor
        let root = try editor.openCoreBrief(at: home)
        defer { editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: home) }
        editor.timeline.width = 1280
        editor.timeline.height = 720
        _ = try await harness.runOK("write_brief", args: ["project_dir": root.path, "mission": "single_release",
            "target_platform": "YouTube", "aspect_ratio": "16:9", "project_mode": "section", "concept_type": "narrative",
            "visual_medium": "live_action_realistic", "figures": "artist_only", "lyrics_integration": "literal"])
        #expect(try BriefResolutionBinding.currentBlock(phase: "brief", dataRoot: root, editor: editor, models: []) == nil)
        editor.timeline.width = 1920
        editor.timeline.height = 1080
        let block = try #require(try BriefResolutionBinding.currentBlock(phase: "brief", dataRoot: root, editor: editor, models: []))
        let readiness = await NativeGateWriter.controlReadiness(projectDir: try #require(editor.workingRoot), phase: "brief",
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract, editor: editor,
            executionCoordinator: editor.pipelinePhaseRunCoordinator)
        #expect(readiness.approval.blocker == block)
    }

    @Test func preferredModelBelowTheProjectResolutionIsNamed() throws {
        let catalog = ModelCatalog()
        catalog.load(entries: FalModelRegistry.models.map(\.entry))
        let capped = try #require(catalog.video.first { $0.resolutions == ["480p", "720p"] })
        #expect(BriefResolutionBinding.routeBlock(.res1080p, model: capped)?.contains("up to 720p") == true)
        #expect(BriefResolutionBinding.routeBlock(.res720p, model: capped) == nil)
        #expect(BriefResolutionBinding.routeBlock(.res1080p, model: nil) == nil)
    }

    @Test func resolutionQuestionsAreRecognizedWithoutCatchingOtherChoices() throws {
        let resolution = try AgentDialog.parse(["title": "Figures, budget and resolution", "sections": [
            ["id": "figures", "label": "Figures", "type": "choices", "options": [["id": "none", "label": "None"], ["id": "artist", "label": "Artist only"]]],
            ["id": "output", "label": "Output", "type": "choices", "options": [["id": "a", "label": "720p"], ["id": "b", "label": "1080p"]]],
        ]])
        let byID = try AgentDialog.parse(["title": "Output", "sections": [
            ["id": "final_resolution", "label": "Qualität", "type": "choices", "options": [["id": "low", "label": "Niedrig"], ["id": "high", "label": "Hoch"]]],
        ]])
        let budget = try AgentDialog.parse(["title": "Budget", "sections": [
            ["id": "budget", "label": "Budget", "type": "choices", "options": [["id": "low", "label": "€50"], ["id": "high", "label": "€150"]]],
        ]])
        #expect(BriefResolutionBinding.asksForResolution(resolution))
        #expect(BriefResolutionBinding.asksForResolution(byID))
        #expect(!BriefResolutionBinding.asksForResolution(budget))
    }
}
