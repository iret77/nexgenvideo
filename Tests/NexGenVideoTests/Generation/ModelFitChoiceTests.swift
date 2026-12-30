import Foundation
import Testing

@testable import NexGenVideo

/// Every active text-to-image endpoint fal.ai listed on 2026-12-10: id, display name, release date, group key.
private let liveFalImageCatalog: [(id: String, name: String, released: String, group: String?)] = [
        ("google/nano-banana-3", "Nano Banana 3", "2026-12-08", "nano-banana-3"),
        ("fal-ai/nano-banana-pro", "Nano Banana Pro", "2025-11-20", "Nano-Banana-Pro"),
        ("fal-ai/flux/schnell", "FLUX.1 [schnell]", "2024-11-25", "flux-1"),
        ("google/nano-banana-2.1", "Nano Banana 2.1", "2026-10-06", "nano-banana-2.1"),
        ("fal-ai/nano-banana-2", "Nano Banana 2", "2026-02-26", "nano-banana-2"),
        ("fal-ai/flux/dev", "FLUX.1 [dev]", "2025-04-01", "flux-1"),
        ("openai/gpt-image-2", "GPT Image 2 API", "2026-04-20", "gpt-image-2"),
        ("fal-ai/nano-banana", "Nano Banana", "2025-08-19", "nano-banana"),
        ("openai/gpt-image-2.6/sunburst/text-to-image", "GPT Image 2.6 Sunburst Text to Image", "2026-11-04", "gpt-26"),
        ("openai/gpt-image-2.5/flare/text-to-image", "GPT Image 2.5 Flare Text to Image", "2026-09-08", "gpt-25"),
        ("fal-ai/flux-2-pro", "Flux 2 Pro", "2025-11-23", "Flux2-Pro"),
        ("openai/gpt-image-2.6/flare/text-to-image", "GPT Image 2.6 Flare Text to Image", "2026-11-04", "gpt-26"),
        ("bytedance/seedream/v5.5/text-to-image", "Seedream 5.5 Text to Image", "2026-11-11", "seedream-5.5"),
        ("openai/gpt-image-2.5/sunburst/text-to-image", "GPT Image 2.5 Sunburst Text to Image", "2026-09-08", "gpt-25"),
        ("fal-ai/flux-pro/v1.1", "FLUX1.1 [pro]", "2025-01-16", "flux-pro"),
        ("fal-ai/flux-pro/v1.1-ultra", "FLUX1.1 [pro] ultra", "2024-12-17", "flux-pro"),
        ("fal-ai/z-image/turbo", "Z Image Turbo", "2025-11-26", "z-image-turbo"),
        ("meta/muse-image/text-to-image", "Meta Muse Image Text to Image", "2026-08-21", "meta-muse-image"),
        ("fal-ai/bytedance/seedream/v4.5/text-to-image", "Bytedance Seedream V4.5 Text To Image", "2025-12-03", "Seedream45"),
        ("bytedance/seedream/v5/pro/text-to-image", "Seedream 5.0 Pro Text to Image", "2026-07-07", "seedream-5-pro"),
        ("fal-ai/flux-2", "FLUX 2", "2025-11-23", "Flux2"),
        ("fal-ai/bytedance/seedream/v4/text-to-image", "Bytedance Seedream V4 Text To Image", "2025-09-09", "bytedance-image"),
        ("fal-ai/flux-lora", "FLUX.1 [dev] with LoRAs", "2024-08-01", "flux-lora"),
        ("fal-ai/flux-2/klein/9b", "FLUX.2 [klein] 9B", "2026-01-15", "klein"),
        ("blackforestlabs/flux-3.1/text-to-image", "Flux 3.1 Image", "2026-12-01", "bfl31"),
        ("blackforestlabs/flux-3/text-to-image", "Flux 3 Image", "2026-10-01", "flux-3-image"),
        ("fal-ai/flux-2/flash", "FLUX 2 Flash", "2025-12-16", "Flux2"),
        ("blackforestlabs/flux-3/klein/text-to-image", "FLUX.3 Klein", "2026-10-14", "flux-3-klein"),
        ("xai/grok-imagine-image", "Grok Imagine Image", "2026-01-29", "grok-imagine-image"),
        ("fal-ai/ideogram/v3", "Ideogram Text to Image", "2025-05-01", "ideogram-v3"),
        ("blackforestlabs/flux-3.1/fast/text-to-image", "Flux 3.1 Image Fast", "2026-12-03", "bfl31"),
        ("fal-ai/recraft/v3/text-to-image", "Recraft V3", "2025-05-07", "fal-ai/recraft/v3"),
        ("krea/v3/text-to-image", "Krea 3 Text to Image", "2026-10-14", "krea-v3"),
        ("fal-ai/flux-2/klein/4b", "FLUX.2 [klein] 4B", "2026-01-15", "klein"),
        ("fal-ai/flux-2/turbo", "FLUX 2 Turbo", "2025-12-16", "Flux2"),
        ("xai/grok-imagine-image/v2.0/text-to-image", "Grok Imagine Image 2.0", "2026-08-06", "imagine20"),
        ("ideogram/v4.6", "Ideogram 4.6 Text to Image", "2026-11-18", "ideogram46"),
        ("fal-ai/fast-sdxl", "Stable Diffusion XL", "2024-06-12", "stable-diffusion-xl"),
        ("microsoft/mai-image-2.7/text-to-image", "MAI-Image-2.7", "2026-11-14", "mai-image-2.7"),
        ("fal-ai/recraft/v4.1/text-to-image", "Recraft V4.1 Text to Image", "2026-05-14", "recraft-v4-1"),
        ("alibaba/qwen-image-3/text-to-image", "Qwen Image 3 Text to Image", "2026-07-21", "qwen-image-3"),
        ("bytedance/seedream/v5/flash/text-to-image", "Seedream", "2026-09-23", "seedream-5-flash"),
        ("fal-ai/recraft/v4.1/text-to-vector", "Recraft V4.1 Text to Vector", "2026-05-14", "recraft-v4-1"),
        ("microsoft/mai-image-2.7/flash/text-to-image", "MAI-Image-2.7 Flash", "2026-11-14", "mai-image-2.7"),
        ("ideogram/v4.5", "Ideogram V4.5 Text to Image", "2026-09-30", "ideogram45"),
        ("kling/v4/text-to-image", "Kling Image V4 Text to Image", "2026-11-11", "kling-v4-image"),
        ("fal-ai/krea-2/turbo", "Krea 2 Turbo", "2026-06-18", "Krea2-open"),
        ("fal-ai/flux-2-max", "Flux 2 Max", "2025-12-16", nil),
        ("fal-ai/flux-1/schnell", "FLUX.1 [schnell]", "2025-06-02", "flux-1-fast"),
        ("fal-ai/qwen-image", "Qwen Image", "2025-08-04", "qwen-image"),
        ("fal-ai/gemini-3-pro-image-preview", "Gemini 3 Pro Image Preview", "2025-11-20", "Gemini-3-Pro"),
        ("fal-ai/flux-pro/kontext/text-to-image", "FLUX.1 Kontext [pro]", "2025-05-28", "flux-pro-kontext"),
        ("minimax/h3-image/text-to-image", "MiniMax H3 Image Text to Image", "2026-11-10", "minimax-h3-image"),
        ("bytedance/seedream/v5/lite/text-to-image", "Seedream", "2026-07-08", "seedream-5.0"),
        ("fal-ai/gemini-25-flash-image", "Gemini 2.5 Flash Image", "2025-08-26", "gemini-25-flash"),
        ("fal-ai/z-image/turbo/lora", "Z Image Turbo Lora", "2025-12-01", "z-image-turbo"),
        ("fal-ai/patina/material", "PATINA", "2026-04-08", "patina"),
        ("ideogram/v4", "Ideogram V4.0 Text to Image", "2026-06-02", "ideogram/v4"),
        ("fal-ai/qwen-image-2512", "Qwen Image 2512", "2025-12-30", nil),
        ("fal-ai/recraft/v4/text-to-image", "Recraft V4", "2026-02-12", "recraft-v4"),
        ("fal-ai/krea-2/turbo/lora", "Krea 2 Text to Image Turbo LoRA", "2026-06-19", "Krea2-open"),
        ("krea/v2/large/text-to-image", "Krea 2 Large", "2026-05-27", "krea2"),
        ("google/nano-banana-lite", "Nano Banana Lite", "2026-06-30", "nano-banana-lite"),
        ("fal-ai/flux-2/lora", "FLUX 2 Lora", "2025-11-23", "Flux2"),
        ("fal-ai/recraft/v4.1/pro/text-to-image", "Recraft V4.1 Text to Image Pro", "2026-05-14", "recraft-v4-1"),
        ("fal-ai/flux-2-flex", "Flux 2 Flex", "2025-11-25", "Flex"),
        ("recraft/v4.1/flash/text-to-image", "Recraft V4.1 Flash Text to Image", "2026-09-20", "recraft-v4-1"),
        ("fal-ai/gemini-3.1-flash-image-preview", "Gemini 3.1 Flash Image Preview", "2026-02-26", "gemini-3.1-flash-image-preview"),
        ("xai/grok-imagine-image/quality/text-to-image", "Grok Imagine Image", "2026-04-09", "grok-imagine-image"),
        ("fal-ai/flux-general", "FLUX.1 [dev] with Controlnets and Loras", "2024-08-21", "flux-general"),
        ("krea/v2/medium/text-to-image", "Krea 2 Medium", "2026-05-27", "krea2"),
        ("fal-ai/flux-lora/inpainting", "FLUX.1 [dev] Inpainting with LoRAs", "2024-09-18", "flux-lora"),
        ("fal-ai/recraft/v4/text-to-vector", "Recraft V4 (Vector)", "2026-02-16", "recraft-v4"),
        ("ideogram/vector/text-to-vector", "Ideogram Vector", "2026-10-22", "ideogram-vector"),
        ("fal-ai/kling-image/o3/text-to-image", "Kling Image", "2026-02-03", "Kling-o3-Image"),
        ("fal-ai/recraft/v4/pro/text-to-image", "Recraft V4 Pro", "2026-02-12", "recraft-v4"),
        ("blackforestlabs/flux-3/klein/base/text-to-image/lora", "FLUX 3 Klein Base Text to Image LoRA", "2026-10-26", "flux-3-klein"),
        ("fal-ai/fast-lightning-sdxl", "Stable Diffusion XL Lightning", "2024-04-11", "stable-diffusion-xl-lightning"),
        ("fal-ai/recraft/v4.1/pro/text-to-vector", "Recraft V4.1 Text to Vector Pro", "2026-05-14", "recraft-v4-1"),
        ("fal-ai/moss-image", "MOSS Image", "2026-10-18", "moss-image"),
        ("fal-ai/minimax/image-01", "MiniMax (Hailuo AI) Text to Image", "2025-05-06", "minimax-image"),
        ("fal-ai/wan/v2.7/text-to-image", "Wan", "2026-04-01", "wan-27"),
        ("luma/agent/uni-1/v1/text-to-image", "Luma Uni-1 Text to Image", "2026-06-09", "uni-1"),
        ("luma/agent/uni-1/v1/max", "Luma Uni-1 Text to Image Max", "2026-06-09", "uni-1"),
        ("fal-ai/sana", "Sana", "2024-08-01", "sana"),
        ("fal-ai/kling-image/v3/text-to-image", "Kling Image", "2026-02-03", "Kling-v3-Image"),
        ("fal-ai/flux/krea", "FLUX.1 Krea [dev]", "2025-07-30", "krea-models"),
        ("fal-ai/hunyuan-image/v3/text-to-image", "Hunyuan Image", "2025-09-28", nil),
        ("blackforestlabs/flux-3/klein/text-to-image/lora", "FLUX 3 Klein Text to Image LoRA", "2026-10-26", "flux-3-klein"),
        ("fal-ai/wan/v2.7/pro/text-to-image", "Wan", "2026-04-01", "wan-27"),
        ("fal-ai/flux-pro/kontext/max/text-to-image", "FLUX.1 Kontext [max]", "2025-05-29", "flux-pro-kontext"),
        ("bria/fibo-2/generate", "Fibo 2.0 Generate", "2026-10-19", "bria-fibo-2"),
        ("fal-ai/qwen-image-2512/lora", "Qwen Image 2512", "2026-01-02", nil),
        ("fal-ai/z-image/turbo/tiling", "Z-Image Turbo Seamless Tiling", "2026-03-17", "z-image-turbo"),
        ("fal-ai/stable-diffusion-v35-large", "Stable Diffusion 3.5 Large", "2024-10-27", "sd35-large"),
        ("fal-ai/lora", "Stable Diffusion with LoRAs", "2023-09-26", "sd-loras"),
        ("fal-ai/ideogram/v2", "Ideogram V2", "2024-12-04", "ideogram"),
        ("fal-ai/ideogram/v3/generate-transparent", "Ideogram Transparent", "2026-04-07", nil),
        ("krea/v3/text-to-image/lora", "Krea 3 Text to Image LoRA", "2026-11-24", "krea-v3"),
        ("minimax/h3-image/highspeed/text-to-image", "MiniMax H3 Image Highspeed Text to Image", "2026-11-10", "minimax-h3-image"),
        ("recraft/v4/style/text-to-image", "Recraft V4 Styles Text to Image", "2026-08-26", "recraft-v4-new"),
        ("ideogram/v4/fast", "V4.0q [fast]", "2026-07-03", "ideogram/v4"),
        ("fal-ai/z-image/base", "Z Image Base", "2026-01-27", "z-image-turbo"),
        ("fal-ai/hidream-i1-full", "Hidream I1 Full", "2025-04-11", "hidream-i1-full"),
        ("fal-ai/flux-2-lora-gallery/realism", "FLUX 2 Lora Gallery Realism", "2025-11-25", "flux-2-lora-gallery"),
        ("fal-ai/hidream-i1-fast", "Hidream I1 Fast", "2025-04-11", nil),
        ("fal-ai/hidream-o1-image", "Hidream O1 Image", "2026-05-09", nil),
        ("krea/v2/medium/turbo/text-to-image", "Krea 2 Medium Text to Image Turbo", "2026-06-03", "krea2"),
        ("ideogram/v4/instant", "V4.0q [instant]", "2026-07-06", "ideogram/v4"),
        ("fal-ai/ernie-image/turbo", "Ernie Image Turbo", "2026-04-13", "ernie"),
        ("fal-ai/recraft/v4/pro/text-to-vector", "Recraft V4 Pro (Vector)", "2026-02-16", "recraft-v4"),
        ("fal-ai/flux-2/klein/9b/base/lora", "FLUX.2 [klein] 9B Base LoRA", "2026-01-19", "flux-2-klein-lora"),
        ("bytedance/seedream/v5/pro/us/text-to-image", "Seedream 5.0 Pro US Text to Image", "2026-11-14", "seedream-5-pro-us"),
        ("kling/v4/long-image", "Kling Image V4 Long Image", "2026-11-17", "kling-v4-image"),
        ("recraft/v4/style/pro/text-to-image", "Recraft V4 Styles Pro Text to Image", "2026-08-26", "recraft-v4-new"),
        ("fal-ai/phota", "Phota Text to Image", "2026-03-26", "Phota"),
        ("fal-ai/flux-2/klein/9b/base", "FLUX.2 [klein] 9B Base", "2026-01-15", "klein"),
        ("fal-ai/recraft-20b", "Recraft 20b", "2024-12-16", nil),
        ("fal-ai/flux-1/dev", "FLUX.1 [dev]", "2025-06-02", "flux-1-fast"),
        ("recraft/v4/style/text-to-vector", "Recraft V4 Styles Text to Vector", "2026-08-26", "recraft-v4-new"),
        ("fal-ai/illusion-diffusion", "Illusion Diffusion", "2024-02-13", nil),
        ("fal-ai/flux-1/krea", "FLUX.1 Krea [dev]", "2025-07-30", "krea-models-fast"),
        ("fal-ai/krea-2/turbo/style", "Krea 2 Text to Image Turbo Style", "2026-07-10", nil),
        ("fal-ai/recraft/v4.1/utility/text-to-image", "Recraft V4.1 Text to Image Utility", "2026-05-14", "recraft-v4-1"),
        ("fal-ai/hunyuan-image/v3/instruct/text-to-image", "Hunyuan Image 3.0 Instruct", "2026-01-28", "hunyuan-image-3"),
        ("fal-ai/wan-25-preview/text-to-image", "Wan 2.5 Text to Image", "2025-09-25", "wan-25-preview"),
        ("fal-ai/nucleus-image", "Nucleus Image", "2026-04-16", nil),
        ("fal-ai/ernie-image", "Ernie Image", "2026-04-10", "ernie"),
        ("wan/v2.6/text-to-image", "Wan v2.6 Text to Image", "2025-12-23", "v2.6"),
        ("fal-ai/sana/sprint", "Sana Sprint", "2025-03-31", "sana"),
        ("fal-ai/hidream-o1-image/dev", "Hidream O1 Image", "2026-05-09", nil),
        ("fal-ai/flux-krea-lora", "FLUX.1 Krea [dev] with LoRAs", "2025-08-01", "flux-krea-lora"),
        ("fal-ai/recraft/v4.1/utility/pro/text-to-image", "Recraft V4.1 Utility Text to Image", "2026-05-14", "recraft-v4-1"),
        ("fal-ai/flux-2/klein/9b/lora", "FLUX.2 [klein] 9B LoRA", "2026-03-17", "flux-2-klein-lora"),
        ("rundiffusion-fal/juggernaut-flux/pro", "Juggernaut Flux Pro", "2025-03-05", "rundiffusion-juggernaut-flux"),
        ("recraft/v4/style/pro/text-to-vector", "Recraft V4 Styles Pro Text to Vector", "2026-08-26", "recraft-v4-new"),
        ("fal-ai/z-image/base/lora", "Z Image Base Lora", "2026-01-27", "z-image-turbo"),
        ("bria/fibo/generate", "Fibo", "2025-10-29", nil),
        ("fal-ai/ideogram/v2a/turbo", "Ideogram V2A Turbo", "2025-02-27", "ideogram-v2a"),
        ("fal-ai/boogu-image", "Boogu Image", "2026-06-18", "boogu-image"),
        ("bria/fibo-gen-1.5/text-to-image", "Fibo Gen 1.5 Text to Image", "2026-08-18", nil),
        ("fal-ai/flux-2/klein/4b/base", "FLUX.2 [klein] 4B Base", "2026-01-15", "klein"),
        ("fal-ai/sana/v1.5/4.8b", "Sana v1.5 4.8B", "2025-03-31", "sana"),
        ("fal-ai/sana/v1.5/1.6b", "Sana v1.5 1.6B", "2025-03-31", "sana"),
        ("speridlabs/iris-z/small/text-to-image", "Iris-Z Small Text to Image", "2026-11-16", "iris-z"),
        ("fal-ai/flux-2-lora-gallery/ballpoint-pen-sketch", "Flux 2 Lora Gallery", "2025-11-25", "flux-2-lora-gallery"),
        ("fal-ai/hunyuan-image/v2.1/text-to-image", "Hunyuan Image", "2025-09-09", nil),
        ("fal-ai/flux-2-lora-gallery/digital-comic-art", "Flux 2 Lora Gallery", "2025-11-25", "flux-2-lora-gallery"),
        ("fal-ai/bria/text-to-image/base", "Bria Text-to-Image Base", "2024-12-19", "bria"),
        ("bria/fibo-lite/generate", "Fibo Lite", "2025-12-16", nil),
        ("fal-ai/flux-2/klein/4b/base/lora", "FLUX.2 [klein] 4B Base LoRA", "2026-01-19", "flux-2-klein-lora"),
        ("fal-ai/ideogram/v2/turbo", "Ideogram V2 Turbo", "2024-12-04", "ideogram-turbo"),
        ("fal-ai/flux-lora/stream", "Flux Lora", "2025-05-15", nil),
        ("fal-ai/flux-2-lora-gallery/hdr-style", "FLUX 2 Lora Gallery Hdr Style", "2025-11-25", "flux-2-lora-gallery"),
        ("rundiffusion-fal/juggernaut-flux/lightning", "Juggernaut Flux Lightning", "2025-03-05", "rundiffusion-juggernaut-flux"),
        ("fal-ai/flux/srpo", "FLUX.1 SRPO [dev]", "2025-09-15", "srpo-models-og"),
        ("fal-ai/flux-2/klein/4b/lora", "FLUX.2 [klein] 4B LoRA", "2026-03-17", "flux-2-klein-lora"),
        ("fal-ai/ernie-image/lora/turbo", "Ernie Image Lora Turbo", "2026-04-16", nil),
        ("fal-ai/flux-2-lora-gallery/satellite-view-style", "Flux 2 Lora Gallery", "2025-11-25", "flux-2-lora-gallery"),
        ("fal-ai/flux-2-lora-gallery/sepia-vintage", "Flux 2 Lora Gallery", "2025-11-25", "flux-2-lora-gallery"),
        ("fal-ai/flux-1/srpo", "FLUX.1 SRPO [dev]", "2025-09-15", "srpo-models"),
        ("speridlabs/iris-z/text-to-image", "Iris-Z Text to Image", "2026-11-16", "iris-z"),
        ("fal-ai/ernie-image/lora", "Ernie Image Lora", "2026-04-16", nil),
        ("ideogram/v4/lora", "Ideogram V4.0q Text to Image (LoRA)", "2026-06-08", "ideogram/v4"),
        ("fal-ai/ideogram/v2a", "Ideogram V2A", "2025-02-27", "ideogram-v2a"),
        ("fal-ai/vidu/q2/text-to-image", "Vidu", "2025-12-02", nil),
        ("fal-ai/flux-kontext-lora/text-to-image", "Flux Kontext Lora", "2025-06-25", "flux-kontext-lora"),
        ("speridlabs/iris-z/text-to-rgbd", "Iris-Z Text to RGB-D", "2026-11-16", "iris-z"),
        ("fal-ai/z-image/turbo/tiling/lora", "Z-Image Turbo Seamless Tiling Lora", "2026-03-17", "z-image-turbo"),
        ("fal-ai/bria/text-to-image/fast", "Bria Text-to-Image Fast", "2024-12-19", "bria"),
        ("rundiffusion-fal/juggernaut-flux/base", "Juggernaut Flux Base", "2025-03-05", "rundiffusion-juggernaut-flux"),
        ("speridlabs/iris-z/small/text-to-rgbd", "Iris-Z Small Text to RGB-D", "2026-11-16", "iris-z"),
        ("fal-ai/bria/text-to-image/hd", "Bria Text-to-Image HD", "2024-12-19", "bria"),
        ("bria/fibo-bbq-preview/generate", "Fibo Bbq Preview", "2026-03-02", nil),
        ("fal-ai/flux-pro/v1.1-ultra-finetuned", "FLUX1.1 [pro] ultra Fine-tuned", "2025-01-16", "flux-pro"),
        ("fal-ai/flux-krea-lora/stream", "Flux Krea Lora", "2025-08-01", nil),
        ("rundiffusion-fal/rundiffusion-photo-flux", "Rundiffusion Photo Flux", "2025-03-05", nil),
        ("microsoft/mai-image-2.5", "Mai Image 2.5 Text to Image", "2026-06-02", "mai-image-25"),
        ("microsoft/mai-image-2.5-pro", "MAI Image 2.5 Pro (Text to Image)", "2026-07-28", "mai-image-2.5-pro"),
        ("fal-ai/wan/v2.2-a14b/text-to-image/lora", "Wan v2.2 A14B Text-to-Image A14B with LoRAs", "2025-08-05", "wan-v22-lora"),
        ("fal-ai/wan/v2.2-5b/text-to-image", "Wan", "2025-08-05", "wan-v22"),
        ("fal-ai/wan/v2.2-a14b/text-to-image", "Wan", "2025-08-05", "wan-v22-large"),
]

@Suite("Model choice by fit: knowledge, inheritance and automatic setups")
struct ModelFitChoiceTests {
    private static func knowledge() throws -> ModelKnowledge { try ModelKnowledge.bundled() }

    /// The live catalog as image-generation listings with bundled identity and knowledge; `price` per endpoint.
    private static func liveImageIndex(price: (String) -> Double?) throws -> ModelCatalogIndex {
        let knowledge = try knowledge()
        let families = Set(knowledge.seed.identity.families.map(\.key))
        let listings = liveFalImageCatalog.map { row -> ModelListing in
            let identity = knowledge.identity(endpointID: row.id, displayName: row.name, groupKey: row.group)
            return ModelListing(
                id: row.id,
                displayName: row.name,
                kind: .image,
                tasks: [.imageConcept],
                isWorldModel: false,
                identity: identity,
                metadata: ModelEndpointMetadata(
                    displayName: row.name, category: "text-to-image", groupKey: row.group,
                    releaseDate: ISO8601DateFormatter().date(from: row.released + "T00:00:00Z")
                ),
                coverage: ModelCapabilityCoverage(),
                card: knowledge.card(for: identity, media: [.image]),
                isRecognizedFamily: families.contains(identity.familyKey),
                promptInput: nil,
                capabilities: [],
                maxDurationSeconds: nil,
                maxResolution: nil,
                unitPrice: price(row.id)
            )
        }
        return ModelSetupFixture.index(listings, unrunnable: [])
    }

    @Test("the automatic Image Generation setup of the live fal.ai catalog holds GPT Image and Nano Banana")
    func liveImageSetup() throws {
        let flagship = { (id: String) in id.contains("gpt-image") || id.contains("nano-banana") }
        let pricings: [(String) -> Double?] = [
            { _ in nil },
            { flagship($0) ? 10 : 0.001 },
            { flagship($0) ? 0.001 : 10 },
        ]
        var setups: [[String]] = []
        for price in pricings {
            let index = try Self.liveImageIndex(price: price)
            let ids = ModelSetupHeuristic.automaticIDs(for: .imageConcept, index: index, excluded: [])
            let families = ids.compactMap { index.listing($0)?.identity.familyKey }
            #expect(families.contains("gpt-image"), "\(ids)")
            #expect(families.contains("nano-banana"), "\(ids)")
            setups.append(ids)
        }
        #expect(Set(setups.map(Set.init)).count == 1, "price changes no pick: \(setups)")
    }

    @Test("price decides a setup pick only between candidates whose quality signals are equal")
    func priceOnlyBreaksTies() {
        func listing(_ id: String, _ family: String, _ confidence: ModelKnowledgeConfidence, tags: [String],
                     price: Double) -> ModelListing {
            let listing = ModelSetupFixture.listing(id, family: family, generation: "1", price: price)
            return ModelListing(
                id: listing.id, displayName: listing.displayName, kind: listing.kind, tasks: listing.tasks,
                isWorldModel: false, identity: listing.identity, metadata: listing.metadata, coverage: listing.coverage,
                card: ModelFamilyCard(
                    familyKey: family, strengths: confidence == .unrated ? [] : ["Claim"], tags: tags,
                    source: confidence == .unrated ? nil : "https://example.com", confidence: confidence
                ),
                isRecognizedFamily: true, promptInput: nil, capabilities: [], maxDurationSeconds: nil,
                maxResolution: nil, unitPrice: price
            )
        }
        let audio = ModelKnowledgeTag.nativeAudio
        let references = ModelKnowledgeTag.references
        func first(_ listings: [ModelListing]) -> String? { ModelSetupFixture.automaticIDs(listings).first }

        #expect(first([listing("cheap", "a", .unrated, tags: [], price: 0.01),
                       listing("evidenced", "b", .researched, tags: [audio], price: 9)]) == "evidenced",
                "evidenced knowledge outranks a lower price")
        #expect(first([listing("cheap", "a", .researched, tags: [audio], price: 0.01),
                       listing("fits", "b", .researched, tags: [audio, references], price: 9)]) == "fits",
                "a wider evidenced fit outranks a lower price")
        #expect(first([listing("dear", "a", .researched, tags: [audio], price: 9),
                       listing("cheap", "b", .researched, tags: [audio], price: 0.01)]) == "cheap",
                "equal signals fall back to price")
        #expect(!ModelSetupHeuristic.fitTags.contains(ModelKnowledgeTag.fastIteration),
                "speed is the draft tier's job, not fit")
    }

    @Test("a newer generation inherits the card of its line and variant until it has its own, marked inherited")
    func inheritance() throws {
        let seed = try BundledModelKnowledge.load()
        let knowledge = ModelKnowledge(seed: ModelKnowledgeSeed(
            schema: seed.schema, observedAt: seed.observedAt, identity: seed.identity, tagVocabulary: seed.tagVocabulary,
            cards: seed.cards.filter { !($0.familyKey == "gpt-image" && $0.generation == "2.6") },
            unlistedEndpointIDs: seed.unlistedEndpointIDs
        ))
        func card(_ id: String) -> ModelFamilyCard? {
            knowledge.card(for: knowledge.identity(endpointID: id), media: [.image])
        }
        let sunburst = try #require(card("openai/gpt-image-2.6/sunburst/text-to-image"))
        #expect(sunburst.variant == "Sunburst" && sunburst.confidence == .verified)
        #expect(sunburst.inheritedFromGeneration == "2.5" && sunburst.isInherited)
        #expect(card("openai/gpt-image-2.6/flare/edit")?.inheritedFromGeneration == "2.5")
        #expect(card("openai/gpt-image-2.6/flare/edit")?.variant == "Flare")
        let own = try #require(card("openai/gpt-image-2.5/sunburst/edit"))
        #expect(own.confidence == .verified && !own.isInherited)
        #expect(card("openai/gpt-image-2/text-to-image")?.confidence == .unrated, "an older generation inherits nothing")

        let bundled = try Self.knowledge()
        let rated = bundled.card(
            for: bundled.identity(endpointID: "openai/gpt-image-2.6/sunburst/text-to-image"), media: [.image]
        )
        #expect(rated?.confidence == .verified && rated?.inheritedFromGeneration == "2.5" && rated?.variant == "Sunburst",
                "vendor research of a newer generation does not displace the owner-verified rating of its line")
        let ownCard = bundled.card(for: bundled.identity(endpointID: "google/nano-banana-3"), media: [.image])
        #expect(ownCard?.generation == "3" && ownCard?.isInherited == false,
                "a generation whose own card is as strong as its line's keeps it")
    }

    @Test("an image card never describes a video endpoint of the same family and generation")
    func modalityScope() throws {
        let knowledge = try Self.knowledge()
        let image = knowledge.identity(endpointID: "blackforestlabs/flux-3.1/text-to-image")
        #expect(knowledge.card(for: image, media: [.image])?.confidence == .researched)
        let video = knowledge.identity(endpointID: "blackforestlabs/flux-3.1/text-to-video")
        #expect(video.generation == "3.1")
        #expect(knowledge.card(for: video, media: [.video])?.confidence == .unrated)
        #expect(knowledge.seed.cards.filter { $0.confidence == .researched }.allSatisfy { $0.modality != nil })
        let flash = knowledge.identity(endpointID: "bytedance/seedance-2.6/flash/text-to-video")
        #expect(knowledge.card(for: flash, media: [.video])?.confidence == .researched)
        #expect(knowledge.card(for: flash, media: [.image])?.confidence == .unrated, "nor does a video card describe an image endpoint")
    }

    @Test("Google's Gemini image ids resolve to their Nano Banana model; Gemini speech stays Gemini")
    func geminiImageAliases() throws {
        let knowledge = try Self.knowledge()
        func identity(_ id: String) -> ModelIdentity { knowledge.identity(endpointID: id) }
        let expected: [(String, String?, String?)] = [
            ("google/gemini-3-pro-image", nil, "Pro"),
            ("google/gemini-3.1-flash-image", "2", nil),
            ("google/gemini-3.1-flash-lite-image", "2", "Lite"),
            ("google/gemini-2.5-flash-image", nil, nil),
            ("fal-ai/gemini-25-flash-image/edit", nil, nil),
        ]
        for (id, generation, variant) in expected {
            let parsed = identity(id)
            #expect(parsed.familyKey == "nano-banana", "\(id)")
            #expect(parsed.generation == generation && parsed.variantLabel == variant, "\(id)")
            let card = knowledge.card(for: parsed, media: [.image])
            #expect(card?.confidence == .researched, "\(id)")
        }
        #expect(identity("google/gemini-3-pro-image").tier == .premium)
        #expect(knowledge.card(for: identity("google/gemini-3-pro-image"), media: [.image])?.variant == "Pro")
        #expect(knowledge.card(for: identity("google/gemini-3.1-flash-image"), media: [.image])?.generation == "2")
        #expect(identity("google/gemini-3.1-flash-tts").familyKey == "gemini")
    }

    @Test("every researched card cites a page of the model's owner")
    func researchedSourcesAreOwnerPages() throws {
        let seed = try BundledModelKnowledge.load()
        let researchFamily = ["nano-banana": "gemini-image"]
        for card in seed.cards where card.confidence == .researched {
            let hosts = ModelCapabilityResearchSourceAuthority.modelOwnerHosts[
                researchFamily[card.familyKey] ?? card.familyKey, default: []
            ]
            let host = try #require(card.source.flatMap { URL(string: $0)?.host(percentEncoded: false) }, "\(card.familyKey)")
            #expect(hosts.contains { host == $0 || host.hasSuffix(".\($0)") }, "\(card.familyKey): \(host)")
        }
    }
}
