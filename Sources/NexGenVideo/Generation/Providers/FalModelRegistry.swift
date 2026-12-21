import Foundation

// Curated fal.ai model catalog plus the per-model request "dialect" the runtime
// needs to map our generic params onto each model's `input` schema and to read
// its result. `entries` feeds the shared ModelCatalog (and thus the UI + agent);
// `model(for:)` gives the runtime the encoding recipe.
//
// Scope: text-driven generation plus the reference-driven variants that the fal
// storage upload now feeds — image-to-video (`image_url`), image edit
// (`image_urls`), and Seedance 2.0 reference-to-video (`image_urls` /
// `video_urls` / `audio_urls`). Each model's caps advertise exactly the
// reference inputs it accepts so the UI never offers an input that can't run.

enum FalImageSizeMode: Sendable {
    case imageSizeEnum   // `image_size`: square_hd / landscape_16_9 / …
    case aspectRatio     // `aspect_ratio`: "16:9" passthrough
    case none            // model takes no size param (e.g. Gemini edit)
}

enum FalImageRefField: Sendable {
    case none            // no input image (text-to-image)
    case single          // `image_url` (FLUX Kontext)
    case array           // `image_urls` (Gemini / nano-banana edit)
}

enum FalDurationMode: Sendable, Equatable {
    case plainSeconds    // "5"   (Kling, Seedance, Hailuo)
    case secondsSuffix   // "8s"  (Veo)
    case secondsOrAuto   // "4"..."30" or "auto" (Seedance 2.5 and 2.6)
}

enum FalAudioMode: Sendable {
    case tts             // { text, voice } → audio.url
    case soundEffect     // { text }        → audio.url
    case music           // { prompt, seconds_total } → audio_file.url
    case musicMs         // ElevenLabs Music: { prompt, music_length_ms, force_instrumental } → audio.url
}

enum FalUpscaleKind: Sendable {
    case image           // `image_url` in → `image.url` out (single object)
    case video           // `video_url` in → `video.url` out
}

enum FalUpscaleScaleField: Sendable {
    case upscaleFactor
    case desiredIncrease
}

struct FalModel: Sendable {
    var entry: CatalogEntry
    var imageSize: FalImageSizeMode = .imageSizeEnum
    var imageRef: FalImageRefField = .none
    var imageSendsResolution = false
    var imageSendsQuality = false
    var videoDuration: FalDurationMode = .plainSeconds
    var videoSendsAspectRatio: Bool = true
    var videoSendsResolution: Bool = false
    var videoGeneratesAudio: Bool = false
    var videoImageRef: Bool = false   // image-to-video: emit `image_url` from the reference image
    var videoReferenceArrays: Bool = false   // reference-to-video: emit image_urls/video_urls/audio_urls
    var audioMode: FalAudioMode = .tts
    var upscaleKind: FalUpscaleKind? = nil
    var videoFirstLastFrames: Bool = false
    var productionQualityTargetIDs: [String] = []
    var imageUsesCustomSize = false
    var imageSendsOutputOptions = false
    var imageSendsMask = false
    var upscaleScaleField: FalUpscaleScaleField = .upscaleFactor
    var schemaDialect: FalSchemaDialect? = nil
}

extension FalModel {
    static func schemaModel(
        from contract: FalEndpointContract,
        displayName: String? = nil
    ) -> Result<FalModel, FalSchemaExclusion> {
        FalSchemaDialect.make(contract: contract).map { (dialect: FalSchemaDialect) -> FalModel in
            var model = dialect.falModel(displayName: displayName ?? contract.metadata.displayName)
            var entry = model.entry
            entry.offers = [ProviderOffer(
                provider: .fal,
                providerRef: contract.endpointID,
                productionQualityTargetIDs: FalModelRegistry.productionQualityTargets(for: model),
                productionInputPolicy: FalModelRegistry.productionInputPolicy(for: entry),
                resolvedVideoCapabilities: FalModelRegistry.resolvedVideoCapabilities(
                    for: entry,
                    supportsNativeAudio: model.videoGeneratesAudio
                )
            )]
            model.entry = entry
            return model
        }
    }
}

enum FalModelRegistry {
    static let models: [FalModel] = (
        imageModels + videoModels + audioModels + upscaleModels
    ).map { model in
        var resolved = model
        var e = resolved.entry
        // ElevenLabs-family models are served BOTH directly by ElevenLabs and by fal's hosted
        // endpoint; everything else here is fal. Declared as data — the resolver routes on this.
        e.offers = ElevenLabsClient.directFalEndpointIDs.contains(e.id)
            ? [ProviderOffer(provider: .elevenlabs, providerRef: e.id), ProviderOffer(provider: .fal, providerRef: e.id)]
            : [ProviderOffer(
                provider: .fal,
                providerRef: e.id,
                productionQualityTargetIDs: productionQualityTargets(for: model),
                productionInputPolicy: productionInputPolicy(for: e),
                resolvedVideoCapabilities: resolvedVideoCapabilities(
                    for: e,
                    supportsNativeAudio: model.videoGeneratesAudio
                )
            )]
        resolved.entry = e
        return resolved
    }
    static let entries: [CatalogEntry] = models.map(\.entry)

    private static let byId: [String: FalModel] =
        Dictionary(models.map { ($0.entry.id, $0) }, uniquingKeysWith: { a, _ in a })

    static func model(for id: String) -> FalModel? { model(for: id, runtime: .shared) }

    /// Curated first; the runtime store only answers for endpoints the curated list does not cover.
    static func model(for id: String, runtime: FalRuntimeCatalog) -> FalModel? {
        byId[id] ?? runtime.model(for: id)
    }

    /// Live fal endpoint ids that serve a curated model, preferred first.
    static func liveEndpointAliases(for internalID: String) -> [String] {
        switch internalID {
        case "fal-ai/gemini-25-flash-image/edit":
            ["fal-ai/nano-banana/edit", internalID]
        case let id where id.hasPrefix("fal-ai/gpt-image-2"):
            ["openai/" + String(id.dropFirst("fal-ai/".count)), id]
        default:
            [internalID]
        }
    }

    static let curatedEndpointCoverage: Set<String> = Set(models.flatMap { liveEndpointAliases(for: $0.entry.id) })

    static func gptImage25VerifiedGenerationPriceUSD(
        modelID: String,
        resolution: String?,
        quality: String?,
        outputCount: Int,
        promptUTF8ByteCount: Int = 0
    ) -> Double? {
        guard modelID.contains("gpt-image-2.5"),
              modelID.hasSuffix("/text-to-image"),
              let resolution, let quality,
              let price = gptImage25GeneratePrices["\(resolution)|\(quality)"] else {
            return nil
        }
        let textInputCeiling = Double(max(0, promptUTF8ByteCount)) * 5.0 / 1_000_000.0
        return price * Double(max(1, outputCount)) + textInputCeiling
    }

    // MARK: - Image (text-to-image)

    private static let imageAspects = ["1:1", "16:9", "9:16", "4:3", "3:4"]
    private static let nanoBanana2Aspects = [
        "auto", "21:9", "16:9", "3:2", "4:3", "5:4", "1:1", "4:5",
        "3:4", "2:3", "9:16", "4:1", "1:4", "8:1", "1:8",
    ]
    private static let nanoBananaProAspects = [
        "auto", "21:9", "16:9", "3:2", "4:3", "5:4", "1:1", "4:5",
        "3:4", "2:3", "9:16",
    ]
    private static let nanoBananaTextAspects = [
        "1:1", "21:9", "16:9", "3:2", "4:3", "5:4", "4:5", "3:4", "2:3", "9:16",
    ]
    private static let gptImage25Aspects = ["1:1", "16:9", "9:16", "4:3", "3:4", "3:2", "2:3", "auto"]
    private static let gptImage25Resolutions = [
        "auto", "1024x768", "768x1024", "1024x1024", "1024x1536", "1536x1024",
        "1920x1080", "1080x1920", "2560x1440", "1440x2560", "3840x2160", "2160x3840",
    ]
    private static let gptImage25Qualities = ["auto", "low", "medium", "high", "xhigh", "max"]
    private static let gptImage25Backgrounds = ["auto", "transparent", "opaque"]
    private static let gptImage25OutputFormats = ["png", "jpeg", "webp"]
    private static let gptImage25GeneratePrices: [String: Double] = [
        "1024x768|low": 0.0041, "1024x768|medium": 0.0091, "1024x768|high": 0.0362,
        "1024x768|xhigh": 0.06420, "1024x768|max": 0.14445,
        "1024x1024|low": 0.0060, "1024x1024|medium": 0.0133, "1024x1024|high": 0.0528,
        "1024x1024|xhigh": 0.09366, "1024x1024|max": 0.21072,
        "1024x1536|low": 0.0048, "1024x1536|medium": 0.0104, "1024x1536|high": 0.0413,
        "1024x1536|xhigh": 0.07377, "1024x1536|max": 0.16464,
        "1920x1080|low": 0.0045, "1920x1080|medium": 0.0096, "1920x1080|high": 0.0395,
        "1920x1080|xhigh": 0.07041, "1920x1080|max": 0.15840,
        "2560x1440|low": 0.0062, "2560x1440|medium": 0.0144, "2560x1440|high": 0.0554,
        "2560x1440|xhigh": 0.09828, "2560x1440|max": 0.22110,
        "3840x2160|low": 0.0112, "3840x2160|medium": 0.0260, "3840x2160|high": 0.1002,
        "3840x2160|xhigh": 0.17790, "3840x2160|max": 0.40026,
    ]

    private static let imageModels: [FalModel] = [
        gptImage25(
            "fal-ai/gpt-image-2.5/flare/text-to-image",
            "GPT Image 2.5 Flare"
        ),
        gptImage25(
            "fal-ai/gpt-image-2.5/flare/edit",
            "GPT Image 2.5 Flare (edit)",
            edit: true
        ),
        gptImage25(
            "fal-ai/gpt-image-2.5/sunburst/text-to-image",
            "GPT Image 2.5 Sunburst"
        ),
        gptImage25(
            "fal-ai/gpt-image-2.5/sunburst/edit",
            "GPT Image 2.5 Sunburst (edit)",
            edit: true
        ),
        image("fal-ai/flux/schnell", "FLUX.1 [schnell]"),
        image("fal-ai/flux/dev", "FLUX.1 [dev]"),
        image("fal-ai/flux-pro/v1.1", "FLUX1.1 [pro]"),
        image("fal-ai/flux-pro/v1.1-ultra", "FLUX1.1 [pro] Ultra", size: .aspectRatio),
        image("fal-ai/recraft/v3/text-to-image", "Recraft V3", maxImages: 1),
        image("fal-ai/ideogram/v3", "Ideogram V3"),
        image("fal-ai/imagen4", "Imagen 4", size: .aspectRatio),
        image("fal-ai/qwen-image", "Qwen-Image"),
        image("fal-ai/stable-diffusion-v35-large", "Stable Diffusion 3.5 Large"),
        image(
            "fal-ai/nano-banana", "Nano Banana (Gemini 2.5 Flash)",
            size: .aspectRatio, aspectRatios: nanoBananaTextAspects
        ),
        image(
            "fal-ai/nano-banana-2", "Nano Banana 2",
            size: .aspectRatio, aspectRatios: nanoBanana2Aspects,
            resolutions: ["1K", "2K", "4K", "0.5K"]
        ),
        image(
            "fal-ai/nano-banana-pro", "Nano Banana Pro",
            size: .aspectRatio, aspectRatios: nanoBananaProAspects,
            resolutions: ["1K", "2K", "4K"]
        ),
        // Image-to-image / edit (needs a reference image — uses the fal storage upload).
        imageEdit(
            "fal-ai/flux-pro/kontext", "FLUX.1 Kontext [pro]",
            size: .aspectRatio, ref: .single, maxReferences: 1
        ),
        imageEdit(
            "fal-ai/gemini-25-flash-image/edit",
            "Nano Banana (Gemini 2.5 Flash)",
            size: .aspectRatio,
            ref: .array,
            maxReferences: 3,
            aspectRatios: nanoBananaProAspects
        ),
        imageEdit(
            "fal-ai/nano-banana-2/edit", "Nano Banana 2 (edit)",
            size: .aspectRatio, ref: .array, maxReferences: 14,
            aspectRatios: nanoBanana2Aspects,
            resolutions: ["1K", "2K", "4K", "0.5K"]
        ),
        imageEdit(
            "fal-ai/nano-banana-pro/edit", "Nano Banana Pro (edit)",
            size: .aspectRatio, ref: .array, maxReferences: 14,
            aspectRatios: nanoBananaProAspects,
            resolutions: ["1K", "2K", "4K"]
        ),
    ]

    private static func gptImage25(
        _ id: String,
        _ name: String,
        edit: Bool = false
    ) -> FalModel {
        let sunburst = id.contains("sunburst")
        let strengths: [String]
        let bestFor: String
        switch (sunburst, edit) {
        case (false, false):
            strengths = ["Fast image generation", "High-resolution output", "Transparent output"]
            bestFor = "Default sketches, storyboards, Bible sheets, and frames"
        case (false, true):
            strengths = ["Up to 16 references", "Mask-guided edits", "Transparent output"]
            bestFor = "Default reference-guided Bible sheets and frame edits"
        case (true, false):
            strengths = ["Precise instruction following", "Identity preservation", "High-resolution output"]
            bestFor = "Precision-critical keyframes and identity-sensitive images"
        case (true, true):
            strengths = ["Precise masked edits", "Up to 16 references", "Identity preservation"]
            bestFor = "Precision-critical reference edits and hero keyframes"
        }
        return FalModel(
            entry: CatalogEntry(
                id: id,
                kind: .image,
                displayName: name,
                allowedEndpoints: [id],
                responseShape: .images,
                uiCapabilities: .image(ImageCaps(
                    resolutions: gptImage25Resolutions,
                    aspectRatios: gptImage25Aspects,
                    qualities: gptImage25Qualities,
                    supportsImageReference: edit,
                    requiresImageReference: edit,
                    maxReferenceImages: edit ? 16 : 0,
                    maxImages: 10,
                    backgrounds: gptImage25Backgrounds,
                    outputFormats: gptImage25OutputFormats,
                    defaultOutputFormat: "png",
                    supportsOutputCompression: true,
                    supportsMask: edit,
                    customSize: ImageCustomSizeCaps(
                        dimensionMultiple: 16,
                        maxEdge: 3_840,
                        minPixels: 655_360,
                        maxPixels: 8_294_400,
                        minAspectRatio: 1.0 / 3.0,
                        maxAspectRatio: 3.0
                    )
                )),
                qualities: gptImage25Qualities,
                card: ModelCard(
                    strengths: strengths,
                    weaknesses: nil,
                    bestFor: bestFor,
                    rank: sunburst ? 2 : 1,
                    tags: ["GPT Image 2.5", edit ? "edit" : "text-to-image"]
                )
            ),
            imageSize: .imageSizeEnum,
            imageRef: edit ? .array : .none,
            imageSendsQuality: true,
            productionQualityTargetIDs: gptImage25Qualities,
            imageUsesCustomSize: true,
            imageSendsOutputOptions: true,
            imageSendsMask: edit
        )
    }

    private static func image(
        _ id: String, _ name: String,
        size: FalImageSizeMode = .imageSizeEnum, maxImages: Int = 4,
        aspectRatios: [String] = imageAspects,
        resolutions: [String]? = nil, qualities: [String]? = nil
    ) -> FalModel {
        FalModel(
            entry: CatalogEntry(
                id: id, kind: .image, displayName: name,
                allowedEndpoints: [id], responseShape: .images,
                uiCapabilities: .image(ImageCaps(
                    resolutions: resolutions, aspectRatios: aspectRatios, qualities: qualities,
                    supportsImageReference: false, maxReferenceImages: 0,
                    maxImages: maxImages
                ))
            ),
            imageSize: size,
            imageSendsResolution: resolutions != nil,
            imageSendsQuality: qualities != nil,
            productionQualityTargetIDs: qualities ?? []
        )
    }

    private static func imageEdit(
        _ id: String, _ name: String, size: FalImageSizeMode, ref: FalImageRefField,
        maxReferences: Int, aspectRatios: [String] = imageAspects,
        resolutions: [String]? = nil, qualities: [String]? = nil
    ) -> FalModel {
        FalModel(
            entry: CatalogEntry(
                id: id, kind: .image, displayName: name,
                allowedEndpoints: [id], responseShape: .images,
                uiCapabilities: .image(ImageCaps(
                    resolutions: resolutions, aspectRatios: aspectRatios, qualities: qualities,
                    supportsImageReference: true, requiresImageReference: true,
                    maxReferenceImages: maxReferences,
                    maxImages: 1
                ))
            ),
            imageSize: size, imageRef: ref,
            imageSendsResolution: resolutions != nil,
            imageSendsQuality: qualities != nil,
            productionQualityTargetIDs: qualities ?? []
        )
    }

    static func discoveredEntries(availableModelIds: Set<String>) -> [CatalogEntry] {
        liveEntries(availableModelIds: availableModelIds).filter { $0.kind == .image }
    }

    /// Curated entries of every modality whose fal endpoint is live, each with its fal offer only.
    static func liveEntries(availableModelIds: Set<String>) -> [CatalogEntry] {
        models.compactMap { model -> CatalogEntry? in
            let aliases = liveEndpointAliases(for: model.entry.id)
            guard let liveEndpoint = aliases.first(where: availableModelIds.contains) else { return nil }
            var entry = model.entry
            entry.offers = [ProviderOffer(
                provider: .fal,
                providerRef: liveEndpoint,
                productionQualityTargetIDs: productionQualityTargets(for: model),
                productionInputPolicy: productionInputPolicy(for: entry),
                resolvedVideoCapabilities: resolvedVideoCapabilities(
                    for: entry,
                    supportsNativeAudio: model.videoGeneratesAudio
                )
            )]
            return entry
        }
    }

    static func productionQualityTargets(for model: FalModel) -> [String]? {
        model.productionQualityTargetIDs.isEmpty ? nil : model.productionQualityTargetIDs
    }

    static func productionInputPolicy(
        for entry: CatalogEntry
    ) -> ProviderProductionInputPolicyV1? {
        guard case .video(let capabilities) = entry.uiCapabilities else { return nil }
        return ProviderProductionInputPolicyV1(videoCapabilities: capabilities)
    }

    static func resolvedVideoCapabilities(
        for entry: CatalogEntry,
        supportsNativeAudio: Bool
    ) -> ResolvedVideoOfferingCapabilitiesV1? {
        guard case .video(let capabilities) = entry.uiCapabilities else { return nil }
        return ResolvedVideoOfferingCapabilitiesV1(
            videoCapabilities: capabilities,
            supportsNativeAudio: supportsNativeAudio
        )
    }

    // MARK: - Video (text-to-video)

    // Seedance 2.0 aspect set (verified: fal-ai/seedance-2.0-api). Adds 21:9
    // ultrawide over the 1.0 set; "auto" is a provider default we don't surface.
    private static let seedance2Aspects = ["16:9", "9:16", "1:1", "4:3", "3:4", "21:9"]
    private static let seedance26Resolutions = ["720p", "1080p", "4k"]

    private static let videoModels: [FalModel] = [
        video("fal-ai/kling-video/v2.5-turbo/pro/text-to-video", "Kling 2.5 Turbo Pro",
              durations: [5, 10], aspects: ["16:9", "9:16", "1:1"]),
        video("fal-ai/bytedance/seedance/v1/pro/text-to-video", "Seedance 1.0 Pro",
              durations: [5, 10], aspects: ["16:9", "9:16", "1:1", "4:3", "3:4"],
              resolutions: ["480p", "720p", "1080p"], sendsResolution: true),
        // Seedance 2.0 — ByteDance's namespace on fal (no `fal-ai/` prefix; the
        // queue path IS the id, verified against the official examples + fal.run
        // cURL). Native audio (`generate_audio`, default true), up to 15s. GA
        // endpoints cap at 720p.
        video("bytedance/seedance-2.0/text-to-video", "Seedance 2.0",
              durations: [5, 10, 15], aspects: seedance2Aspects,
              resolutions: ["480p", "720p"], sendsResolution: true, generatesAudio: true),
        // Reference-to-video: up to 9 image + 3 video + 3 audio refs (≤12 total),
        // bound in the prompt as @Image1/@Video1/@Audio1. This is the multi-ref
        // consistency path the musicvideo pack drives via seedance_input_mode=reference.
        videoRef("bytedance/seedance-2.0/reference-to-video", "Seedance 2.0 (reference)",
                 durations: [5, 10, 15], aspects: seedance2Aspects, resolutions: ["480p", "720p"],
                 maxImages: 9, maxVideos: 3, maxAudios: 3, maxTotal: 12),
        video("fal-ai/veo3", "Veo 3",
              durations: [4, 6, 8], aspects: ["16:9", "9:16"], resolutions: ["720p", "1080p"],
              duration: .secondsSuffix, sendsResolution: true, generatesAudio: true),
        video("fal-ai/minimax/hailuo-02/standard/text-to-video", "Hailuo 02 Standard",
              durations: [6, 10], aspects: ["16:9", "9:16"], sendsAspect: false),
        // Image-to-video: the input image is a required image reference; aspect is image-driven.
        video("fal-ai/kling-video/v2.5-turbo/pro/image-to-video", "Kling 2.5 Turbo Pro (image)",
              durations: [5, 10], aspects: ["16:9", "9:16"], sendsAspect: false, i2v: true),
        video("fal-ai/bytedance/seedance/v1/pro/image-to-video", "Seedance 1.0 Pro (image)",
              durations: [5, 10], aspects: ["16:9", "9:16"], resolutions: ["480p", "720p", "1080p"],
              sendsAspect: false, sendsResolution: true, i2v: true),
        video("bytedance/seedance-2.0/image-to-video", "Seedance 2.0 (image)",
              durations: [5, 10, 15], aspects: ["16:9", "9:16"], resolutions: ["480p", "720p"],
              sendsAspect: false, sendsResolution: true, generatesAudio: true, i2v: true),
        videoRange("bytedance/seedance-2.5/text-to-video", "Seedance 2.5",
                   range: .init(min: 4, max: 30), supportsAuto: true,
                   aspects: seedance2Aspects, resolutions: ["480p", "720p"],
                   sendsResolution: true, generatesAudio: true),
        videoRange("bytedance/seedance-2.5/image-to-video", "Seedance 2.5 (image)",
                   range: .init(min: 4, max: 30), supportsAuto: true,
                   aspects: ["16:9", "9:16"], resolutions: ["480p", "720p"],
                   sendsAspect: false, sendsResolution: true, generatesAudio: true,
                   i2v: true, firstLastFrames: true),
        videoRef("bytedance/seedance-2.5/reference-to-video", "Seedance 2.5 (reference)",
                 durations: [], durationRange: .init(min: 4, max: 30), supportsAuto: true,
                 aspects: seedance2Aspects, resolutions: ["480p", "720p"],
                 maxImages: 30, maxVideos: 10, maxAudios: 10, maxTotal: 50,
                 maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil,
                 durationMode: .secondsOrAuto),
        // Seedance 2.6: the 2.5 request shape without 480p and without a draft switch; fal has no
        // Flash, US or draft/complete endpoint for it (OpenAPI schemas read 2026-12-21).
        videoRange("bytedance/seedance-2.6/text-to-video", "Seedance 2.6",
                   range: .init(min: 4, max: 30), supportsAuto: true,
                   aspects: seedance2Aspects, resolutions: seedance26Resolutions,
                   sendsResolution: true, generatesAudio: true),
        videoRange("bytedance/seedance-2.6/image-to-video", "Seedance 2.6 (image)",
                   range: .init(min: 4, max: 30), supportsAuto: true,
                   aspects: ["16:9", "9:16"], resolutions: seedance26Resolutions,
                   sendsAspect: false, sendsResolution: true, generatesAudio: true,
                   i2v: true, firstLastFrames: true),
        videoRef("bytedance/seedance-2.6/reference-to-video", "Seedance 2.6 (reference)",
                 durations: [], durationRange: .init(min: 4, max: 30), supportsAuto: true,
                 aspects: seedance2Aspects, resolutions: seedance26Resolutions,
                 maxImages: 30, maxVideos: 10, maxAudios: 10, maxTotal: 50,
                 maxCombinedVideoRefSeconds: 30.2, maxCombinedAudioRefSeconds: 30.2,
                 durationMode: .secondsOrAuto),
    ]

    private static func video(
        _ id: String, _ name: String,
        durations: [Int], aspects: [String], resolutions: [String]? = nil,
        duration: FalDurationMode = .plainSeconds,
        sendsAspect: Bool = true, sendsResolution: Bool = false, generatesAudio: Bool = false,
        i2v: Bool = false
    ) -> FalModel {
        FalModel(
            entry: CatalogEntry(
                id: id, kind: .video, displayName: name,
                allowedEndpoints: [id], responseShape: .video,
                uiCapabilities: .video(videoCaps(durations: durations, aspects: aspects, resolutions: resolutions, requiresImage: i2v))
            ),
            videoDuration: duration,
            videoSendsAspectRatio: sendsAspect,
            videoSendsResolution: sendsResolution,
            videoGeneratesAudio: generatesAudio,
            videoImageRef: i2v
        )
    }

    private static func videoCaps(durations: [Int], aspects: [String], resolutions: [String]?, requiresImage: Bool = false) -> VideoCaps {
        VideoCaps(
            durations: durations, resolutions: resolutions, aspectRatios: aspects,
            supportsFirstFrame: false, supportsLastFrame: false,
            maxReferenceImages: requiresImage ? 1 : 0, maxReferenceVideos: 0, maxReferenceAudios: 0,
            maxTotalReferences: requiresImage ? 1 : 0, maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil,
            framesAndReferencesExclusive: false, referenceTagNoun: "reference",
            requiresSourceVideo: false, requiresReferenceImage: requiresImage
        )
    }

    private static func videoRange(
        _ id: String, _ name: String,
        range: VideoDurationCapabilities.Range, supportsAuto: Bool,
        aspects: [String], resolutions: [String]?,
        sendsAspect: Bool = true, sendsResolution: Bool = false,
        generatesAudio: Bool = false, i2v: Bool = false, firstLastFrames: Bool = false
    ) -> FalModel {
        FalModel(
            entry: CatalogEntry(
                id: id, kind: .video, displayName: name,
                allowedEndpoints: [id], responseShape: .video,
                uiCapabilities: .video(VideoCaps(
                    durations: [], durationRange: range, supportsAutomaticDuration: supportsAuto,
                    resolutions: resolutions, aspectRatios: aspects,
                    supportsFirstFrame: firstLastFrames, supportsLastFrame: firstLastFrames,
                    maxReferenceImages: i2v && !firstLastFrames ? 1 : 0, maxReferenceVideos: 0,
                    maxReferenceAudios: 0, maxTotalReferences: i2v && !firstLastFrames ? 1 : 0,
                    maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil,
                    framesAndReferencesExclusive: false, referenceTagNoun: "reference",
                    requiresSourceVideo: false, requiresReferenceImage: i2v
                ))
            ),
            videoDuration: .secondsOrAuto,
            videoSendsAspectRatio: sendsAspect,
            videoSendsResolution: sendsResolution,
            videoGeneratesAudio: generatesAudio,
            videoImageRef: i2v && !firstLastFrames,
            videoFirstLastFrames: firstLastFrames
        )
    }

    // Reference-to-video: multi-modal reference arrays (image_urls/video_urls/
    // audio_urls), aspect + resolution still sent. References are optional (the
    // prompt can stand alone), so `requiresReferenceImage` stays false.
    private static func videoRef(
        _ id: String, _ name: String,
        durations: [Int], durationRange: VideoDurationCapabilities.Range? = nil,
        supportsAuto: Bool = false,
        aspects: [String], resolutions: [String]?,
        maxImages: Int, maxVideos: Int, maxAudios: Int, maxTotal: Int,
        maxCombinedVideoRefSeconds: Double? = 15,
        maxCombinedAudioRefSeconds: Double? = 15,
        durationMode: FalDurationMode = .plainSeconds
    ) -> FalModel {
        FalModel(
            entry: CatalogEntry(
                id: id, kind: .video, displayName: name,
                allowedEndpoints: [id], responseShape: .video,
                uiCapabilities: .video(VideoCaps(
                    durations: durations, durationRange: durationRange,
                    supportsAutomaticDuration: supportsAuto,
                    resolutions: resolutions, aspectRatios: aspects,
                    supportsFirstFrame: false, supportsLastFrame: false,
                    maxReferenceImages: maxImages, maxReferenceVideos: maxVideos,
                    maxReferenceAudios: maxAudios, maxTotalReferences: maxTotal,
                    maxCombinedVideoRefSeconds: maxCombinedVideoRefSeconds,
                    maxCombinedAudioRefSeconds: maxCombinedAudioRefSeconds,
                    framesAndReferencesExclusive: false, referenceTagNoun: "Image",
                    requiresSourceVideo: false, requiresReferenceImage: false
                ))
            ),
            videoDuration: durationMode,
            videoSendsResolution: true,
            videoGeneratesAudio: true,
            videoReferenceArrays: true
        )
    }

    // MARK: - Audio (text-to-speech / sfx / music)

    static let elevenLabsVoices = [
        "Rachel", "Aria", "Roger", "Sarah", "Laura", "Charlie",
        "George", "Callum", "River", "Liam", "Charlotte", "Alice",
    ]

    private static let audioModels: [FalModel] = [
        audio("fal-ai/elevenlabs/tts/multilingual-v2", "ElevenLabs Multilingual v2",
              mode: .tts, caps: ttsCaps),
        audio("fal-ai/elevenlabs/sound-effects", "ElevenLabs Sound Effects",
              mode: .soundEffect, caps: sfxCaps),
        audio("fal-ai/stable-audio", "Stable Audio",
              mode: .music, caps: musicCaps),
        audio("fal-ai/elevenlabs/music", "ElevenLabs Music",
              mode: .musicMs, caps: elevenMusicCaps),
    ]

    private static func audio(_ id: String, _ name: String, mode: FalAudioMode, caps: AudioCaps) -> FalModel {
        FalModel(
            entry: CatalogEntry(
                id: id, kind: .audio, displayName: name,
                allowedEndpoints: [id], responseShape: .audio,
                uiCapabilities: .audio(caps)
            ),
            audioMode: mode
        )
    }

    static let ttsCaps = AudioCaps(
        category: "tts", voices: elevenLabsVoices, defaultVoice: "Rachel",
        supportsLyrics: false, supportsInstrumental: false, supportsStyleInstructions: false,
        durations: nil, minPromptLength: 1, inputs: ["text"],
        promptLabel: "Text to speak", minSeconds: nil, maxSeconds: nil
    )

    private static let sfxCaps = AudioCaps(
        category: "sfx", voices: nil, defaultVoice: nil,
        supportsLyrics: false, supportsInstrumental: false, supportsStyleInstructions: false,
        durations: nil, minPromptLength: 1, inputs: ["text"],
        promptLabel: "Sound description", minSeconds: nil, maxSeconds: nil
    )

    private static let musicCaps = AudioCaps(
        category: "music", voices: nil, defaultVoice: nil,
        supportsLyrics: false, supportsInstrumental: true, supportsStyleInstructions: false,
        durations: nil, minPromptLength: 1, inputs: ["text"],
        promptLabel: "Music description", minSeconds: 1, maxSeconds: 47
    )

    private static let elevenMusicCaps = AudioCaps(
        category: "music", voices: nil, defaultVoice: nil,
        supportsLyrics: false, supportsInstrumental: true, supportsStyleInstructions: false,
        durations: nil, minPromptLength: 1, inputs: ["text"],
        promptLabel: "Music description", minSeconds: 3, maxSeconds: 600
    )

    // MARK: - Upscale

    private static let upscaleModels: [FalModel] = [
        upscale("fal-ai/clarity-upscaler", "Clarity Upscaler", kind: .image, speed: "Medium", p75: 30),
        upscale(
            "fal-ai/topaz/upscale/video",
            "Topaz Video Upscale",
            kind: .video,
            speed: "Slow",
            p75: 120,
            maxInputShortEdgeExclusive: 2_160
        ),
        upscale(
            "bria/video/increase-resolution",
            "Bria Video Upscale",
            kind: .video,
            speed: "Medium",
            p75: 120,
            creditsPerSecond: 14,
            targets: [
                UpscaleTargetCaps(
                    resolution: "8K",
                    longEdge: 7_680,
                    shortEdge: 4_320,
                    scaleFactors: [2, 4]
                )
            ],
            maxDurationSecondsExclusive: 30,
            maxInputLongEdgeExclusive: 7_680,
            maxInputShortEdgeExclusive: 4_320,
            scaleField: .desiredIncrease
        ),
    ]

    private static func upscale(
        _ id: String,
        _ name: String,
        kind: FalUpscaleKind,
        speed: String,
        p75: Int,
        creditsPerSecond: Double? = nil,
        targets: [UpscaleTargetCaps] = [],
        maxDurationSecondsExclusive: Int? = nil,
        maxInputLongEdgeExclusive: Int? = nil,
        maxInputShortEdgeExclusive: Int? = nil,
        scaleField: FalUpscaleScaleField = .upscaleFactor
    ) -> FalModel {
        let shape: CatalogEntry.ResponseShape = (kind == .video) ? .video : .upscaledImage
        let types = (kind == .video) ? ["video"] : ["image"]
        return FalModel(
            entry: CatalogEntry(
                id: id, kind: .upscale, displayName: name,
                allowedEndpoints: [id], responseShape: shape,
                uiCapabilities: .upscale(UpscaleCaps(
                    speed: speed,
                    p75DurationSeconds: p75,
                    supportedTypes: types,
                    targets: targets,
                    maxDurationSecondsExclusive: maxDurationSecondsExclusive,
                    maxInputLongEdgeExclusive: maxInputLongEdgeExclusive,
                    maxInputShortEdgeExclusive: maxInputShortEdgeExclusive
                )),
                creditsPerSecondUpscale: creditsPerSecond
            ),
            upscaleKind: kind,
            upscaleScaleField: scaleField
        )
    }
}
