import Testing
import NexGenEngine
@testable import NexGenVideo

@Suite("Prompt dialect registry")
struct PromptDialectRegistryTests {
    @Test("known model families resolve explicitly")
    func knownFamilies() throws {
        #expect(try dialect("bytedance/seedance-2.5/reference-to-video").id == "seedance-2.5")
        for id in ["bytedance/seedance-2.6/reference-to-video", "seedance_2_6_flash", "runway/seedance2_6"] {
            #expect(try dialect(id).id == "seedance-2.6")
            #expect(try dialect(id).family == .seedance)
        }
        #expect(try dialect("fal-ai/kling-video/v2.5-turbo/pro/text-to-video").id == "kling")
        #expect(try dialect("fal-ai/veo3").id == "veo")
        #expect(try dialect("runway/gen4.5").id == "runway-video")
        #expect(try dialect("higgsfield/minimax-h3").id == "minimax-h3")
        #expect(try dialect("higgsfield/grok-imagine-video").id == "grok-imagine")
    }

    @Test("unknown families compile with the generic dialect; fal ids map to their verified family")
    func unsupportedFamilies() throws {
        #expect(try dialect("unverified/video-model").id == "generic-video")
        #expect(try dialect("unverified/video-model").family == .generic)
        #expect(try dialect("fal-ai/minimax/hailuo-02/standard/text-to-video").family == .generic)
        #expect(try dialect("minimax/h3-max/image-to-video").id == "minimax-h3")
        #expect(try dialect("fal-ai/veo3.1/fast").id == "veo")
        #expect(try dialect("bytedance/seedance-2.0/fast/reference-to-video").id == "seedance")
    }

    @Test("Kling 4.x and Gemini Omni get their containers only under knowledge 3.6.0")
    func revisionGatedContainers() throws {
        for id in ["fal-ai/kling-video/v4/pro/text-to-video", "kling/v4.0/reference-to-video", "kling_4_0", "Kling 4.0"] {
            #expect(try dialect(id, revision: .v3_6_0).id == "kling-4", "\(id)")
            #expect(try dialect(id, revision: .v3_6_0).family == .kling4, "\(id)")
            #expect(try dialect(id).id == "kling", "\(id)")
            #expect(try dialect(id).family == .cameraFirst, "\(id)")
        }
        for id in ["fal-ai/kling-video/v3/4k/text-to-video", "fal-ai/kling-video/o3/4k/reference-to-video",
                   "fal-ai/kling-video/v2.5-turbo/pro/text-to-video", "kling-video/v3.4"] {
            #expect(try dialect(id, revision: .v3_6_0).id == "kling", "\(id)")
        }
        for id in ["google/gemini-omni", "gemini_omni/reference-to-video", "Gemini Omni"] {
            #expect(try dialect(id, revision: .v3_6_0).id == "gemini-omni", "\(id)")
            #expect(try dialect(id, revision: .v3_6_0).family == .geminiOmni, "\(id)")
            #expect(try dialect(id).id == "generic-video", "\(id)")
        }
        #expect(try dialect("fal-ai/veo3.1/fast", revision: .v3_6_0).id == "veo")
        #expect(try dialect("bytedance/seedance-2.5/reference-to-video", revision: .v3_6_0).id == "seedance-2.5")
    }

    @Test("image dialect notes for GPT Image 2.6 and Nano Banana 2.1/3 exist only under 3.6.0")
    func imageNotes() {
        let gpt = PromptDialectRegistry.imageDialectNotes(modelID: "openai/gpt-image-2.6", revision: .v3_6_0)
        #expect(gpt.count == 3)
        #expect(gpt.allSatisfy { $0.hasPrefix("GPT Image 2.6") })
        let banana3 = PromptDialectRegistry.imageDialectNotes(modelID: "fal-ai/nano-banana-3/edit", revision: .v3_6_0)
        #expect(banana3.count == 3)
        #expect(banana3.contains { $0.contains("2K generation plus upscale") })
        let banana21 = PromptDialectRegistry.imageDialectNotes(modelID: "fal-ai/nano-banana-2.1", revision: .v3_6_0)
        #expect(banana21.count == 1)
        #expect(PromptDialectRegistry.imageDialectNotes(modelID: "fal-ai/nano-banana-pro", revision: .v3_6_0).isEmpty)
        #expect(PromptDialectRegistry.imageDialectNotes(modelID: "openai/gpt-image-2.6", revision: .v3_1_1).isEmpty)
        #expect(PromptDialectRegistry.imageDialectNotes(modelID: "fal-ai/nano-banana-3", revision: .v3_1_1).isEmpty)
    }

    @Test("the Veo camera duty follows the Veo dialect")
    func veoCameraDuty() throws {
        for id in ["fal-ai/veo3", "fal-ai/veo3.1/fast", "google/veo-3.1"] {
            #expect(VideoPromptCameraDutyV1.requiresCameraLine(modelID: id))
            #expect(VideoPromptCameraDutyV1.requiresCameraLine(dialect: try dialect(id, revision: .v3_6_0)))
        }
        for id in ["bytedance/seedance-2.5/text-to-video", "fal-ai/kling-video/v4/pro/text-to-video", "google/gemini-omni"] {
            #expect(!VideoPromptCameraDutyV1.requiresCameraLine(modelID: id))
            #expect(!VideoPromptCameraDutyV1.requiresCameraLine(dialect: try dialect(id, revision: .v3_6_0)))
        }
    }

    private func dialect(
        _ modelID: String,
        revision: ProductionKnowledgeRevisionV1 = .legacy
    ) throws -> VideoPromptDialectV1 {
        try PromptDialectRegistry.requireVideoDialect(
            modelID: modelID,
            modeID: "text-to-video",
            revision: revision
        )
    }
}
