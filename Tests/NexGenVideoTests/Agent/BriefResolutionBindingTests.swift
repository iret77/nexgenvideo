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
