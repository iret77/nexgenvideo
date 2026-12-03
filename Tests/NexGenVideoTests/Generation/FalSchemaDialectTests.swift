import Foundation
import Testing
@testable import NexGenVideo

private enum UnexpectedCapabilities: Error {
    case kind
}

private func videoCaps(_ entry: CatalogEntry) throws -> VideoCaps {
    guard case .video(let caps) = entry.uiCapabilities else { throw UnexpectedCapabilities.kind }
    return caps
}

private func imageCaps(_ entry: CatalogEntry) throws -> ImageCaps {
    guard case .image(let caps) = entry.uiCapabilities else { throw UnexpectedCapabilities.kind }
    return caps
}

private func audioCaps(_ entry: CatalogEntry) throws -> AudioCaps {
    guard case .audio(let caps) = entry.uiCapabilities else { throw UnexpectedCapabilities.kind }
    return caps
}

private func upscaleCaps(_ entry: CatalogEntry) throws -> UpscaleCaps {
    guard case .upscale(let caps) = entry.uiCapabilities else { throw UnexpectedCapabilities.kind }
    return caps
}

private func audioParams(_ prompt: String, voice: String? = nil, instrumental: Bool = false, seconds: Int? = nil)
    -> AudioGenerationParams {
    AudioGenerationParams(
        prompt: prompt, voice: voice, lyrics: nil, styleInstructions: nil,
        instrumental: instrumental, durationSeconds: seconds
    )
}

@Suite("fal schema dialect — video")
struct FalSchemaVideoDialectTests {
    @Test func veoEncodesSuffixedDurationsAndItsAudioToggle() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("fal-ai_veo3.1")
        #expect(dialect.task == .videoFromText)
        #expect(dialect.kind == .video)
        let input = dialect.videoInput(VideoGenerationParams(
            prompt: "street interview", duration: 6, aspectRatio: "9:16", resolution: "1080p",
            generateAudio: false
        ))
        #expect(input["prompt"] as? String == "street interview")
        #expect(input["duration"] as? String == "6s")
        #expect(input["aspect_ratio"] as? String == "9:16")
        #expect(input["resolution"] as? String == "1080p")
        #expect(input["generate_audio"] as? Bool == false)
        #expect(input["image_url"] == nil)
        #expect(dialect.encodedDuration(.automatic) == nil)
        let model = dialect.falModel(displayName: "Veo 3.1")
        #expect(model.videoDuration == .secondsSuffix)
        #expect(model.videoGeneratesAudio)
        #expect(model.videoSendsAspectRatio)
        #expect(model.videoSendsResolution)
        #expect(!model.videoFirstLastFrames)
        #expect(!model.videoReferenceArrays)
        let caps = try videoCaps(model.entry)
        #expect(caps.durations == [4, 6, 8])
        #expect(!caps.duration.supportsAuto)
        #expect(caps.aspectRatios == ["16:9", "9:16"])
        #expect(caps.resolutions == ["720p", "1080p", "4k"])
        #expect(!caps.supportsFirstFrame)
        #expect(caps.maxTotalReferences == 0)
    }

    @Test func valuesOutsideTheEnumAreOmittedAndReportedBeforeSubmission() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("fal-ai_veo3.1")
        let params = VideoGenerationParams(prompt: "p", duration: 5, aspectRatio: "1:1", resolution: nil)
        let input = dialect.videoInput(params)
        #expect(input["duration"] == nil)
        #expect(input["aspect_ratio"] == nil)
        let violation = try #require(dialect.videoRequestViolation(params))
        #expect(violation.contains("duration"))
        let aspectOnly = VideoGenerationParams(prompt: "p", duration: 8, aspectRatio: "1:1", resolution: nil)
        #expect(dialect.videoRequestViolation(aspectOnly)?.contains("aspect ratio") == true)
    }

    @Test func veoFirstLastFrameRequiresBothFramesUnderTheirSchemaKeys() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("fal-ai_veo3.1_first-last-frame-to-video")
        #expect(dialect.task == .videoFromFirstLastFrame)
        #expect(dialect.startFrame?.key == "first_frame_url")
        #expect(dialect.endFrame?.key == "last_frame_url")
        #expect(dialect.supportsAutomaticAspectRatio)
        let complete = VideoGenerationParams(
            prompt: "p", duration: 8, aspectRatio: "16:9", resolution: "720p",
            startFrameURL: "https://x/first.png", endFrameURL: "https://x/last.png"
        )
        let input = dialect.videoInput(complete)
        #expect(input["first_frame_url"] as? String == "https://x/first.png")
        #expect(input["last_frame_url"] as? String == "https://x/last.png")
        #expect(input["image_url"] == nil)
        #expect(input["end_image_url"] == nil)
        #expect(input["duration"] as? String == "8s")
        #expect(dialect.videoRequestViolation(complete) == nil)
        let missingLast = VideoGenerationParams(
            prompt: "p", duration: 8, aspectRatio: "16:9", resolution: "720p",
            startFrameURL: "https://x/first.png"
        )
        #expect(
            dialect.videoRequestViolation(missingLast)
                == "fal-ai/veo3.1/first-last-frame-to-video requires last_frame_url."
        )
        let caps = try videoCaps(dialect.catalogEntry(displayName: "Veo 3.1"))
        #expect(caps.supportsFirstFrame)
        #expect(caps.supportsLastFrame)
        #expect(caps.requiresReferenceImage)
        #expect(caps.aspectRatios == ["16:9", "9:16"])
    }

    @Test func klingStartFrameUsesItsRequiredStartKeyAndOptionalEndKey() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("fal-ai_kling-video_v3_pro_image-to-video")
        #expect(dialect.task == .videoFromStartFrame)
        #expect(dialect.startFrame?.key == "start_image_url")
        #expect(dialect.startFrame?.isRequired == true)
        #expect(dialect.endFrame?.key == "end_image_url")
        #expect(dialect.endFrame?.isRequired == false)
        let fromReference = dialect.videoInput(VideoGenerationParams(
            prompt: "p", duration: 10, aspectRatio: "16:9", resolution: nil,
            referenceImageURLs: ["https://x/start.png"]
        ))
        #expect(fromReference["start_image_url"] as? String == "https://x/start.png")
        #expect(fromReference["image_url"] == nil)
        #expect(fromReference["aspect_ratio"] == nil)
        #expect(fromReference["duration"] as? String == "10")
        let framed = dialect.videoInput(VideoGenerationParams(
            prompt: "p", duration: 5, aspectRatio: "", resolution: nil,
            startFrameURL: "https://x/a.png", endFrameURL: "https://x/b.png"
        ))
        #expect(framed["start_image_url"] as? String == "https://x/a.png")
        #expect(framed["end_image_url"] as? String == "https://x/b.png")
        let model = dialect.falModel(displayName: "Kling v3")
        #expect(model.videoFirstLastFrames)
        #expect(!model.videoImageRef)
        #expect(!model.videoSendsAspectRatio)
        #expect(model.videoDuration == .plainSeconds)
        let caps = try videoCaps(model.entry)
        #expect(caps.durations == Array(3...15))
        #expect(caps.requiresReferenceImage)
        #expect(caps.maxReferenceImages == 0)
        #expect(caps.aspectRatios.isEmpty)
        let withoutStart = VideoGenerationParams(prompt: "p", duration: 5, aspectRatio: "", resolution: nil)
        #expect(
            dialect.videoRequestViolation(withoutStart)
                == "fal-ai/kling-video/v3/pro/image-to-video requires start_image_url."
        )
    }

    @Test func seedanceReferenceSendsEveryReferenceArrayAndAutomaticDuration() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("bytedance_seedance-2.0_fast_reference-to-video")
        #expect(dialect.task == .videoFromReferences)
        let input = dialect.videoInput(VideoGenerationParams(
            prompt: "@Image1 dances", duration: .automatic, aspectRatio: "21:9", resolution: "720p",
            referenceImageURLs: ["i1", "i2"], referenceVideoURLs: ["v1"], referenceAudioURLs: ["a1"]
        ))
        #expect(input["image_urls"] as? [String] == ["i1", "i2"])
        #expect(input["video_urls"] as? [String] == ["v1"])
        #expect(input["audio_urls"] as? [String] == ["a1"])
        #expect(input["duration"] as? String == "auto")
        #expect(input["aspect_ratio"] as? String == "21:9")
        #expect(input["image_url"] == nil)
        #expect(dialect.encodedDuration(.seconds(12)) as? String == "12")
        let model = dialect.falModel(displayName: "Seedance 2.0 Fast")
        #expect(model.videoReferenceArrays)
        #expect(!model.videoFirstLastFrames)
        #expect(model.videoDuration == .secondsOrAuto)
        let caps = try videoCaps(model.entry)
        #expect(caps.maxReferenceImages == 9)
        #expect(caps.maxReferenceVideos == 3)
        #expect(caps.maxReferenceAudios == 3)
        #expect(caps.maxTotalReferences == 15)
        #expect(caps.referenceTagNoun == "Image")
        #expect(caps.duration.supportsAuto)
        #expect(caps.durations == Array(4...15))
        #expect(caps.aspectRatios == ["21:9", "16:9", "4:3", "1:1", "3:4", "9:16"])
        #expect(caps.resolutions == ["480p", "720p"])
        let tooMany = VideoGenerationParams(
            prompt: "p", duration: .automatic, aspectRatio: "16:9", resolution: nil,
            referenceVideoURLs: ["v1", "v2", "v3", "v4"]
        )
        #expect(dialect.videoInput(tooMany)["video_urls"] as? [String] == ["v1", "v2", "v3"])
        #expect(dialect.videoRequestViolation(tooMany)?.contains("at most 3 reference videos") == true)
    }

    @Test func minimaxReferenceClampsItsIntegerDurationAndOmitsUnlistedResolutions() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("minimax_h3_reference-to-video")
        #expect(dialect.task == .videoFromReferences)
        #expect(dialect.referenceImages?.key == "reference_image_urls")
        #expect(dialect.referenceVideos?.key == "reference_video_urls")
        #expect(dialect.referenceAudios?.key == "reference_audio_urls")
        let inRange = dialect.videoInput(VideoGenerationParams(
            prompt: "p", duration: 8, aspectRatio: "16:9", resolution: "2K",
            referenceImageURLs: ["i1"], referenceVideoURLs: ["v1"]
        ))
        #expect(inRange["duration"] as? Int == 8)
        #expect(inRange["resolution"] as? String == "2K")
        #expect(inRange["aspect_ratio"] as? String == "16:9")
        #expect(inRange["reference_image_urls"] as? [String] == ["i1"])
        #expect(inRange["reference_video_urls"] as? [String] == ["v1"])
        #expect(inRange["image_urls"] == nil)
        let outOfRange = VideoGenerationParams(prompt: "p", duration: 20, aspectRatio: "16:9", resolution: "1080p")
        let clamped = dialect.videoInput(outOfRange)
        #expect(clamped["duration"] as? Int == 15)
        #expect(clamped["resolution"] == nil)
        #expect(dialect.videoRequestViolation(outOfRange)?.contains("duration") == true)
        let model = dialect.falModel(displayName: "MiniMax H3")
        #expect(!model.videoGeneratesAudio)
        let caps = try videoCaps(model.entry)
        #expect(caps.duration.range == VideoDurationCapabilities.Range(min: 5, max: 15))
        #expect(caps.durations.isEmpty)
        #expect(caps.resolutions == ["480P", "768P", "2K", "4K"])
        #expect(caps.aspectRatios == ["21:9", "16:9", "4:3", "1:1", "3:4", "9:16"])
    }

    @Test func minimaxImageToVideoTreatsItsOptionalImageAsAnOptionalStartFrame() throws {
        let response = try FalEndpointContract.parseFindResponse(
            FalEndpointSchemaFixtures.data("schema-minimax_h3_image-to-video")
        )
        let dialect = try FalSchemaDialect.make(contract: try #require(response.contracts.first)).get()
        #expect(dialect.task == .videoFromStartFrame)
        #expect(dialect.startFrame?.key == "image_url")
        #expect(dialect.startFrame?.isRequired == false)
        let caps = try videoCaps(dialect.catalogEntry(displayName: "MiniMax H3"))
        #expect(!caps.requiresReferenceImage)
        #expect(caps.supportsLastFrame)
        let textOnly = VideoGenerationParams(prompt: "p", duration: 5, aspectRatio: "", resolution: "2K")
        #expect(dialect.videoInput(textOnly)["image_url"] == nil)
        #expect(dialect.videoRequestViolation(textOnly) == nil)
    }

    @Test(arguments: [
        "fal-ai_veo3.1",
        "fal-ai_veo3.1_first-last-frame-to-video",
        "fal-ai_kling-video_v3_pro_image-to-video",
        "bytedance_seedance-2.0_fast_reference-to-video",
        "minimax_h3_reference-to-video",
    ])
    func schemaVideoOffersSatisfyTheRoutingCapabilityContract(fixture: String) throws {
        let model = try FalModel.schemaModel(from: FalEndpointSchemaFixtures.contract(fixture)).get()
        let capabilities = try #require(model.entry.offers?.first?.resolvedVideoCapabilities)
        #expect(capabilities.contractViolation == nil)
    }
}

@Suite("fal schema dialect — image, audio, upscale")
struct FalSchemaMediaDialectTests {
    @Test func nanoBananaProMapsImageCountAspectAndItsImagesOutput() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_nano-banana-pro")
        let dialect = try FalSchemaDialect.make(contract: contract).get()
        #expect(dialect.task == .imageConcept)
        #expect(dialect.kind == .image)
        let params = ImageGenerationParams(
            prompt: "a lighthouse", aspectRatio: "16:9", resolution: "2K", quality: nil,
            imageURLs: [], numImages: 3
        )
        let input = dialect.imageInput(params, count: 3)
        #expect(input["prompt"] as? String == "a lighthouse")
        #expect(input["num_images"] as? Int == 3)
        #expect(input["aspect_ratio"] as? String == "16:9")
        #expect(input["resolution"] as? String == "2K")
        #expect(input["image_size"] == nil)
        #expect(dialect.imageInput(params, count: 1)["num_images"] == nil)
        #expect(dialect.imageRequestViolation(params, count: 5)?.contains("at most 4 images") == true)
        #expect(dialect.imageRequestViolation(params, count: 3) == nil)
        let model = dialect.falModel(displayName: "Nano Banana Pro")
        #expect(model.imageSize == .aspectRatio)
        #expect(model.imageSendsResolution)
        #expect(model.entry.responseShape == .images)
        let caps = try imageCaps(model.entry)
        #expect(caps.maxImages == 4)
        #expect(caps.resolutions == ["1K", "2K", "4K"])
        #expect(caps.aspectRatios.first == "21:9")
        #expect(!caps.aspectRatios.contains("auto"))
        #expect(caps.outputFormats == ["jpeg", "png", "webp"])
        #expect(caps.defaultOutputFormat == "png")
        #expect(!caps.supportsImageReference)
        let media = try #require(contract.output)
        let result = Data(#"{"images":[{"url":"u1"},{"url":"u2"}],"description":""}"#.utf8)
        #expect(FalOutput.urls(from: result, media: media) == ["u1", "u2"])
    }

    @Test func elevenLabsSpeechWritesTextAndAFreeVoice() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("elevenlabs_tts_eleven-v4")
        #expect(dialect.task == .speech)
        #expect(dialect.kind == .audio)
        let input = dialect.audioInput(audioParams("Hello there.", voice: "Aria"))
        #expect(input["text"] as? String == "Hello there.")
        #expect(input["voice"] as? String == "Aria")
        #expect(input["prompt"] == nil)
        #expect(input["force_instrumental"] == nil)
        #expect(dialect.audioInput(audioParams("Hi"))["voice"] == nil)
        let model = dialect.falModel(displayName: "Eleven v4")
        #expect(model.audioMode == .tts)
        let caps = try audioCaps(model.entry)
        #expect(caps.category == "tts")
        #expect(caps.defaultVoice == "Rachel")
        #expect(caps.voices == nil)
        #expect(caps.maxSeconds == nil)
    }

    @Test func elevenLabsMusicConvertsSecondsIntoItsMillisecondRange() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("elevenlabs_music_v2")
        #expect(dialect.task == .music)
        let input = dialect.audioInput(audioParams("slow synth", instrumental: true, seconds: 90))
        #expect(input["prompt"] as? String == "slow synth")
        #expect(input["music_length_ms"] as? Int == 90_000)
        #expect(input["force_instrumental"] as? Bool == true)
        let tooLong = audioParams("slow synth", seconds: 700)
        #expect(dialect.audioInput(tooLong)["music_length_ms"] as? Int == 600_000)
        #expect(dialect.audioRequestViolation(tooLong) != nil)
        #expect(dialect.audioInput(audioParams("slow synth"))["music_length_ms"] == nil)
        let model = dialect.falModel(displayName: "ElevenLabs Music v2")
        #expect(model.audioMode == .musicMs)
        let caps = try audioCaps(model.entry)
        #expect(caps.category == "music")
        #expect(caps.supportsInstrumental)
        #expect(caps.minSeconds == 3)
        #expect(caps.maxSeconds == 600)
    }

    @Test func soundEffectsClampTheirFractionalSecondRange() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("elevenlabs_sound-effects_v3")
        #expect(dialect.task == .soundEffect)
        let input = dialect.audioInput(audioParams("door slam", seconds: 5))
        #expect(input["text"] as? String == "door slam")
        #expect(input["duration_seconds"] as? Double == 5)
        #expect(dialect.audioInput(audioParams("door slam", seconds: 45))["duration_seconds"] as? Double == 30)
        let caps = try audioCaps(dialect.catalogEntry(displayName: "Sound Effects v3"))
        #expect(caps.category == "sfx")
        #expect(caps.minSeconds == 1)
        #expect(caps.maxSeconds == 30)
    }

    @Test func topazUpscaleSendsItsSourceAndANumericFactor() throws {
        let dialect = try FalEndpointSchemaFixtures.dialect("fal-ai_topaz_upscale_video")
        #expect(dialect.task == .videoUpscale)
        #expect(dialect.kind == .upscale)
        let input = dialect.upscaleInput(UpscaleGenerationParams(
            sourceURL: "https://x/in.mp4", durationSeconds: 8, scaleFactor: 2
        ))
        #expect(input["video_url"] as? String == "https://x/in.mp4")
        #expect(input["upscale_factor"] as? Double == 2)
        let unscaled = dialect.upscaleInput(UpscaleGenerationParams(sourceURL: "s", durationSeconds: 8))
        #expect(unscaled["upscale_factor"] == nil)
        let oversized = UpscaleGenerationParams(sourceURL: "s", durationSeconds: 8, scaleFactor: 8)
        #expect(dialect.upscaleInput(oversized)["upscale_factor"] as? Double == 4)
        #expect(dialect.upscaleRequestViolation(oversized) != nil)
        let model = dialect.falModel(displayName: "Topaz Video Upscale")
        #expect(model.upscaleKind == FalUpscaleKind.video)
        #expect(model.entry.responseShape == .video)
        #expect(try upscaleCaps(model.entry).supportedTypes == ["video"])
    }
}

@Suite("fal schema dialect — runnability and wiring")
struct FalSchemaRunnabilityTests {
    private func syntheticVideoContract(required: [String], properties: String) throws -> FalEndpointContract {
        let body = ##"""
        {"endpoint_id": "example/character-video",
         "metadata": {"display_name": "Character Video", "category": "text-to-video", "status": "active"},
         "openapi": {
           "paths": {"/example/character-video": {"post": {"requestBody": {"content": {"application/json": {
             "schema": {"$ref": "#/components/schemas/CharacterInput"}}}}}}},
           "components": {"schemas": {
             "CharacterInput": {"type": "object", "required": REQUIRED, "properties": PROPERTIES},
             "CharacterOutput": {"type": "object", "properties": {"video": {"$ref": "#/components/schemas/File"}}},
             "File": {"type": "object", "properties": {"url": {"type": "string"}}}}}}}
        """##
        let requiredJSON = "[" + required.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
        let json = body
            .replacingOccurrences(of: "REQUIRED", with: requiredJSON)
            .replacingOccurrences(of: "PROPERTIES", with: properties)
        return try FalEndpointContract(jsonData: Data(json.utf8))
    }

    private static let characterProperties = ##"""
        {"prompt": {"type": "string"}, "character_id": {"type": "string"},
         "duration": {"type": "string", "enum": ["5", "10"]}}
        """##

    @Test func aRequiredFieldNGVCannotSupplyMakesTheEndpointUnrunnable() throws {
        let contract = try syntheticVideoContract(
            required: ["prompt", "character_id"],
            properties: Self.characterProperties
        )
        let expected = FalSchemaExclusion(
            endpointID: "example/character-video",
            reason: "requires character_id, which NGV does not supply"
        )
        #expect(throws: expected) { try FalSchemaDialect.make(contract: contract).get() }
        #expect(throws: expected) { try FalModel.schemaModel(from: contract).get() }
    }

    @Test func theSameSchemaWithoutTheUnmappableFieldIsRunnable() throws {
        let contract = try syntheticVideoContract(
            required: ["prompt"],
            properties: Self.characterProperties
        )
        let dialect = try FalSchemaDialect.make(contract: contract).get()
        #expect(dialect.task == .videoFromText)
        #expect(dialect.durationCapabilities.discrete == [5, 10])
    }

    @Test func aVideoGeneratorWithoutAControllableDurationIsUnrunnable() throws {
        let contract = try syntheticVideoContract(
            required: ["prompt"],
            properties: ##"{"prompt": {"type": "string"}, "num_frames": {"type": "integer"}}"##
        )
        let expected = FalSchemaExclusion(endpointID: "example/character-video", reason: "has no controllable duration")
        #expect(throws: expected) { try FalSchemaDialect.make(contract: contract).get() }
    }

    @Test func schemaModelsCarryTheirDialectIntoTheBuilderAndTheirOffer() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_kling-video_v3_pro_image-to-video")
        let model = try FalModel.schemaModel(from: contract).get()
        #expect(model.schemaDialect?.endpointID == contract.endpointID)
        #expect(model.entry.id == contract.endpointID)
        #expect(model.entry.displayName == "Kling Video v3 Image to Video [Pro]")
        let params = VideoGenerationParams(
            prompt: "p", duration: 5, aspectRatio: "", resolution: nil, startFrameURL: "https://x/s.png"
        )
        let input = FalInputBuilder.videoInput(params, model: model)
        #expect(input["start_image_url"] as? String == "https://x/s.png")
        #expect(input["image_url"] == nil)
        #expect(model.entry.offers?.count == 1)
        let offer = try #require(model.entry.offers?.first)
        #expect(offer.provider == .fal)
        #expect(offer.providerRef == contract.endpointID)
        let caps = try videoCaps(model.entry)
        #expect(offer.productionInputPolicy == ProviderProductionInputPolicyV1(videoCapabilities: caps))
        #expect(
            offer.resolvedVideoCapabilities
                == ResolvedVideoOfferingCapabilitiesV1(videoCapabilities: caps, supportsNativeAudio: true)
        )
    }

    @Test func schemaOutputReadsOnlyTheDeclaredMediaKey() throws {
        let contract = try FalEndpointSchemaFixtures.contract("bytedance_seedance-2.0_fast_reference-to-video")
        let media = try #require(contract.output)
        let result = Data(#"{"seed":7,"last_frame":{"url":"frame"},"video":{"url":"clip"}}"#.utf8)
        #expect(FalOutput.urls(from: result, media: media) == ["clip"])
        #expect(FalOutput.urls(from: Data(#"{"video_url":"clip"}"#.utf8), media: media).isEmpty)
    }

    @Test func curatedModelsKeepTheLegacyFlagPath() {
        #expect(FalModelRegistry.models.allSatisfy { $0.schemaDialect == nil })
    }
}
