import Testing
import Foundation
@testable import NexGenVideo

// Offline correctness for the fal.ai request/response mapping. The generation
// layer is built against fal's published schemas but unverified against the live
// API; these lock in the field names + output shapes so a transcription slip
// (e.g. image_url vs image_urls, video vs video_url) fails here, not silently at
// generation time.

@Suite("FalInputBuilder — image")
struct FalImageInputTests {
    @Test func fluxUsesImageSizeEnumAndOmitsNumImagesWhenOne() throws {
        let model = try #require(FalModelRegistry.model(for: "fal-ai/flux/schnell"))
        let p = ImageGenerationParams(prompt: "a cat", aspectRatio: "16:9", resolution: nil, quality: nil, imageURLs: [], numImages: 1)
        let input = FalInputBuilder.imageInput(p, model: model, count: 1)
        #expect(input["prompt"] as? String == "a cat")
        #expect(input["image_size"] as? String == "landscape_16_9")
        #expect(input["num_images"] == nil)
        #expect(input["image_url"] == nil)
    }

    @Test func multiImageSendsNumImages() throws {
        let model = try #require(FalModelRegistry.model(for: "fal-ai/flux/schnell"))
        let p = ImageGenerationParams(prompt: "x", aspectRatio: "1:1", resolution: nil, quality: nil, imageURLs: [], numImages: 4)
        let input = FalInputBuilder.imageInput(p, model: model, count: 4)
        #expect(input["num_images"] as? Int == 4)
    }

    @Test func aspectRatioModeSendsAspectRatio() throws {
        let model = try #require(FalModelRegistry.model(for: "fal-ai/flux-pro/v1.1-ultra"))
        let p = ImageGenerationParams(prompt: "x", aspectRatio: "16:9", resolution: nil, quality: nil, imageURLs: [], numImages: 1)
        let input = FalInputBuilder.imageInput(p, model: model, count: 1)
        #expect(input["aspect_ratio"] as? String == "16:9")
        #expect(input["image_size"] == nil)
    }

    @Test func editSingleEmitsImageUrl() throws {
        let kontext = try #require(FalModelRegistry.model(for: "fal-ai/flux-pro/kontext"))
        let p = ImageGenerationParams(prompt: "edit", aspectRatio: "1:1", resolution: nil, quality: nil, imageURLs: ["https://x/src.png"], numImages: 1)
        let input = FalInputBuilder.imageInput(p, model: kontext, count: 1)
        #expect(input["image_url"] as? String == "https://x/src.png")
        #expect(input["aspect_ratio"] as? String == "1:1")
    }

    @Test func geminiEditEmitsImageUrlsAndAspectRatio() throws {
        let gemini = try #require(FalModelRegistry.model(for: "fal-ai/gemini-25-flash-image/edit"))
        let p = ImageGenerationParams(prompt: "edit", aspectRatio: "9:16", resolution: nil, quality: nil, imageURLs: ["a", "b"], numImages: 1)
        let input = FalInputBuilder.imageInput(p, model: gemini, count: 1)
        #expect(input["image_urls"] as? [String] == ["a", "b"])
        #expect(input["image_size"] == nil)
        #expect(input["aspect_ratio"] as? String == "9:16")
    }

    @Test func liveFalAliasesPreserveStableModelIdentifiers() throws {
        let entries = FalModelRegistry.discoveredEntries(availableModelIds: [
            "fal-ai/nano-banana",
            "fal-ai/nano-banana/edit",
            "openai/gpt-image-2.5/flare/text-to-image",
            "openai/gpt-image-2.5/flare/edit",
            "openai/gpt-image-2.5/sunburst/text-to-image",
            "openai/gpt-image-2.5/sunburst/edit",
        ])
        let offers = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            entry.offers?.first.map { (entry.id, $0.providerRef) }
        })

        #expect(offers["fal-ai/nano-banana"] == "fal-ai/nano-banana")
        #expect(offers["fal-ai/gemini-25-flash-image/edit"] == "fal-ai/nano-banana/edit")
        #expect(offers["fal-ai/gpt-image-2.5/flare/text-to-image"] == "openai/gpt-image-2.5/flare/text-to-image")
        #expect(offers["fal-ai/gpt-image-2.5/flare/edit"] == "openai/gpt-image-2.5/flare/edit")
        #expect(offers["fal-ai/gpt-image-2.5/sunburst/text-to-image"] == "openai/gpt-image-2.5/sunburst/text-to-image")
        #expect(offers["fal-ai/gpt-image-2.5/sunburst/edit"] == "openai/gpt-image-2.5/sunburst/edit")

        let textModel = try #require(
            FalModelRegistry.model(for: "fal-ai/nano-banana")
        )
        guard case .image(let textCaps) = textModel.entry.uiCapabilities else {
            Issue.record("expected Nano Banana image caps")
            return
        }
        #expect(textCaps.aspectRatios.first == "1:1")
        #expect(textCaps.aspectRatios.contains("auto") == false)
    }

    @Test func currentReferenceModelsPreserveRefsResolutionAndQuality() throws {
        let nano = try #require(FalModelRegistry.model(for: "fal-ai/nano-banana-pro/edit"))
        let refs = (1...4).map { "https://ref.invalid/\($0).png" }
        let nanoInput = FalInputBuilder.imageInput(
            ImageGenerationParams(
                prompt: "preserve the style", aspectRatio: "9:16", resolution: "2K",
                quality: nil, imageURLs: refs, numImages: 1
            ),
            model: nano,
            count: 1
        )
        #expect(nanoInput["image_urls"] as? [String] == refs)
        #expect(nanoInput["aspect_ratio"] as? String == "9:16")
        #expect(nanoInput["resolution"] as? String == "2K")

        let gpt = try #require(FalModelRegistry.model(for: "fal-ai/gpt-image-2.5/flare/edit"))
        let gptInput = FalInputBuilder.imageInput(
            ImageGenerationParams(
                prompt: "preserve the style", aspectRatio: "16:9", resolution: "1920x1080",
                quality: "high", imageURLs: refs, numImages: 3, maskURL: "mask",
                background: "transparent", outputFormat: "webp", outputCompression: 85
            ),
            model: gpt,
            count: 3
        )
        #expect(gptInput["image_urls"] as? [String] == refs)
        #expect(gptInput["image_size"] as? [String: Int] == ["width": 1920, "height": 1080])
        #expect(gptInput["quality"] as? String == "high")
        #expect(gptInput["num_images"] as? Int == 3)
        #expect(gptInput["mask_url"] as? String == "mask")
        #expect(gptInput["background"] as? String == "transparent")
        #expect(gptInput["output_format"] as? String == "webp")
        #expect(gptInput["output_compression"] as? Int == 85)
        let automatic = FalInputBuilder.imageInput(
            ImageGenerationParams(
                prompt: "choose dimensions", aspectRatio: "1:1", resolution: "auto",
                quality: "auto", imageURLs: refs, numImages: 1
            ),
            model: gpt,
            count: 1
        )
        #expect(automatic["image_size"] as? String == "auto")
        let gptEntry = try #require(FalModelRegistry.entries.first { $0.id == gpt.entry.id })
        #expect(gptEntry.offers?.first?.productionQualityTargetIDs == [
            "auto", "low", "medium", "high", "xhigh", "max",
        ])
        #expect(FalModelRegistry.model(for: "fal-ai/gpt-image-2") == nil)
    }

    @Test func imageSizeEnumMapping() {
        #expect(FalInputBuilder.imageSizeEnum("1:1") == "square_hd")
        #expect(FalInputBuilder.imageSizeEnum("16:9") == "landscape_16_9")
        #expect(FalInputBuilder.imageSizeEnum("9:16") == "portrait_16_9")
        #expect(FalInputBuilder.imageSizeEnum("4:3") == "landscape_4_3")
        #expect(FalInputBuilder.imageSizeEnum("3:4") == "portrait_4_3")
    }

    @Test func gptImage25FourRoutesExposeLiveSchemaCapabilitiesAndPrices() throws {
        let ids = [
            "fal-ai/gpt-image-2.5/flare/text-to-image",
            "fal-ai/gpt-image-2.5/flare/edit",
            "fal-ai/gpt-image-2.5/sunburst/text-to-image",
            "fal-ai/gpt-image-2.5/sunburst/edit",
        ]
        #expect(FalModelRegistry.models.first?.entry.id == ids[0])
        for id in ids {
            let model = try #require(FalModelRegistry.model(for: id))
            guard case .image(let caps) = model.entry.uiCapabilities else {
                Issue.record("Expected image capabilities for \(id)")
                continue
            }
            #expect(caps.maxImages == 10)
            #expect(caps.qualities == ["auto", "low", "medium", "high", "xhigh", "max"])
            #expect(caps.backgrounds == ["auto", "transparent", "opaque"])
            #expect(caps.outputFormats == ["png", "jpeg", "webp"])
            #expect(caps.defaultOutputFormat == "png")
            #expect(caps.supportsOutputCompression)
            #expect(caps.supportsMask == id.hasSuffix("/edit"))
            #expect(caps.maxReferenceImages == (id.hasSuffix("/edit") ? 16 : 0))
            #expect(caps.customSize?.dimensionMultiple == 16)
            #expect(caps.customSize?.maxEdge == 3_840)
            #expect(caps.customSize?.minPixels == 655_360)
            #expect(caps.customSize?.maxPixels == 8_294_400)
            #expect(model.entry.creditsPerImage == nil)
            #expect(FalModelRegistry.gptImage25VerifiedGenerationPriceUSD(
                modelID: id, resolution: "1920x1080", quality: "high", outputCount: 1
            ) == (id.hasSuffix("/edit") ? nil : 0.0395))
            #expect(model.entry.card?.rank == (id.contains("sunburst") ? 2 : 1))
        }
    }

    @Test func aspectChangesKeepTierResolutions() throws {
        func config(_ id: String) throws -> ImageModelConfig {
            let entry = try #require(FalModelRegistry.model(for: id)?.entry)
            guard case .image(let caps) = entry.uiCapabilities else { throw ModelCapabilityError.notImage }
            return ImageModelConfig(entry: entry, caps: caps)
        }
        let nano = try config("fal-ai/nano-banana-2")
        #expect(nano.matchingResolution(for: "9:16") == nil)
        #expect(nano.defaultResolution(for: "9:16") == "1K")

        let gpt = try config("fal-ai/gpt-image-2.5/flare/text-to-image")
        #expect(gpt.matchingResolution(for: "9:16") == "1080x1920")
        #expect(gpt.matchingResolution(for: "auto") == "auto")
        #expect(gpt.matchingResolution(for: "21:9") == nil)
    }

    private enum ModelCapabilityError: Error { case notImage }

    @Test func gptImage25ValidationRejectsImpossibleOutputCombinations() throws {
        let entry = try #require(
            FalModelRegistry.model(for: "fal-ai/gpt-image-2.5/flare/text-to-image")?.entry
        )
        guard case .image(let caps) = entry.uiCapabilities else {
            Issue.record("Expected image capabilities")
            return
        }
        let model = ImageModelConfig(entry: entry, caps: caps)
        #expect(model.validate(
            aspectRatio: "16:9", resolution: "1920x1080", quality: "high",
            imageRefCount: 0, numImages: 10, background: "transparent",
            outputFormat: "png"
        ) == nil)
        #expect(model.validate(
            aspectRatio: "16:9", resolution: "1024x1024", quality: "high",
            imageRefCount: 0, numImages: 1
        ) != nil)
        #expect(model.validate(
            aspectRatio: "2.4:1", resolution: "2400x1008", quality: "high",
            imageRefCount: 0, numImages: 1
        ) == nil)
        #expect(model.validate(
            aspectRatio: "2.4:1", resolution: "2401x1008", quality: "high",
            imageRefCount: 0, numImages: 1
        ) != nil)
        #expect(model.validate(
            aspectRatio: "auto", resolution: "auto", quality: "high",
            imageRefCount: 0, numImages: 1
        ) == nil)
        #expect(model.validate(
            aspectRatio: "16:9", resolution: "auto", quality: "high",
            imageRefCount: 0, numImages: 1
        ) != nil)
        #expect(model.validate(
            aspectRatio: "16:9", resolution: "1920x1080", quality: "high",
            imageRefCount: 0, numImages: 1, background: "transparent",
            outputFormat: "jpeg"
        ) != nil)
        #expect(ImageModelConfig.resolutionDisplayLabel("1024x768") == "Landscape 1024×768")
        #expect(ImageModelConfig.resolutionDisplayLabel("1536x1024") == "Landscape 1536×1024")
    }

    @Test func gptImage25VerifiedGenerationPriceUsesEveryRequestedOutput() {
        let model = "fal-ai/gpt-image-2.5/sunburst/text-to-image"
        #expect(FalModelRegistry.gptImage25VerifiedGenerationPriceUSD(
            modelID: model,
            resolution: "3840x2160",
            quality: "max",
            outputCount: 3
        ) == 0.40026 * 3)
        #expect(FalModelRegistry.gptImage25VerifiedGenerationPriceUSD(
            modelID: "fal-ai/gpt-image-2.5/sunburst/edit",
            resolution: "3840x2160",
            quality: "high",
            outputCount: 1
        ) == nil)
        #expect(FalModelRegistry.gptImage25VerifiedGenerationPriceUSD(
            modelID: model,
            resolution: "auto",
            quality: "auto",
            outputCount: 1
        ) == nil)
    }
}

@Suite("FalInputBuilder — video")
struct FalVideoInputTests {
    @MainActor
    @Test func legacyGenerationInputDecodesAsNumericDuration() throws {
        let legacy = #"{"prompt":"p","model":"m","duration":5,"aspectRatio":"16:9"}"#
        let input = try JSONDecoder().decode(GenerationInput.self, from: Data(legacy.utf8))
        #expect(input.duration == 5)
        #expect(input.videoDuration == nil)
        #expect(input.imageMaskAssetId == nil)
        #expect(input.imageOutputFormat == nil)
        #expect(ModelRegistry.displayName(for: "fal-ai/gpt-image-2") == "GPT Image 2 (legacy)")
    }

    @Test func automaticDurationRoundTripsInManifest() throws {
        var input = GenerationInput(prompt: "p", model: "m", duration: 30, aspectRatio: "16:9")
        input.videoDuration = .automatic
        let decoded = try JSONDecoder().decode(
            GenerationInput.self, from: JSONEncoder().encode(input)
        )
        #expect(decoded.duration == 30)
        #expect(decoded.videoDuration == .automatic)
    }

    @Test func klingPlainSecondsAndAspect() throws {
        let kling = try #require(FalModelRegistry.model(for: "fal-ai/kling-video/v2.5-turbo/pro/text-to-video"))
        let p = VideoGenerationParams(prompt: "p", duration: 5, aspectRatio: "16:9", resolution: nil)
        let input = FalInputBuilder.videoInput(p, model: kling)
        #expect(input["duration"] as? String == "5")
        #expect(input["aspect_ratio"] as? String == "16:9")
        #expect(input["resolution"] == nil)
        #expect(input["image_url"] == nil)
    }

    @Test func veoSecondsSuffixAndGenerateAudio() throws {
        let veo = try #require(FalModelRegistry.model(for: "fal-ai/veo3"))
        let p = VideoGenerationParams(prompt: "p", duration: 8, aspectRatio: "16:9", resolution: "1080p")
        let input = FalInputBuilder.videoInput(p, model: veo)
        #expect(input["duration"] as? String == "8s")
        #expect(input["generate_audio"] as? Bool == true)
        #expect(input["resolution"] as? String == "1080p")
    }

    @Test func seedanceSendsResolution() throws {
        let seedance = try #require(FalModelRegistry.model(for: "fal-ai/bytedance/seedance/v1/pro/text-to-video"))
        let p = VideoGenerationParams(prompt: "p", duration: 5, aspectRatio: "16:9", resolution: "720p")
        let input = FalInputBuilder.videoInput(p, model: seedance)
        #expect(input["resolution"] as? String == "720p")
    }

    @Test func imageToVideoEmitsImageUrlAndNoAspect() throws {
        let i2v = try #require(FalModelRegistry.model(for: "fal-ai/kling-video/v2.5-turbo/pro/image-to-video"))
        let p = VideoGenerationParams(prompt: "p", duration: 5, aspectRatio: "16:9", resolution: nil, referenceImageURLs: ["https://x/ref.png"])
        let input = FalInputBuilder.videoInput(p, model: i2v)
        #expect(input["image_url"] as? String == "https://x/ref.png")
        #expect(input["aspect_ratio"] == nil)
    }

    @Test func seedance2TextToVideoSendsResolutionAudioAspect() throws {
        let m = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.0/text-to-video"))
        let p = VideoGenerationParams(prompt: "p", duration: 10, aspectRatio: "21:9", resolution: "720p")
        let input = FalInputBuilder.videoInput(p, model: m)
        #expect(input["duration"] as? String == "10")
        #expect(input["resolution"] as? String == "720p")
        #expect(input["aspect_ratio"] as? String == "21:9")
        #expect(input["generate_audio"] as? Bool == true)
        #expect(input["image_urls"] == nil)
    }

    @Test func seedance2ImageToVideoEmitsImageUrlAndAudio() throws {
        let m = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.0/image-to-video"))
        let p = VideoGenerationParams(
            prompt: "p", duration: 5, aspectRatio: "16:9", resolution: "720p",
            referenceImageURLs: ["https://x/first.png"]
        )
        let input = FalInputBuilder.videoInput(p, model: m)
        #expect(input["image_url"] as? String == "https://x/first.png")
        #expect(input["aspect_ratio"] == nil)   // i2v: aspect follows the image
        #expect(input["resolution"] as? String == "720p")
        #expect(input["generate_audio"] as? Bool == true)
    }

    @Test func seedance2ReferenceToVideoEmitsRefArrays() throws {
        let m = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.0/reference-to-video"))
        let p = VideoGenerationParams(
            prompt: "@Image1 dances", duration: 15, aspectRatio: "16:9", resolution: "720p",
            referenceImageURLs: ["https://x/a.png", "https://x/b.png"],
            referenceVideoURLs: ["https://x/m.mp4"],
            referenceAudioURLs: ["https://x/s.mp3"]
        )
        let input = FalInputBuilder.videoInput(p, model: m)
        #expect(input["image_urls"] as? [String] == ["https://x/a.png", "https://x/b.png"])
        #expect(input["video_urls"] as? [String] == ["https://x/m.mp4"])
        #expect(input["audio_urls"] as? [String] == ["https://x/s.mp3"])
        #expect(input["image_url"] == nil)   // arrays, not a single ref
        #expect(input["aspect_ratio"] as? String == "16:9")
        #expect(input["generate_audio"] as? Bool == true)
    }

    @Test func seedance25SerializesAutomaticDuration() throws {
        let model = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.5/text-to-video"))
        let params = VideoGenerationParams(
            prompt: "p", duration: .automatic, aspectRatio: "16:9", resolution: "720p"
        )
        let input = FalInputBuilder.videoInput(params, model: model)
        #expect(input["duration"] as? String == "auto")
        #expect(input["resolution"] as? String == "720p")
        #expect(input["generate_audio"] as? Bool == true)
    }

    @Test func seedance25ImageToVideoSendsOptionalEndFrame() throws {
        let model = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.5/image-to-video"))
        let params = VideoGenerationParams(
            prompt: "p", duration: .seconds(12), aspectRatio: "16:9", resolution: "720p",
            startFrameURL: "https://x/start.png", endFrameURL: "https://x/end.png"
        )
        let input = FalInputBuilder.videoInput(params, model: model)
        #expect(input["image_url"] as? String == "https://x/start.png")
        #expect(input["end_image_url"] as? String == "https://x/end.png")
        #expect(input["duration"] as? String == "12")
        #expect(input["aspect_ratio"] == nil)
    }
}

@Suite("FalInputBuilder — audio / upscale")
struct FalAudioUpscaleInputTests {
    @Test func ttsEmitsTextAndVoice() throws {
        let tts = try #require(FalModelRegistry.model(for: "fal-ai/elevenlabs/tts/multilingual-v2"))
        let p = AudioGenerationParams(prompt: "hello", voice: "Aria", lyrics: nil, styleInstructions: nil, instrumental: false, durationSeconds: nil)
        let input = FalInputBuilder.audioInput(p, model: tts)
        #expect(input["text"] as? String == "hello")
        #expect(input["voice"] as? String == "Aria")
    }

    @Test func soundEffectEmitsTextOnly() throws {
        let sfx = try #require(FalModelRegistry.model(for: "fal-ai/elevenlabs/sound-effects"))
        let p = AudioGenerationParams(prompt: "thunder", voice: nil, lyrics: nil, styleInstructions: nil, instrumental: false, durationSeconds: nil)
        let input = FalInputBuilder.audioInput(p, model: sfx)
        #expect(input["text"] as? String == "thunder")
        #expect(input["voice"] == nil)
    }

    @Test func musicEmitsPromptAndSecondsTotal() throws {
        let music = try #require(FalModelRegistry.model(for: "fal-ai/stable-audio"))
        let p = AudioGenerationParams(prompt: "lofi", voice: nil, lyrics: nil, styleInstructions: nil, instrumental: true, durationSeconds: 30)
        let input = FalInputBuilder.audioInput(p, model: music)
        #expect(input["prompt"] as? String == "lofi")
        #expect(input["seconds_total"] as? Int == 30)
    }

    @Test func upscaleImageVsVideoSourceField() throws {
        let clarity = try #require(FalModelRegistry.model(for: "fal-ai/clarity-upscaler"))
        let topaz = try #require(FalModelRegistry.model(for: "fal-ai/topaz/upscale/video"))
        let up = UpscaleGenerationParams(sourceURL: "https://x/in.media", durationSeconds: 1)
        #expect(FalInputBuilder.upscaleInput(up, model: clarity)["image_url"] as? String == "https://x/in.media")
        #expect(FalInputBuilder.upscaleInput(up, model: topaz)["video_url"] as? String == "https://x/in.media")
    }

    @Test func briaEightKUsesVerifiedDesiredIncreaseDialect() throws {
        let bria = try #require(FalModelRegistry.model(for: "bria/video/increase-resolution"))
        let params = UpscaleGenerationParams(
            sourceURL: "https://x/source.mp4",
            durationSeconds: 10,
            targetResolution: "8K",
            scaleFactor: 4
        )
        let input = FalInputBuilder.upscaleInput(params, model: bria)

        #expect(input["video_url"] as? String == "https://x/source.mp4")
        #expect(input["desired_increase"] as? String == "4")
        #expect(input["upscale_factor"] == nil)
    }
}

@Suite("FalOutput — result parsing")
struct FalOutputTests {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    @Test func imagesArray() {
        #expect(FalOutput.urls(from: data(#"{"images":[{"url":"u1"},{"url":"u2"}]}"#), shape: .images) == ["u1", "u2"])
    }

    @Test func videoNestedObject() {
        #expect(FalOutput.urls(from: data(#"{"video":{"url":"v"}}"#), shape: .video) == ["v"])
        // Guard against the flat `video_url` shape ever being assumed.
        #expect(FalOutput.urls(from: data(#"{"video_url":"v"}"#), shape: .video) == [])
    }

    @Test func audioElevenLabsVsMusicKey() {
        #expect(FalOutput.urls(from: data(#"{"audio":{"url":"a"}}"#), shape: .audio) == ["a"])
        #expect(FalOutput.urls(from: data(#"{"audio_file":{"url":"a"}}"#), shape: .audio) == ["a"])
    }

    @Test func upscaledImageSingleObject() {
        #expect(FalOutput.urls(from: data(#"{"image":{"url":"i"}}"#), shape: .upscaledImage) == ["i"])
    }
}

@Suite("FalModelRegistry — dialect wiring")
struct FalRegistryTests {
    @Test func catalogHasAllModalities() {
        let kinds = Set(FalModelRegistry.models.map { $0.entry.kind })
        #expect(kinds.contains(.image))
        #expect(kinds.contains(.video))
        #expect(kinds.contains(.audio))
        #expect(kinds.contains(.upscale))
        #expect(FalModelRegistry.entries.count == FalModelRegistry.models.count)
    }

    @Test func sizeDialectsAssignedCorrectly() throws {
        let fluxDev = try #require(FalModelRegistry.model(for: "fal-ai/flux/dev"))
        let fluxUltra = try #require(FalModelRegistry.model(for: "fal-ai/flux-pro/v1.1-ultra"))
        let imagen = try #require(FalModelRegistry.model(for: "fal-ai/imagen4"))

        #expect(fluxDev.imageSize == .imageSizeEnum)
        #expect(fluxUltra.imageSize == .aspectRatio)
        #expect(imagen.imageSize == .aspectRatio)
    }

    @Test func liveImageInventoryIncludesCurrentSupportedModelsAndAliases() {
        let entries = FalModelRegistry.discoveredEntries(availableModelIds: [
            "fal-ai/nano-banana-2",
            "fal-ai/nano-banana-pro/edit",
            "openai/gpt-image-2.5/flare/text-to-image",
            "openai/gpt-image-2.5/flare/edit",
            "openai/gpt-image-2.5/sunburst/text-to-image",
            "openai/gpt-image-2.5/sunburst/edit",
            "unmapped/image-tool",
        ])
        #expect(Set(entries.map(\.id)) == [
            "fal-ai/nano-banana-2",
            "fal-ai/nano-banana-pro/edit",
            "fal-ai/gpt-image-2.5/flare/text-to-image",
            "fal-ai/gpt-image-2.5/flare/edit",
            "fal-ai/gpt-image-2.5/sunburst/text-to-image",
            "fal-ai/gpt-image-2.5/sunburst/edit",
        ])
        for entry in entries where entry.id.contains("gpt-image-2.5") {
            #expect(entry.offers?.first?.providerRef == entry.id.replacingOccurrences(of: "fal-ai/", with: "openai/"))
        }
    }

    @Test func nanoBananaModelsExposeTheirExactAspectRatioSets() throws {
        let nano2Model = try #require(
            FalModelRegistry.model(for: "fal-ai/nano-banana-2")
        )
        guard case .image(let nano2) = nano2Model.entry.uiCapabilities else {
            Issue.record("Expected Nano Banana 2 image capabilities")
            return
        }
        let nanoProModel = try #require(
            FalModelRegistry.model(for: "fal-ai/nano-banana-pro")
        )
        guard case .image(let nanoPro) = nanoProModel.entry.uiCapabilities else {
            Issue.record("Expected Nano Banana Pro image capabilities")
            return
        }

        #expect(Set(nano2.aspectRatios) == [
            "auto", "21:9", "16:9", "3:2", "4:3", "5:4", "1:1", "4:5",
            "3:4", "2:3", "9:16", "4:1", "1:4", "8:1", "1:8",
        ])
        #expect(Set(nanoPro.aspectRatios) == [
            "auto", "21:9", "16:9", "3:2", "4:3", "5:4", "1:1", "4:5",
            "3:4", "2:3", "9:16",
        ])
    }

    @Test func imageToVideoModelsCarryRefDialect() throws {
        let imageToVideo = try #require(
            FalModelRegistry.model(for: "fal-ai/kling-video/v2.5-turbo/pro/image-to-video")
        )
        let textToVideo = try #require(
            FalModelRegistry.model(for: "fal-ai/kling-video/v2.5-turbo/pro/text-to-video")
        )

        #expect(imageToVideo.videoImageRef == true)
        #expect(textToVideo.videoImageRef == false)
    }

    @Test func seedance2FamilyPresentWithCorrectCaps() throws {
        let t2v = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.0/text-to-video"))
        #expect(t2v.videoGeneratesAudio == true)
        #expect(t2v.videoSendsResolution == true)
        guard case .video(let t2vCaps) = t2v.entry.uiCapabilities else { return #expect(Bool(false)) }
        #expect(t2vCaps.resolutions == ["480p", "720p"])

        let ref = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.0/reference-to-video"))
        #expect(ref.videoReferenceArrays == true)
        #expect(ref.videoImageRef == false)
        guard case .video(let refCaps) = ref.entry.uiCapabilities else { return #expect(Bool(false)) }
        #expect(refCaps.maxReferenceImages == 9)
        #expect(refCaps.maxReferenceVideos == 3)
        #expect(refCaps.maxReferenceAudios == 3)
        #expect(refCaps.maxTotalReferences == 12)
        #expect(refCaps.referenceTagNoun == "Image")
    }

    @Test func seedance25FamilyPresentWithRangeAutoAndReferenceBudget() throws {
        let expected = [
            "bytedance/seedance-2.5/text-to-video",
            "bytedance/seedance-2.5/image-to-video",
            "bytedance/seedance-2.5/reference-to-video",
        ]
        for id in expected {
            let model = try #require(FalModelRegistry.model(for: id))
            guard case .video(let caps) = model.entry.uiCapabilities else {
                Issue.record("expected video caps for \(id)")
                continue
            }
            #expect(caps.duration.discrete.isEmpty)
            #expect(caps.duration.range == .init(min: 4, max: 30))
            #expect(caps.duration.supportsAuto)
            #expect(caps.resolutions == ["480p", "720p"])
            #expect(model.entry.offers?.first?.resolvedVideoCapabilities?
                .supportsNativeAudio == true)
        }

        let reference = try #require(FalModelRegistry.model(
            for: "bytedance/seedance-2.5/reference-to-video"
        ))
        guard case .video(let caps) = reference.entry.uiCapabilities else {
            Issue.record("expected reference video caps")
            return
        }
        #expect(caps.maxReferenceImages == 30)
        #expect(caps.maxReferenceVideos == 10)
        #expect(caps.maxReferenceAudios == 10)
        #expect(caps.maxTotalReferences == 50)
        #expect(caps.referenceTagNoun == "Image")

        let image = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.5/image-to-video"))
        guard case .video(let imageCaps) = image.entry.uiCapabilities else {
            Issue.record("expected image-to-video caps")
            return
        }
        #expect(imageCaps.supportsFirstFrame)
        #expect(imageCaps.supportsLastFrame)
        #expect(image.videoFirstLastFrames)
    }

    /// fal's 2.6 schemas: no 480p, no `draft` field, 30/10/10 references with 30.2 s per modality.
    @Test func seedance26FamilyMatchesItsOwnSchema() throws {
        for id in ["text-to-video", "image-to-video", "reference-to-video"].map({ "bytedance/seedance-2.6/" + $0 }) {
            let model = try #require(FalModelRegistry.model(for: id))
            guard case .video(let caps) = model.entry.uiCapabilities else {
                Issue.record("expected video caps for \(id)")
                continue
            }
            #expect(caps.duration.range == .init(min: 4, max: 30))
            #expect(caps.resolutions == ["720p", "1080p", "4k"])
            #expect(model.entry.offers?.first?.resolvedVideoCapabilities?.offersDraftToFinal == false)
        }
        let reference = try #require(FalModelRegistry.model(for: "bytedance/seedance-2.6/reference-to-video"))
        guard case .video(let caps) = reference.entry.uiCapabilities else {
            Issue.record("expected reference video caps")
            return
        }
        #expect(caps.maxReferenceImages == 30)
        #expect(caps.maxReferenceVideos == 10)
        #expect(caps.maxReferenceAudios == 10)
        #expect(caps.maxTotalReferences == 50)
        #expect(caps.maxCombinedVideoRefSeconds == 30.2)
        #expect(caps.maxCombinedAudioRefSeconds == 30.2)
        let input = FalInputBuilder.videoInput(VideoGenerationParams(
            prompt: "@Image1 turns.", duration: .seconds(12), aspectRatio: "16:9", resolution: "4k",
            referenceImageURLs: ["https://x/a.png"]
        ), model: reference)
        #expect(input["duration"] as? String == "12")
        #expect(input["resolution"] as? String == "4k")
        #expect(input["image_urls"] as? [String] == ["https://x/a.png"])
    }
}
