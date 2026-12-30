import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production renderability 3.6.0")
struct ProductionRenderabilityTests {
    @Test func modelFamiliesAreClassifiedFromRouteIdentity() {
        #expect(ProductionVideoModelFamilyV1.classify("kling-v4.0 kling-v4.0-pro") == .kling40)
        #expect(ProductionVideoModelFamilyV1.classify("fal-ai/kling-video/v4/pro/text-to-video") == .kling40)
        #expect(ProductionVideoModelFamilyV1.classify("kling-v2.1") == .other)
        #expect(ProductionVideoModelFamilyV1.classify("kling-v4.5") == .other)
        #expect(ProductionVideoModelFamilyV1.classify("gemini-omni-1.2-flash") == .geminiOmni)
        #expect(ProductionVideoModelFamilyV1.classify("bytedance/omnihuman gemini") == .other)
        #expect(ProductionVideoModelFamilyV1.classify("bytedance/seedance-2.5/reference-to-video") == .seedance25)
        #expect(ProductionVideoModelFamilyV1.classify("bytedance/seedance-2.6/reference-to-video") == .seedance25)
        #expect(ProductionVideoModelFamilyV1.classify("seedance_2_6_flash") == .seedance25)
        #expect(ProductionVideoModelFamilyV1.classify("minimax-h3") == .minimaxH3)
    }

    @Test func knownRisksAreTheRenderRisksAndTheAddedClasses() {
        #expect(ProductionFailureClassCatalogV1.knownRiskIDs
            == RenderabilityRisk.allCases.map(\.rawValue) + ["subtle_acting", "empty_vehicle_or_room"])
    }

    @Test func subtleActingSharingItsTakeIsFlagged() {
        let shared = shot(risks: ["subtle_acting"], beats: [.init(timeSeconds: 0, action: "Opens the door"),
                                                            .init(timeSeconds: 2, action: "Realises the room is empty")])
        #expect(ProductionRenderabilityAuditV1.findings(shot: shared, modelIdentity: nil).map(\.code)
            == ["SUBTLE_ACTING_SHARED_TAKE"])
        let own = shot(risks: ["subtle_acting"], beats: [.init(timeSeconds: 0, action: "Realises the room is empty")])
        #expect(ProductionRenderabilityAuditV1.findings(shot: own, modelIdentity: nil).isEmpty)
    }

    @Test func emptySpaceWithoutCastIsFlagged() {
        let empty = shot(risks: ["empty_vehicle_or_room"])
        #expect(ProductionRenderabilityAuditV1.findings(shot: empty, modelIdentity: nil).map(\.code) == ["EMPTY_SPACE_OCCUPANCY"])
        let occupied = shot(risks: ["empty_vehicle_or_room"], blocking: [.init(entityID: "anna", relation: "Alone on the back seat")])
        #expect(ProductionRenderabilityAuditV1.findings(shot: occupied, modelIdentity: nil).isEmpty)
    }

    @Test func inFrameTextRiskNamesTheRouteRule() {
        let text = shot(risks: ["readable_in_frame_text"])
        #expect(ProductionRenderabilityAuditV1.findings(shot: text, modelIdentity: "kling-v4.0").map(\.code)
            == ["IN_FRAME_TEXT_PROMPT_EXCEPTION"])
        #expect(ProductionRenderabilityAuditV1.findings(shot: text, modelIdentity: "bytedance/seedance-2.5/text-to-video")
            .map(\.code) == ["IN_FRAME_TEXT_IMAGE_REPAIR"])
        #expect(ProductionRenderabilityAuditV1.findings(shot: text, modelIdentity: "minimax-h3").map(\.code)
            == ["IN_FRAME_TEXT_QUOTED_CHANNEL"])
        #expect(ProductionRenderabilityAuditV1.findings(shot: text, modelIdentity: "veo-3.1").map(\.code)
            == ["IN_FRAME_TEXT_POST"])
    }

    @Test func lightingFragmentUsesDirectionWordsOnly() {
        #expect(ProductionLightingFragmentV1.lint(
            "A low warm key from one fixed side, long hard-edged shadows, warm highlights against cool shadows, rim light").isEmpty)
        #expect(ProductionLightingFragmentV1.lint("Bright warm light, the hero fully lit") == [
            .wholeBodyBrightness(term: "bright"), .wholeBodyBrightness(term: "fully lit"), .noLightDirection,
        ])
    }

    @Test func aPromptWithoutTheVerbatimLightingFragmentIsNamed() {
        let fragment = "a low warm key from one fixed side, one source only"
        let prompts = [
            "shot-1": "Anna crosses the yard. a low warm key from one fixed side, one source only. No subtitles.",
            "shot-2": "Anna stops. a low warm key from one fixed side,\n one source only",
            "shot-3": "Anna stops. Warm sunlight from the side.",
        ]
        #expect(ProductionLightingFragmentV1.shotsMissingVerbatimFragment(fragment: fragment, promptsByShotID: prompts)
            == ["shot-3"])
    }

    @Test func lightingFragmentComesFromTheBibleLookGuide() throws {
        let bible = try Bible(project: "fixture", generated: "2026-12-11", generator: "test",
                              look: LookGuide(lighting: "  low warm key from the left  "))
        #expect(ProductionLightingFragmentV1.fragment(bible: bible) == "low warm key from the left")
        let unlit = try Bible(project: "fixture", generated: "2026-12-11", generator: "test")
        #expect(ProductionLightingFragmentV1.fragment(bible: unlit) == nil)
    }

    private func shot(risks: [String], beats: [TimedActionBeatV1] = [], blocking: [ExecutionBlockingV1] = []) -> ExecutionShotV1 {
        ExecutionShotV1(id: "shot-1", sourceMode: .generated, startState: .init(summary: "Start"), endState: .init(summary: "End"),
                        primaryAction: "Act", camera: .init(movementID: "static"), blocking: blocking, timedActionBeats: beats,
                        renderability: .yellow, risks: risks, rescue: "Cut to the reaction.")
    }
}
