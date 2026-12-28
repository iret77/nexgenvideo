import Foundation

// Raw values are camelCase; GenerationTask(_:) maps each case to the snake_case task vocabulary.
enum FalSchemaTask: String, Sendable, Equatable, CaseIterable {
    case imageConcept, imageEdit, imageInpaint, imageUpscale
    case videoFromText, videoFromStartFrame, videoFromFirstLastFrame, videoFromReferences
    case videoExtend, videoLipSync, videoEdit, videoCameraControl, videoUpscale
    case speech, dialogue, music, soundEffect, voiceChange, stemSeparation

    var catalogKind: CatalogEntry.Kind {
        switch self {
        case .imageConcept, .imageEdit, .imageInpaint: .image
        case .imageUpscale, .videoUpscale: .upscale
        case .videoFromText, .videoFromStartFrame, .videoFromFirstLastFrame, .videoFromReferences,
             .videoExtend, .videoLipSync, .videoEdit, .videoCameraControl: .video
        case .speech, .dialogue, .music, .soundEffect, .voiceChange, .stemSeparation: .audio
        }
    }

    var requiresControllableDuration: Bool {
        switch self {
        case .videoFromText, .videoFromStartFrame, .videoFromFirstLastFrame,
             .videoFromReferences, .videoCameraControl: true
        default: false
        }
    }
}

struct FalSchemaExclusion: Error, Equatable, Sendable {
    let endpointID: String
    let reason: String
}

struct FalSchemaField: Sendable, Equatable {
    let key: String
    let property: FalSchemaProperty
    let isRequired: Bool
}

enum FalDurationEncoding: Sendable, Equatable {
    case tokens(seconds: [Int: String], automatic: String?)
    case integerValues([Int])
    case integerRange(min: Int, max: Int)
    case numberRange(min: Double, max: Double)
}

enum FalImageSizeEncoding: Sendable, Equatable {
    case presets(tokensByAspect: [String: String], automatic: String?, acceptsDimensions: Bool)
    case dimensions

    var acceptsDimensions: Bool {
        switch self {
        case .presets(_, _, let acceptsDimensions): acceptsDimensions
        case .dimensions: true
        }
    }

    var acceptsAutomatic: Bool {
        switch self {
        case .presets(_, let automatic, _): automatic != nil
        case .dimensions: false
        }
    }
}

enum FalAudioLengthUnit: Sendable, Equatable {
    case seconds, milliseconds
}

struct FalSchemaDialect: Sendable, Equatable {
    let endpointID: String
    let task: FalSchemaTask
    let output: FalOutputMedia
    private(set) var prompt: FalSchemaField?
    private(set) var negativePrompt: FalSchemaField?
    private(set) var duration: FalSchemaField?
    private(set) var durationEncoding: FalDurationEncoding?
    private(set) var aspectRatio: FalSchemaField?
    private(set) var resolution: FalSchemaField?
    private(set) var quality: FalSchemaField?
    private(set) var outputFormat: FalSchemaField?
    private(set) var outputCompression: FalSchemaField?
    private(set) var background: FalSchemaField?
    private(set) var imageSize: FalSchemaField?
    private(set) var imageSizeEncoding: FalImageSizeEncoding?
    private(set) var imageCount: FalSchemaField?
    private(set) var imageReference: FalSchemaField?
    private(set) var referenceImages: FalSchemaField?
    private(set) var referenceVideos: FalSchemaField?
    private(set) var referenceAudios: FalSchemaField?
    private(set) var referenceAudio: FalSchemaField?
    private(set) var mask: FalSchemaField?
    private(set) var startFrame: FalSchemaField?
    private(set) var endFrame: FalSchemaField?
    private(set) var sourceVideo: FalSchemaField?
    private(set) var sourceImage: FalSchemaField?
    private(set) var generateAudio: FalSchemaField?
    private(set) var voice: FalSchemaField?
    private(set) var lyrics: FalSchemaField?
    private(set) var instrumental: FalSchemaField?
    private(set) var audioLength: FalSchemaField?
    private(set) var audioLengthUnit: FalAudioLengthUnit = .seconds
    private(set) var upscaleFactor: FalSchemaField?
    private(set) var targetResolution: FalSchemaField?

    private init(endpointID: String, task: FalSchemaTask, output: FalOutputMedia) {
        self.endpointID = endpointID
        self.task = task
        self.output = output
    }

    var kind: CatalogEntry.Kind { task.catalogKind }

    static func make(contract: FalEndpointContract) -> Result<FalSchemaDialect, FalSchemaExclusion> {
        let endpointID = contract.endpointID
        func excluded(_ reason: String) -> Result<FalSchemaDialect, FalSchemaExclusion> {
            .failure(FalSchemaExclusion(endpointID: endpointID, reason: reason))
        }
        guard let task = classify(contract) else {
            return excluded("fal category '\(contract.metadata.category ?? "none")' maps to no supported generation task")
        }
        guard let output = contract.output, accepts(output, for: task) else {
            return excluded("its output declares no file NGV can read for \(task.rawValue)")
        }
        var dialect = FalSchemaDialect(endpointID: endpointID, task: task, output: output)
        dialect.bind(contract.input)
        let supplied = dialect.suppliedKeys
        let missing = contract.input.required.filter { !supplied.contains($0) }
        guard missing.isEmpty else {
            return excluded("requires \(missing.joined(separator: ", ")), which NGV does not supply")
        }
        if task.requiresControllableDuration && dialect.durationEncoding == nil {
            return excluded("has no controllable duration")
        }
        return .success(dialect)
    }

    var suppliedKeys: Set<String> {
        let fields: [FalSchemaField?] = [
            prompt, duration, aspectRatio, resolution, quality, outputFormat, outputCompression, background,
            imageSize, imageCount,
            imageReference, referenceImages, referenceVideos, referenceAudios, referenceAudio, mask,
            startFrame, endFrame, sourceVideo, sourceImage, generateAudio, voice, lyrics, instrumental,
            audioLength, upscaleFactor, targetResolution,
        ]
        return Set(fields.compactMap { $0?.key })
    }

    var surfacedAspectRatios: [String] {
        if let aspectRatio {
            return aspectRatio.property.enumValues.filter { !Self.automaticAspectTokens.contains($0.lowercased()) }
        }
        if case .presets(let tokens, _, _)? = imageSizeEncoding {
            return Self.presetAspects.filter { tokens[$0] != nil }
        }
        return []
    }

    var supportsAutomaticAspectRatio: Bool {
        aspectRatio?.property.enumValues.contains { Self.automaticAspectTokens.contains($0.lowercased()) } ?? false
    }

    var durationCapabilities: VideoDurationCapabilities {
        switch durationEncoding {
        case .tokens(let seconds, let automatic)?:
            return VideoDurationCapabilities(discrete: seconds.keys.sorted(), supportsAuto: automatic != nil)
        case .integerValues(let values)?:
            return VideoDurationCapabilities(discrete: values)
        case .integerRange(let low, let high)?:
            return VideoDurationCapabilities(range: VideoDurationCapabilities.Range(min: low, max: high))
        case .numberRange(let low, let high)?:
            guard let lower = Self.wholeNumber(Swift.max(low, 1), rounding: .up),
                  let upper = Self.wholeNumber(high, rounding: .down),
                  lower <= upper else { return VideoDurationCapabilities() }
            return VideoDurationCapabilities(range: VideoDurationCapabilities.Range(min: lower, max: upper))
        case nil:
            return VideoDurationCapabilities()
        }
    }

    var maxImagesPerRequest: Int {
        guard let maximum = imageCount.flatMap({ Self.wholeNumber($0.property.maximum, rounding: .down) }) else {
            return 1
        }
        return Swift.max(1, maximum)
    }

    var responseShape: CatalogEntry.ResponseShape {
        switch output {
        case .video: .video
        case .images: .images
        case .image: .upscaledImage
        case .audio: .audio
        }
    }

    func catalogEntry(displayName: String) -> CatalogEntry {
        CatalogEntry(
            id: endpointID,
            kind: kind,
            displayName: displayName,
            allowedEndpoints: [endpointID],
            responseShape: responseShape,
            uiCapabilities: uiCapabilities,
            qualities: kind == .image ? Self.nonEmpty(quality?.property.enumValues) : nil
        )
    }

    func falModel(displayName: String) -> FalModel {
        var model = FalModel(entry: catalogEntry(displayName: displayName))
        switch kind {
        case .image:
            model.imageSize = imageSizeEncoding != nil ? .imageSizeEnum : (aspectRatio != nil ? .aspectRatio : .none)
            model.imageRef = referenceImages != nil ? .array : (imageReference != nil ? .single : .none)
            model.imageSendsResolution = resolution != nil
            model.imageSendsQuality = quality != nil
            model.imageSendsMask = mask != nil
            model.imageUsesCustomSize = imageSizeEncoding?.acceptsDimensions == true
            model.productionQualityTargetIDs = quality?.property.enumValues ?? []
        case .video:
            model.videoDuration = legacyDurationMode
            model.videoSendsAspectRatio = aspectRatio != nil
            model.videoSendsResolution = resolution != nil
            model.videoGeneratesAudio = generateAudio != nil
            model.videoImageRef = false
            model.videoFirstLastFrames = startFrame != nil
            model.videoReferenceArrays = referenceImages != nil || referenceVideos != nil
                || referenceAudios != nil || referenceAudio != nil
        case .audio:
            model.audioMode = switch task {
            case .music: audioLengthUnit == .milliseconds ? .musicMs : .music
            case .soundEffect: .soundEffect
            default: .tts
            }
        case .upscale:
            model.upscaleKind = task == .videoUpscale ? FalUpscaleKind.video : .image
            model.upscaleScaleField = upscaleFactor?.key == "desired_increase" ? .desiredIncrease : .upscaleFactor
        }
        model.schemaDialect = self
        return model
    }

    static func nonEmpty(_ values: [String]?) -> [String]? {
        guard let values, !values.isEmpty else { return nil }
        return values
    }

    static func wholeNumber(_ value: Double?, rounding rule: FloatingPointRoundingRule) -> Int? {
        guard let value, value.isFinite, abs(value) < 1e12 else { return nil }
        return Int(value.rounded(rule))
    }

    // MARK: - Capabilities

    // Matches MCP discovery for endpoints whose processing speed has not been measured.
    private static let unratedUpscaleSpeed = "Medium"
    private static let unratedUpscaleP75Seconds = 60
    private static let automaticAspectTokens: Set<String> = ["auto", "adaptive"]
    private static let presetAspects = ["1:1", "16:9", "9:16", "4:3", "3:4"]
    private static let presetTokens: [String: [String]] = [
        "1:1": ["square_hd", "square"],
        "16:9": ["landscape_16_9"],
        "9:16": ["portrait_16_9"],
        "4:3": ["landscape_4_3"],
        "3:4": ["portrait_4_3"],
    ]

    private var uiCapabilities: CatalogEntry.UICapabilities {
        switch kind {
        case .video: .video(videoCaps)
        case .image: .image(imageCaps)
        case .audio: .audio(audioCaps)
        case .upscale: .upscale(UpscaleCaps(
            speed: Self.unratedUpscaleSpeed,
            p75DurationSeconds: Self.unratedUpscaleP75Seconds,
            supportedTypes: [task == .videoUpscale ? "video" : "image"]
        ))
        }
    }

    private var videoCaps: VideoCaps {
        let images = Self.arrayLimit(referenceImages)
        let videos = Self.arrayLimit(referenceVideos)
        let audios = referenceAudios != nil ? Self.arrayLimit(referenceAudios) : (referenceAudio != nil ? 1 : 0)
        let durations = durationCapabilities
        let requiresSource = sourceVideo?.isRequired == true
        let sourceOperation: VideoSourceOperationV1? = requiresSource
            ? (task == .videoExtend ? VideoSourceOperationV1.extendForward : .transform)
            : nil
        return VideoCaps(
            durations: durations.discrete,
            durationRange: durations.range,
            supportsAutomaticDuration: durations.supportsAuto,
            resolutions: Self.nonEmpty(resolution?.property.enumValues),
            aspectRatios: surfacedAspectRatios,
            supportsFirstFrame: startFrame != nil,
            supportsLastFrame: endFrame != nil,
            maxReferenceImages: images,
            maxReferenceVideos: videos,
            maxReferenceAudios: audios,
            maxTotalReferences: images + videos + audios,
            maxCombinedVideoRefSeconds: nil,
            maxCombinedAudioRefSeconds: nil,
            framesAndReferencesExclusive: false,
            referenceTagNoun: referenceImages != nil ? "Image" : "reference",
            requiresSourceVideo: requiresSource,
            requiresReferenceImage: startFrame?.isRequired == true || referenceImages?.isRequired == true,
            sourceVideoOperation: sourceOperation
        )
    }

    // The import path stores still raster images.
    private static let unimportableImageFormats: Set<String> = ["gif", "svg"]

    private var offersGPTImageSizes: Bool {
        GPTImageEndpoint(endpointID) != nil && resolution == nil && aspectRatio == nil
            && imageSizeEncoding?.acceptsDimensions == true
    }

    private var imageCaps: ImageCaps {
        let referenceMaximum = referenceImages != nil
            ? Self.arrayLimit(referenceImages)
            : (imageReference != nil ? 1 : 0)
        let referenceRequired = referenceImages?.isRequired == true || imageReference?.isRequired == true
        let gptImageSizes = offersGPTImageSizes
        let offersAutomatic = imageSizeEncoding?.acceptsAutomatic == true
        return ImageCaps(
            resolutions: gptImageSizes
                ? GPTImageEndpoint.resolutions.filter { offersAutomatic || $0 != "auto" }
                : Self.nonEmpty(resolution?.property.enumValues),
            aspectRatios: gptImageSizes
                ? GPTImageEndpoint.aspectRatios.filter { offersAutomatic || $0 != "auto" }
                : surfacedAspectRatios,
            qualities: Self.nonEmpty(quality?.property.enumValues),
            supportsImageReference: referenceMaximum > 0,
            requiresImageReference: referenceRequired,
            minReferenceImages: referenceRequired ? Swift.max(1, referenceImages?.property.minItems ?? 1) : 0,
            maxReferenceImages: referenceMaximum,
            maxImages: maxImagesPerRequest,
            backgrounds: Self.nonEmpty(background?.property.enumValues),
            outputFormats: Self.nonEmpty(outputFormat?.property.enumValues.filter {
                !Self.unimportableImageFormats.contains($0.lowercased())
            }),
            defaultOutputFormat: outputFormat?.property.defaultValue?.text,
            supportsOutputCompression: outputCompression != nil,
            supportsMask: mask != nil,
            customSize: gptImageSizes ? GPTImageEndpoint.customSize : nil
        )
    }

    private var audioCaps: AudioCaps {
        let category: String
        let label: String
        switch task {
        case .music:
            category = "music"
            label = "Music description"
        case .soundEffect:
            category = "sfx"
            label = "Sound description"
        default:
            category = "tts"
            label = "Text to speak"
        }
        let inputs: [String]
        if let sourceVideo {
            inputs = sourceVideo.isRequired ? ["video"] : ["text", "video"]
        } else {
            inputs = ["text"]
        }
        let scale = audioLengthScale
        return AudioCaps(
            category: category,
            voices: Self.nonEmpty(voice?.property.enumValues),
            defaultVoice: voice?.property.defaultValue?.text,
            supportsLyrics: lyrics != nil,
            supportsInstrumental: instrumental != nil,
            supportsStyleInstructions: false,
            durations: nil,
            minPromptLength: 1,
            inputs: inputs,
            promptLabel: label,
            minSeconds: audioLength?.property.minimum.flatMap { Self.wholeNumber($0 / scale, rounding: .up) },
            maxSeconds: audioLength?.property.maximum.flatMap { Self.wholeNumber($0 / scale, rounding: .down) }
        )
    }

    var audioLengthScale: Double { audioLengthUnit == .milliseconds ? 1000 : 1 }

    private var legacyDurationMode: FalDurationMode {
        guard case .tokens(let seconds, let automatic)? = durationEncoding else { return .plainSeconds }
        if seconds.values.contains(where: { $0.lowercased().hasSuffix("s") }) { return .secondsSuffix }
        return automatic != nil ? .secondsOrAuto : .plainSeconds
    }

    private static func arrayLimit(_ field: FalSchemaField?) -> Int {
        guard let field else { return 0 }
        return Swift.max(0, field.property.maxItems ?? 1)
    }

    // MARK: - Binding

    private mutating func bind(_ input: FalInputSchema) {
        func field(_ keys: [String], _ type: FalSchemaValueType? = nil) -> FalSchemaField? {
            for key in keys {
                guard let property = input.properties[key] else { continue }
                if let type, !property.accepts(type) { continue }
                return FalSchemaField(key: key, property: property, isRequired: input.required.contains(key))
            }
            return nil
        }
        func numericField(_ keys: [String]) -> FalSchemaField? {
            for key in keys {
                guard let property = input.properties[key],
                      property.types.contains(.integer) || property.types.contains(.number) else { continue }
                return FalSchemaField(key: key, property: property, isRequired: input.required.contains(key))
            }
            return nil
        }
        switch kind {
        case .image:
            prompt = field(["prompt"], .string)
            negativePrompt = field(["negative_prompt"], .string)
            if let size = field(["image_size"]), let encoding = Self.parseImageSizeEncoding(size.property) {
                imageSize = size
                imageSizeEncoding = encoding
            }
            aspectRatio = field(["aspect_ratio"], .string)
            resolution = field(["resolution"], .string)
            quality = field(["quality"], .string)
            outputFormat = field(["output_format"], .string)
            outputCompression = numericField(["output_compression"])
            background = field(["background"], .string)
            imageCount = numericField(["num_images"])
            referenceImages = field(["image_urls", "reference_image_urls"], .array)
            imageReference = field(["image_url"], .string)
            mask = field(["mask_url", "mask_image_url"], .string)
        case .video:
            prompt = field(["prompt"], .string)
            negativePrompt = field(["negative_prompt"], .string)
            if let candidate = field(["duration", "duration_seconds"]),
               let encoding = Self.parseDurationEncoding(candidate.property) {
                duration = candidate
                durationEncoding = encoding
            }
            aspectRatio = field(["aspect_ratio"], .string)
            resolution = field(["resolution"], .string)
            generateAudio = field(["generate_audio"], .boolean)
            startFrame = field(["start_image_url", "first_frame_url", "image_url"], .string)
            if startFrame != nil {
                endFrame = field(["end_image_url", "last_frame_url", "tail_image_url"], .string)
            }
            referenceImages = field(["image_urls", "reference_image_urls"], .array)
            referenceVideos = field(["video_urls", "reference_video_urls"], .array)
            referenceAudios = field(["audio_urls", "reference_audio_urls"], .array)
            if referenceAudios == nil {
                referenceAudio = field(["audio_url"], .string)
            }
            sourceVideo = field(["video_url"], .string)
        case .audio:
            prompt = field(["prompt", "text"], .string)
            voice = field(["voice", "voice_id"], .string)
            lyrics = field(["lyrics"], .string)
            instrumental = field(["force_instrumental", "instrumental"], .boolean)
            switch task {
            case .music:
                if let milliseconds = numericField(["music_length_ms"]) {
                    audioLength = milliseconds
                    audioLengthUnit = .milliseconds
                } else {
                    audioLength = numericField(["seconds_total", "duration"])
                }
            case .soundEffect:
                audioLength = numericField(["duration_seconds", "duration"])
            default:
                break
            }
            sourceVideo = field(["video_url"], .string)
        case .upscale:
            if task == .videoUpscale {
                sourceVideo = field(["video_url"], .string)
            } else {
                sourceImage = field(["image_url"], .string)
            }
            upscaleFactor = field(["upscale_factor", "desired_increase", "scale"])
            targetResolution = field(["target_resolution"], .string)
        }
    }

    private static func parseDurationEncoding(_ property: FalSchemaProperty) -> FalDurationEncoding? {
        if !property.enumValues.isEmpty {
            if property.accepts(.string) {
                var seconds: [Int: String] = [:]
                var automatic: String?
                for token in property.enumValues {
                    let lowered = token.lowercased()
                    if lowered == "auto" {
                        automatic = token
                    } else if let value = Int(lowered.hasSuffix("s") ? String(lowered.dropLast()) : lowered),
                              value > 0, seconds[value] == nil {
                        seconds[value] = token
                    }
                }
                return seconds.isEmpty && automatic == nil ? nil : .tokens(seconds: seconds, automatic: automatic)
            }
            let values = Set(property.enumValues.compactMap { Int($0) }.filter { $0 > 0 })
            return values.isEmpty ? nil : .integerValues(values.sorted())
        }
        guard let upper = property.maximum else { return nil }
        if property.types.contains(.integer) {
            guard let low = wholeNumber(property.minimum ?? 1, rounding: .up),
                  let high = wholeNumber(upper, rounding: .down) else { return nil }
            let lower = Swift.max(1, low)
            return lower <= high ? .integerRange(min: lower, max: high) : nil
        }
        if property.types.contains(.number) {
            let lower = property.minimum ?? 0
            return lower <= upper && upper >= 1 ? .numberRange(min: lower, max: upper) : nil
        }
        return nil
    }

    private static func parseImageSizeEncoding(_ property: FalSchemaProperty) -> FalImageSizeEncoding? {
        let acceptsDimensions = property.types.contains(.object)
            && Set(property.objectPropertyNames).isSuperset(of: ["width", "height"])
        var tokens: [String: String] = [:]
        for aspect in presetAspects {
            if let token = presetTokens[aspect]?.first(where: { property.enumValues.contains($0) }) {
                tokens[aspect] = token
            }
        }
        let automatic = property.enumValues.first { $0.lowercased() == "auto" }
        if tokens.isEmpty && automatic == nil {
            return acceptsDimensions ? .dimensions : nil
        }
        return .presets(tokensByAspect: tokens, automatic: automatic, acceptsDimensions: acceptsDimensions)
    }

    // MARK: - Classification

    private static func accepts(_ output: FalOutputMedia, for task: FalSchemaTask) -> Bool {
        switch (task.catalogKind, output) {
        case (.video, .video), (.audio, .audio), (.image, .image), (.image, .images): true
        case (.upscale, .video): task == .videoUpscale
        case (.upscale, .image), (.upscale, .images): task == .imageUpscale
        default: false
        }
    }

    static func classify(_ contract: FalEndpointContract) -> FalSchemaTask? {
        let id = contract.endpointID.lowercased()
        let segments = Set(id.split(separator: "/").map { String($0) })
        let tags = Set(contract.metadata.tags.map { $0.lowercased() })
        let properties = contract.input.properties
        let required = Set(contract.input.required)
        func idContains(_ fragments: String...) -> Bool { fragments.contains { id.contains($0) } }
        func has(_ keys: String...) -> Bool { keys.contains { properties[$0] != nil } }
        func requires(_ keys: String...) -> Bool { keys.contains { required.contains($0) } }

        switch contract.metadata.category ?? "" {
        case "text-to-image":
            if has("mask_url", "mask_image_url") { return .imageInpaint }
            if requires("image_url", "image_urls", "reference_image_urls") { return .imageEdit }
            return .imageConcept
        case "image-to-image":
            if idContains("upscal") { return .imageUpscale }
            if has("mask_url", "mask_image_url") || idContains("inpaint") { return .imageInpaint }
            return .imageEdit
        case "text-to-video":
            return idContains("camera-control", "camera_control") ? .videoCameraControl : .videoFromText
        case "image-to-video":
            if idContains("lipsync", "lip-sync") { return .videoLipSync }
            if idContains("camera-control", "camera_control") { return .videoCameraControl }
            let hasStart = has("start_image_url", "first_frame_url", "image_url")
            let hasReferences = has(
                "image_urls", "reference_image_urls", "video_urls",
                "reference_video_urls", "audio_urls", "reference_audio_urls"
            )
            if hasStart, requires("end_image_url", "last_frame_url", "tail_image_url") || idContains("first-last") {
                return .videoFromFirstLastFrame
            }
            if hasReferences, idContains("reference") || !hasStart { return .videoFromReferences }
            return hasStart ? .videoFromStartFrame : nil
        case "video-to-video":
            if idContains("upscal") { return .videoUpscale }
            if idContains("extend") { return .videoExtend }
            if idContains("lipsync", "lip-sync") { return .videoLipSync }
            return .videoEdit
        case "audio-to-video":
            return .videoLipSync
        case "text-to-speech":
            return idContains("dialogue") ? .dialogue : .speech
        case "text-to-audio":
            if idContains("dialogue") { return .dialogue }
            if segments.contains("tts") || idContains("text-to-speech") { return .speech }
            if idContains("music", "song") || tags.contains("music") { return .music }
            if idContains("sound-effect", "sound_effect", "sfx") || tags.contains("sfx") { return .soundEffect }
            return nil
        case "audio-to-audio":
            if idContains("stem", "separat") { return .stemSeparation }
            if idContains("voice-chang", "voice-conver") { return .voiceChange }
            return nil
        case "speech-to-speech":
            return .voiceChange
        case "video-to-audio":
            return .soundEffect
        default:
            return nil
        }
    }
}
