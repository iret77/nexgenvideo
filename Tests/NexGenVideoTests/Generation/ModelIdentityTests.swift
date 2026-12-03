import Foundation
import Testing

@testable import NexGenVideo

private struct IdentityCase: Sendable {
    let id: String
    var display: String? = nil
    var group: String? = nil
    let family: String
    let generation: String?
    let tier: ModelTier
    var variant: String? = nil
}

// Display names and group keys are the live fal listing values of 2026-12-03.
private let identityCases: [IdentityCase] = [
    IdentityCase(id: "minimax/h3/text-to-video", display: "MiniMax H3 Text to Video", group: "hailuo-03-new",
                 family: "minimax-hailuo", generation: "3", tier: .production),
    IdentityCase(id: "minimax/h3-max/text-to-video", display: "MiniMax H3 Max Text to Video",
                 group: "hailuo-03-new-turbo", family: "minimax-hailuo", generation: "3", tier: .premium,
                 variant: "Max"),
    IdentityCase(id: "minimax/h3-max-turbo/image-to-video", display: "H3 Max Turbo Image to Video",
                 group: "hailuo-03-new-max-turbo", family: "minimax-hailuo", generation: "3", tier: .production,
                 variant: "Max Turbo"),
    IdentityCase(id: "fal-ai/minimax/hailuo-02/standard/text-to-video",
                 display: "MiniMax Hailuo 02 [Standard] (Text to Video)", group: "hailuo-02",
                 family: "minimax-hailuo", generation: "02", tier: .production, variant: "Standard"),
    IdentityCase(id: "fal-ai/minimax/hailuo-2.3-fast/standard/image-to-video",
                 display: "MiniMax Hailuo 2.3 Fast [Standard] (Image to Video)", group: "hailuo-23",
                 family: "minimax-hailuo", generation: "2.3", tier: .draft, variant: "Fast Standard"),
    IdentityCase(id: "fal-ai/minimax/video-01", display: "MiniMax (Hailuo AI) Video 01", group: "minimax-video",
                 family: "minimax-hailuo", generation: "01", tier: .production),
    IdentityCase(id: "fal-ai/kling-video/v2.5-turbo/pro/image-to-video", display: "Kling Video",
                 group: "kling-video-v25", family: "kling", generation: "2.5 Turbo", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/kling-video/v2.6/pro/text-to-video", display: "Kling Video v2.6 Text to Video",
                 group: "kling-video/v2.6", family: "kling", generation: "2.6", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/kling-video/v3/standard/text-to-video",
                 display: "Kling Video v3 Text to Video [Standard]", group: "kling-v3",
                 family: "kling", generation: "3", tier: .production, variant: "Standard"),
    IdentityCase(id: "fal-ai/kling-video/v3/turbo/pro/text-to-video",
                 display: "Kling Video V3 Turbo Pro Text to Video", group: "kling-v3-turbo",
                 family: "kling", generation: "3", tier: .production, variant: "Turbo Pro"),
    IdentityCase(id: "fal-ai/kling-video/v3/4k/text-to-video", display: "Kling Video V3 Text to Video 4K",
                 group: "kling-v3", family: "kling", generation: "3", tier: .premium, variant: "4K"),
    IdentityCase(id: "kling/v4/text-to-video", display: "Kling 4.0 Text to Video", group: "kling-v4",
                 family: "kling", generation: "4", tier: .production),
    IdentityCase(id: "kling/v4/flash/text-to-video", display: "Kling 4.0 Flash Text to Video",
                 group: "kling-v4-flash", family: "kling", generation: "4", tier: .draft, variant: "Flash"),
    IdentityCase(id: "kling/v4/text-to-image", display: "Kling Image V4 Text to Image", group: "kling-v4-image",
                 family: "kling", generation: "4", tier: .production),
    IdentityCase(id: "fal-ai/kling-video/o1/image-to-video",
                 display: "Kling O1 First Frame Last Frame to Video [Pro]", group: "kling-video/o1",
                 family: "kling-o", generation: "O1", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/kling-video/o3/standard/text-to-video",
                 display: "Kling O3 Text to Video [Standard]", group: "kling-o3",
                 family: "kling-o", generation: "O3", tier: .production, variant: "Standard"),
    IdentityCase(id: "fal-ai/veo3", display: "Veo 3", group: "veo3",
                 family: "veo", generation: "3", tier: .production),
    IdentityCase(id: "fal-ai/veo3.1", display: "Veo 3.1", group: "veo3.1",
                 family: "veo", generation: "3.1", tier: .production),
    IdentityCase(id: "fal-ai/veo3.1/fast", display: "Veo 3.1 Fast", group: "veo3.1",
                 family: "veo", generation: "3.1", tier: .draft, variant: "Fast"),
    IdentityCase(id: "fal-ai/veo3.1/lite", display: "Veo3.1 Lite Text to Video", group: "veo3.1",
                 family: "veo", generation: "3.1", tier: .draft, variant: "Lite"),
    IdentityCase(id: "fal-ai/bytedance/seedance/v1/pro/text-to-video",
                 family: "seedance", generation: "1", tier: .premium, variant: "Pro"),
    IdentityCase(id: "bytedance/seedance-2.0/fast/text-to-video", display: "Seedance 2.0 Fast Text to Video",
                 group: "seedance-2.0-fal", family: "seedance", generation: "2.0", tier: .draft, variant: "Fast"),
    IdentityCase(id: "bytedance/seedance-2.0/mini/text-to-video", display: "Seedance 2.0 Mini Text to Video",
                 group: "seedance-2.0-fal", family: "seedance", generation: "2.0", tier: .draft, variant: "Mini"),
    IdentityCase(id: "bytedance/seedance-2.5/text-to-video",
                 family: "seedance", generation: "2.5", tier: .production),
    IdentityCase(id: "bytedance/seedance-2.5/flash/text-to-video", display: "Seedance 2.5 Flash Text to Video",
                 group: "sd25flash", family: "seedance", generation: "2.5", tier: .draft, variant: "Flash"),
    IdentityCase(id: "bytedance/seedance-2.5/us/draft/complete", display: "Seedance 2.5 US Draft Complete",
                 group: "seedance-2.5-us", family: "seedance", generation: "2.5", tier: .production, variant: "US"),
    IdentityCase(id: "fal-ai/wan-25-preview/text-to-video", display: "Wan 2.5 Text to Video",
                 group: "wan-25-preview", family: "wan", generation: "2.5", tier: .production, variant: "Preview"),
    IdentityCase(id: "wan/v2.6/text-to-video", display: "Wan v2.6 Text to Video", group: "v2.6",
                 family: "wan", generation: "2.6", tier: .production),
    IdentityCase(id: "wan/v2.6/image-to-video/flash", display: "V2.6",
                 family: "wan", generation: "2.6", tier: .draft, variant: "Flash"),
    IdentityCase(id: "fal-ai/wan/v2.7/text-to-video", display: "Wan Text to Video", group: "Wan27",
                 family: "wan", generation: "2.7", tier: .production),
    IdentityCase(id: "alibaba/wan-3.0/text-to-video", display: "Wan Text to Video", group: "Wan30",
                 family: "wan", generation: "3.0", tier: .production),
    IdentityCase(id: "alibaba/wan-3.0-prime/text-to-video", display: "Wan 3.0 Prime", group: "Wan30prime",
                 family: "wan", generation: "3.0", tier: .premium, variant: "Prime"),
    IdentityCase(id: "fal-ai/wan-pro/text-to-video", display: "Wan-2.1 Pro Text-to-Video", group: "wan-2.1",
                 family: "wan", generation: "2.1", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/wan/v2.2-5b/text-to-video/distill", display: "Wan", group: "wan-v22",
                 family: "wan", generation: "2.2", tier: .draft, variant: "5B Distill"),
    IdentityCase(id: "fal-ai/ltx-2.3/text-to-video", display: "LTX Video 2.3 Pro", group: "ltx-2-3",
                 family: "ltx", generation: "2.3", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/ltx-2.3-22b/distilled/text-to-video", display: "LTX-2.3 22B Distilled",
                 group: "ltx-2.3-22b-distilled", family: "ltx", generation: "2.3", tier: .draft,
                 variant: "22B Distilled"),
    IdentityCase(id: "lightricks/ltx-2.5/text-to-video/pro", display: "Ltx 2.5 Text to Video Fast",
                 group: "ltx-2.5-api", family: "ltx", generation: "2.5", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/ltxv-13b-098-distilled", display: "LTX-Video 13B 0.9.8 Distilled",
                 group: "ltx-video-13b-098", family: "ltx", generation: "0.9.8", tier: .draft,
                 variant: "13B Distilled"),
    IdentityCase(id: "fal-ai/pixverse/v4/text-to-video", display: "PixVerse V4 Text To Video", group: "pixverse",
                 family: "pixverse", generation: "4", tier: .production),
    IdentityCase(id: "fal-ai/pixverse/v5.6/text-to-video", display: "PixVerse V5.6 Text To Video",
                 family: "pixverse", generation: "5.6", tier: .production),
    IdentityCase(id: "fal-ai/pixverse/v6/text-to-video", display: "PixVerse V6 Text To Video",
                 family: "pixverse", generation: "6", tier: .production),
    IdentityCase(id: "pixverse/v6/max/text-to-video", display: "PixVerse V6 Max Text To Video",
                 group: "pixverse-v6-max", family: "pixverse", generation: "6", tier: .premium, variant: "Max"),
    IdentityCase(id: "fal-ai/pixverse/extend", display: "PixVerse Extend", group: "pixverse-45",
                 family: "pixverse", generation: "4.5", tier: .production),
    IdentityCase(id: "fal-ai/pixverse/c1/text-to-video", display: "PixVerse C1 Text To Video", group: "pixverse-c1",
                 family: "pixverse-c", generation: "C1", tier: .production),
    IdentityCase(id: "luma/agent/ray/v3.2/text-to-video", display: "Luma Ray 3.2 Text to Video", group: "ray-32",
                 family: "luma-ray", generation: "3.2", tier: .production),
    IdentityCase(id: "fal-ai/flux/dev", display: "FLUX.1 [dev]", group: "flux-1",
                 family: "flux", generation: "1", tier: .production, variant: "Dev"),
    IdentityCase(id: "fal-ai/flux/schnell", display: "FLUX.1 [schnell]", group: "flux-1",
                 family: "flux", generation: "1", tier: .draft, variant: "Schnell"),
    IdentityCase(id: "fal-ai/flux-pro/v1.1-ultra", display: "FLUX1.1 [pro] ultra", group: "flux-pro",
                 family: "flux", generation: "1.1", tier: .premium, variant: "Pro Ultra"),
    IdentityCase(id: "blackforestlabs/flux-3/text-to-video", display: "Flux 3 Text to Video", group: "flux-3-new",
                 family: "flux", generation: "3", tier: .production),
    IdentityCase(id: "blackforestlabs/flux-3/text-to-video/draft", display: "Flux 3 Text To Video Draft",
                 group: "flux-3-new-draft", family: "flux", generation: "3", tier: .draft, variant: "Draft"),
    IdentityCase(id: "blackforestlabs/flux-3-max/text-to-video", display: "FLUX 3 Max Text to Video",
                 group: "flux-3-max", family: "flux", generation: "3", tier: .premium, variant: "Max"),
    IdentityCase(id: "fal-ai/flux-pro/kontext", display: "FLUX.1 Kontext [pro]", group: "flux-pro-kontext",
                 family: "flux-kontext", generation: "1", tier: .premium, variant: "Pro"),
    IdentityCase(id: "fal-ai/nano-banana", display: "Nano Banana", group: "nano-banana",
                 family: "nano-banana", generation: nil, tier: .production),
    IdentityCase(id: "fal-ai/nano-banana-2", display: "Nano Banana 2", group: "nano-banana-2",
                 family: "nano-banana", generation: "2", tier: .production),
    IdentityCase(id: "fal-ai/nano-banana-pro", display: "Nano Banana Pro", group: "Nano-Banana-Pro",
                 family: "nano-banana", generation: nil, tier: .premium, variant: "Pro"),
    IdentityCase(id: "google/nano-banana-2.1", display: "Nano Banana 2.1", group: "nano-banana-2.1",
                 family: "nano-banana", generation: "2.1", tier: .production),
    IdentityCase(id: "openai/gpt-image-2.5/flare/text-to-image", display: "GPT Image 2.5 Flare Text to Image",
                 group: "gpt-25", family: "gpt-image", generation: "2.5", tier: .production, variant: "Flare"),
    IdentityCase(id: "openai/gpt-image-2.5/sunburst/text-to-image",
                 display: "GPT Image 2.5 Sunburst Text to Image", group: "gpt-25",
                 family: "gpt-image", generation: "2.5", tier: .premium, variant: "Sunburst"),
    IdentityCase(id: "fal-ai/gpt-image-2.5/flare/edit",
                 family: "gpt-image", generation: "2.5", tier: .production, variant: "Flare"),
    IdentityCase(id: "fal-ai/elevenlabs/tts/multilingual-v2", display: "ElevenLabs TTS Multilingual v2",
                 group: "elevenlabs-audio", family: "elevenlabs", generation: "2", tier: .production,
                 variant: "Multilingual"),
    IdentityCase(id: "fal-ai/elevenlabs/tts/turbo-v2.5", display: "ElevenLabs TTS Turbo v2.5",
                 group: "elevenlabs-audio", family: "elevenlabs", generation: "2.5", tier: .draft, variant: "Turbo"),
    IdentityCase(id: "fal-ai/elevenlabs/tts/eleven-v3", display: "Elevenlabs Tts Eleven V3",
                 family: "elevenlabs", generation: "3", tier: .production),
    IdentityCase(id: "elevenlabs/tts/eleven-v4", display: "Eleven v4", group: "eleven-v4",
                 family: "elevenlabs", generation: "4", tier: .production),
    IdentityCase(id: "elevenlabs/tts/eleven-v4-turbo", display: "Eleven v4 Turbo", group: "eleven-v4",
                 family: "elevenlabs", generation: "4", tier: .draft, variant: "Turbo"),
    IdentityCase(id: "fal-ai/elevenlabs/music", display: "Elevenlabs Music",
                 family: "elevenlabs-music", generation: nil, tier: .production),
    IdentityCase(id: "elevenlabs/music/v2", display: "Elevenlabs Music v2",
                 family: "elevenlabs-music", generation: "2", tier: .production),
    IdentityCase(id: "elevenlabs/music/v2.5", display: "Elevenlabs Music v2.5",
                 family: "elevenlabs-music", generation: "2.5", tier: .production),
    IdentityCase(id: "fal-ai/elevenlabs/sound-effects/v2", display: "Elevenlabs Sound Effects V2",
                 group: "elevenlabs-audio", family: "elevenlabs-sound-effects", generation: "2", tier: .production),
    IdentityCase(id: "elevenlabs/sound-effects/v3", display: "ElevenLabs Sound Effects V3",
                 family: "elevenlabs-sound-effects", generation: "3", tier: .production),
    IdentityCase(id: "fal-ai/stable-audio", display: "Stable Audio Open",
                 family: "stable-audio", generation: nil, tier: .production),
    IdentityCase(id: "fal-ai/stable-audio-25/text-to-audio", display: "Stable Audio 2.5", group: "stable-audio-25",
                 family: "stable-audio", generation: "2.5", tier: .production),
    IdentityCase(id: "fal-ai/stable-audio-3/medium/text-to-audio", display: "Stable Audio 3", group: "SA3",
                 family: "stable-audio", generation: "3", tier: .production, variant: "Medium"),
    IdentityCase(id: "mureka/v9.5/generate/song", display: "Mureka 9.5 Song Generation", group: "mureka-v9.5",
                 family: "mureka", generation: "9.5", tier: .production),
    IdentityCase(id: "fal-ai/lyria2", display: "Lyria2", family: "lyria", generation: "2", tier: .production),
    IdentityCase(id: "fal-ai/lyria3/pro", display: "Lyria 3 Pro",
                 family: "lyria", generation: "3", tier: .premium, variant: "Pro"),
    IdentityCase(id: "google/lyria-3.5", display: "Lyria 3.5", family: "lyria", generation: "3.5", tier: .production),
    IdentityCase(id: "fal-ai/minimax-music/v2.6", display: "Minimax Music 2.6",
                 family: "minimax-music", generation: "2.6", tier: .production),
    IdentityCase(id: "minimax/music-3", display: "MiniMax Music 3",
                 family: "minimax-music", generation: "3", tier: .production),
    IdentityCase(id: "fal-ai/minimax/speech-2.8-hd", display: "MiniMax Speech 2.8 [HD]", group: "minimax-speech",
                 family: "minimax-speech", generation: "2.8", tier: .premium, variant: "HD"),
    IdentityCase(id: "topaz/upscale/video/precision", display: "Topaz Upscale Video Precision",
                 group: "topaz-upscale", family: "topaz", generation: nil, tier: .production, variant: "Precision"),
    IdentityCase(id: "fal-ai/topaz/upscale/video", family: "topaz", generation: nil, tier: .production),
    IdentityCase(id: "fal-ai/clarity-upscaler", display: "Clarity Upscaler",
                 family: "clarity-upscaler", generation: nil, tier: .production),
    IdentityCase(id: "clarityai/crystal-video-upscaler", display: "Crystal Upscaler [Video]",
                 group: "clarityai-clarity-upscaler", family: "crystal-upscaler", generation: nil, tier: .production),
    IdentityCase(id: "bria/video/increase-resolution", display: "Video", group: "bria",
                 family: "bria", generation: nil, tier: .production),
    IdentityCase(id: "fal-ai/qwen-image-2512", display: "Qwen Image 2512",
                 family: "qwen-image", generation: nil, tier: .production),
    IdentityCase(id: "fal-ai/bytedance/omnihuman/v1.5", display: "Bytedance Omnihuman V1.5",
                 family: "bytedance-omnihuman", generation: "1.5", tier: .production),
    IdentityCase(id: "fal-ai/krea-wan-14b/text-to-video", display: "Krea Wan 14b- Text to Video",
                 family: "krea-wan", generation: nil, tier: .production, variant: "14B"),
    IdentityCase(id: "heygen/avatar-6/image-to-video", display: "HeyGen Avatar 6 Image to Video",
                 group: "heygen-avatar-6", family: "heygen-avatar", generation: "6", tier: .production),
]

@Suite("Model identity")
struct ModelIdentityTests {
    @Test("live fal endpoints resolve to family, generation, tier and variant")
    func liveEndpointIdentities() throws {
        let knowledge = try ModelKnowledge.bundled()
        for item in identityCases {
            let identity = knowledge.identity(endpointID: item.id, displayName: item.display, groupKey: item.group)
            #expect(identity.familyKey == item.family, "\(item.id)")
            #expect(identity.generation == item.generation, "\(item.id)")
            #expect(identity.tier == item.tier, "\(item.id)")
            #expect(identity.variantLabel == item.variant, "\(item.id)")
        }
    }

    @Test("families carry their display names and the O-series stays a separate line")
    func familyNames() throws {
        let knowledge = try ModelKnowledge.bundled()
        #expect(knowledge.identity(endpointID: "minimax/h3/text-to-video").familyName == "MiniMax Hailuo")
        #expect(knowledge.identity(endpointID: "fal-ai/minimax/hailuo-02/standard/text-to-video").familyName
            == "MiniMax Hailuo")
        #expect(knowledge.identity(endpointID: "fal-ai/kling-video/o3/standard/text-to-video").familyName == "Kling O")
        #expect(knowledge.identity(endpointID: "fal-ai/kling-video/v3/standard/text-to-video").familyKey == "kling")
    }

    @Test("the endpoint path outranks display name and group key")
    func pathOutranksMetadata() throws {
        let knowledge = try ModelKnowledge.bundled()
        let identity = knowledge.identity(
            endpointID: "lightricks/ltx-2.5/text-to-video/pro",
            displayName: "Ltx 2.9 Text to Video Fast",
            groupKey: "ltx-27"
        )
        #expect(identity.generation == "2.5")
        #expect(identity.tier == .premium)
    }

    @Test("hosting namespace, case and whitespace do not change identity")
    func namespaceIndependence() throws {
        let knowledge = try ModelKnowledge.bundled()
        let openAI = knowledge.identity(endpointID: "openai/gpt-image-2.5/flare/edit")
        #expect(knowledge.identity(endpointID: "fal-ai/gpt-image-2.5/flare/edit") == openAI)
        #expect(knowledge.identity(endpointID: "  OpenAI/GPT-Image-2.5/Flare/Edit \n") == openAI)
        #expect(knowledge.identity(endpointID: "alibaba/wan-3.0/text-to-video").familyKey
            == knowledge.identity(endpointID: "fal-ai/wan/v2.7/text-to-video").familyKey)
    }

    @Test("compact-version families expand a dotless two-digit version; a leading zero stays literal")
    func compactVersions() throws {
        let knowledge = try ModelKnowledge.bundled()
        #expect(knowledge.identity(endpointID: "fal-ai/stable-audio-25/text-to-audio").generation == "2.5")
        #expect(knowledge.identity(endpointID: "fal-ai/wan-25-preview/text-to-video").generation == "2.5")
        #expect(knowledge.identity(endpointID: "fal-ai/minimax/hailuo-02/standard/text-to-video").generation == "02")
    }

    @Test("generation keys order numerically and ignore trailing zeros")
    func generationOrdering() throws {
        let ordered = try ["01", "02", "2.3", "2.5 Turbo", "3", "O4", "10"].map { try #require(ModelGenerationKey($0)) }
        for (lower, higher) in zip(ordered, ordered.dropFirst()) {
            #expect(lower < higher, "\(lower.components) < \(higher.components)")
        }
        #expect(ModelGenerationKey("2.0") == ModelGenerationKey("2"))
        #expect(ModelGenerationKey("2.5 Turbo") == ModelGenerationKey("2.5"))
        #expect(ModelGenerationKey("Max") == nil)
    }

    @Test("a custom alias table drives matching, longest pattern first, with a generic fallback")
    func customTable() {
        let parser = ModelIdentityParser(table: ModelIdentityAliasTable(
            hostingSegments: ["fal-ai"],
            vendorSegments: ["acme"],
            tierMarkers: [ModelTierMarker(token: "pro", tier: .premium), ModelTierMarker(token: "fast", tier: .draft)],
            variantTokens: [],
            labels: [],
            families: [
                ModelFamilyAlias(key: "acme-video", name: "Acme Video", patterns: ["acme/video"]),
                ModelFamilyAlias(
                    key: "acme-reel",
                    name: "Acme Reel",
                    patterns: ["acme/video/r{version}"],
                    generationPrefix: "R"
                ),
            ]
        ))

        let reel = parser.identity(endpointID: "acme/video/r2.1/fast")
        #expect(reel == ModelIdentity(
            familyKey: "acme-reel", familyName: "Acme Reel", generation: "R2.1", tier: .draft, variantLabel: "Fast"
        ))
        #expect(parser.identity(endpointID: "acme/video/r21").generation == "R21")
        #expect(parser.identity(endpointID: "acme/video/v3/pro").generation == "3")
        #expect(parser.identity(endpointID: "acme/videogen").familyKey == "acme-videogen")

        let unknown = parser.identity(endpointID: "fal-ai/acme/studio-7/pro/text-to-video")
        #expect(unknown == ModelIdentity(
            familyKey: "acme-studio", familyName: "Acme Studio", generation: "7", tier: .premium, variantLabel: "Pro"
        ))
    }
}
