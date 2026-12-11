import Foundation
import Testing
@testable import NexGenEngine
@testable import NexGenVideo

@Suite("Knowledge 3.6.0 Draft→Final production take")
struct PipelineProductionTakeGateTests {
    private let capability = VideoDraftToFinalCapabilityV1(draftResolutions: ["480p"], finalResolutions: ["1080p", "4k"])

    private func draft() -> GenerationInput {
        var input = GenerationInput(prompt: "The mouse turns left.", model: "seedance-2.5", duration: 10, aspectRatio: "16:9", resolution: "480p")
        input.promptShotId = "s001"; input.promptShotFingerprint = "plan"
        input.referenceImageAssetIds = ["hero"]
        input.generateAudio = true
        return input
    }

    private func final(of draft: GenerationInput) -> GenerationInput {
        var input = draft
        input.resolution = "1080p"
        input.draftTakeID = String(repeating: "d", count: 64)
        return input
    }

    @Test func aDraftToFinalRenderChangesNothingButTheTargetResolution() {
        let approved = draft()
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: final(of: approved), capability: capability) == nil)
        var draftResolution = final(of: approved)
        draftResolution.resolution = "720p"
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: draftResolution, capability: capability) != nil)
        var reworded = final(of: approved)
        reworded.prompt = "The mouse turns right."
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: reworded, capability: capability) != nil)
        var newReference = final(of: approved)
        newReference.referenceImageAssetIds = ["hero-v2"]
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: newReference, capability: capability) != nil)
        var longer = final(of: approved)
        longer.duration = 12
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: longer, capability: capability) != nil)
        var otherModel = final(of: approved)
        otherModel.model = "seedance-2.0"
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: otherModel, capability: capability) != nil)
        var otherShot = final(of: approved)
        otherShot.promptShotFingerprint = "replanned"
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: otherShot, capability: capability) != nil)
        var extended = final(of: approved)
        extended.sourceVideoAssetId = "draft-video"
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: approved, final: extended, capability: capability) != nil)
        var ordinaryDraft = approved
        ordinaryDraft.resolution = "720p"
        #expect(PipelineProductionTakeGate.draftToFinalViolation(draft: ordinaryDraft, final: final(of: ordinaryDraft), capability: capability) != nil)
    }

    @Test func onlyACatalogDeclaredDraftModeOffersDraftToFinalAndItsAbsenceKeepsOfferingBytes() throws {
        let base = """
        {"durations":[5,10],"resolutions":["480p","1080p"],"aspectRatios":["16:9"],"supportsFirstFrame":true,"supportsLastFrame":false,\
        "maxReferenceImages":4,"maxReferenceVideos":0,"maxReferenceAudios":0,"framesAndReferencesExclusive":false,\
        "referenceTagNoun":"image","requiresSourceVideo":false,"requiresReferenceImage":false
        """
        let plain = try JSONDecoder().decode(VideoCaps.self, from: Data((base + "}").utf8))
        let offering = ResolvedVideoOfferingCapabilitiesV1(videoCapabilities: plain, supportsNativeAudio: true)
        #expect(offering.contractViolation == nil)
        #expect(!offering.offersDraftToFinal)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = String(decoding: try encoder.encode(offering), as: UTF8.self)
        #expect(!encoded.contains("draftToFinal"))
        let declared = try JSONDecoder().decode(VideoCaps.self, from: Data((base
            + #","draftToFinal":{"draftResolutions":["480p"],"finalResolutions":["1080p","4k"]}}"#).utf8))
        let draftOffering = ResolvedVideoOfferingCapabilitiesV1(videoCapabilities: declared, supportsNativeAudio: true)
        #expect(draftOffering.offersDraftToFinal)
        #expect(draftOffering.draftToFinal == capability)
        let overlapping = try JSONDecoder().decode(VideoCaps.self, from: Data((base
            + #","draftToFinal":{"draftResolutions":["1080p"],"finalResolutions":["1080p"]}}"#).utf8))
        let invalid = ResolvedVideoOfferingCapabilitiesV1(videoCapabilities: overlapping, supportsNativeAudio: true)
        #expect(invalid.contractViolation == "draft_to_final")
        #expect(!invalid.offersDraftToFinal)
    }
}
