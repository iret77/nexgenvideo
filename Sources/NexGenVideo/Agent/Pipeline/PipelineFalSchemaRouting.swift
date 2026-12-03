import Foundation
import NexGenEngine

struct ProviderAdapterInputCounts: Sendable, Equatable {
    var source = 0
    var start = 0
    var end = 0
    var image = 0
    var video = 0
    var audio = 0
    var geometry = 0
}

// Routed fal requests for runtime-discovered models: exact schema keys, no substituted or dropped input.
enum PipelineFalSchemaRouting {
    static func routeDeficit(
        _ dialect: FalSchemaDialect,
        inputs: ProviderAdapterInputCounts,
        inputPolicy: ProviderProductionInputPolicyV1,
        requirement: ProductionRequirementV1
    ) -> String? {
        let model = dialect.endpointID
        guard dialect.kind == .video else { return "\(model) is not a video generation endpoint." }
        guard dialect.prompt != nil else { return "\(model) has no prompt input for the compiled prompt." }
        guard inputs.geometry == 0 else { return "\(model) accepts no geometry inputs." }
        let required: [(field: FalSchemaField?, count: Int, noun: String)] = [
            (dialect.startFrame, inputs.start, "a start frame"),
            (dialect.endFrame, inputs.end, "a last frame"),
            (dialect.sourceVideo, inputs.source, "a source video"),
            (dialect.referenceImages, inputs.image, "reference images"),
            (dialect.referenceVideos, inputs.video, "reference videos"),
            (dialect.referenceAudios ?? dialect.referenceAudio, inputs.audio, "reference audio"),
        ]
        for entry in required {
            if let field = entry.field, field.isRequired, entry.count == 0 {
                return "\(model) requires \(entry.noun) in \(field.key), but this shot plans none."
            }
        }
        let offered: [(present: Bool, count: Int, noun: String)] = [
            (dialect.startFrame != nil, inputs.start, "start frame"),
            (dialect.endFrame != nil, inputs.end, "last frame"),
            (dialect.referenceImages != nil, inputs.image, "reference image"),
            (dialect.referenceVideos != nil, inputs.video, "reference video"),
            (dialect.referenceAudios != nil || dialect.referenceAudio != nil, inputs.audio, "reference audio"),
        ]
        for entry in offered where entry.count > 0 && !entry.present {
            return "\(model) has no \(entry.noun) input, so this shot's planned \(entry.noun) cannot be sent."
        }
        if inputs.source > 0 || inputPolicy.requiresSourceVideo {
            guard dialect.task == .videoExtend, dialect.sourceVideo != nil,
                  inputPolicy.sourceOperation == .extendForward else {
                return "\(model) is a \(dialect.task.rawValue) endpoint; a source video is sent to fal only "
                    + "as a native forward extension (videoExtend)."
            }
        }
        let limits: [(field: FalSchemaField?, count: Int, noun: String)] = [
            (dialect.referenceImages, inputs.image, "reference images"),
            (dialect.referenceVideos, inputs.video, "reference videos"),
            (dialect.referenceAudios, inputs.audio, "reference audios"),
        ]
        for entry in limits where entry.count > 0 {
            guard let field = entry.field else { continue }
            if let maximum = field.property.maxItems, entry.count > maximum {
                return "\(model) accepts at most \(maximum) \(entry.noun) in \(field.key); this shot plans \(entry.count)."
            }
            if let minimum = field.property.minItems, entry.count < minimum {
                return "\(model) needs at least \(minimum) \(entry.noun) in \(field.key); this shot plans \(entry.count)."
            }
        }
        if dialect.referenceAudios == nil, let field = dialect.referenceAudio, inputs.audio > 1 {
            return "\(model) accepts 1 reference audio in \(field.key); this shot plans \(inputs.audio)."
        }
        if let value = requirement.aspectRatio, !value.isEmpty {
            guard let field = dialect.aspectRatio else {
                return "\(model) has no aspect-ratio input for the required aspect ratio \(value)."
            }
            guard FalSchemaDialect.choiceValue(value, for: field) != nil else {
                return "\(model) does not accept aspect ratio \(value) in \(field.key)."
            }
        }
        if let value = requirement.resolution, !value.isEmpty {
            guard let field = dialect.resolution else {
                return "\(model) has no resolution input for the required resolution \(value)."
            }
            guard FalSchemaDialect.choiceValue(value, for: field) != nil else {
                return "\(model) does not accept resolution \(value) in \(field.key)."
            }
        }
        if requirement.requiresOutputAudio, dialect.generateAudio == nil {
            return "\(model) has no native-audio input for the required output audio."
        }
        if requirement.duration != nil, dialect.duration == nil {
            return "\(model) has no duration input for the required duration."
        }
        return nil
    }

    static func envelopeViolation(
        _ dialect: FalSchemaDialect,
        params: VideoGenerationParams,
        input: [String: Any],
        requirement: ProductionRequirementV1,
        sourceOperation: VideoSourceOperationV1?
    ) -> String? {
        let model = dialect.endpointID
        guard dialect.kind == .video else { return "\(model) is not a video generation endpoint." }
        if let violation = dialect.videoRequestViolation(params) { return violation }
        guard let prompt = dialect.prompt else { return "\(model) has no prompt input for the compiled prompt." }
        var expected: [String: Any] = [prompt.key: params.prompt]
        if let field = dialect.duration {
            guard let value = dialect.encodedDuration(params.duration) else {
                return "\(model) cannot encode duration \(params.duration.displayLabel) in \(field.key)."
            }
            expected[field.key] = value
        } else if requirement.duration != nil {
            return "\(model) has no duration input for the routed duration."
        }
        if !params.aspectRatio.isEmpty {
            guard let field = dialect.aspectRatio,
                  let value = FalSchemaDialect.choiceValue(params.aspectRatio, for: field) else {
                return "\(model) cannot receive aspect ratio \(params.aspectRatio)."
            }
            expected[field.key] = value
        }
        if let resolution = params.resolution, !resolution.isEmpty {
            guard let field = dialect.resolution,
                  let value = FalSchemaDialect.choiceValue(resolution, for: field) else {
                return "\(model) cannot receive resolution \(resolution)."
            }
            expected[field.key] = value
        }
        if let field = dialect.generateAudio {
            expected[field.key] = params.generateAudio
        } else if params.generateAudio {
            return "\(model) has no native-audio input."
        }
        if let url = params.startFrameURL {
            guard let field = dialect.startFrame else { return "\(model) has no start-frame input." }
            expected[field.key] = url
        }
        if let url = params.endFrameURL {
            guard let field = dialect.endFrame else { return "\(model) has no last-frame input." }
            expected[field.key] = url
        }
        if let url = params.sourceVideoURL {
            guard dialect.task == .videoExtend, sourceOperation == .extendForward,
                  let field = dialect.sourceVideo else {
                return "\(model) receives a source video only as a native forward extension."
            }
            expected[field.key] = url
        }
        if !params.referenceImageURLs.isEmpty {
            guard let field = dialect.referenceImages else {
                return "\(model) has no reference-image input; a reference image is never sent as a frame."
            }
            expected[field.key] = params.referenceImageURLs
        }
        if !params.referenceVideoURLs.isEmpty {
            guard let field = dialect.referenceVideos else { return "\(model) has no reference-video input." }
            expected[field.key] = params.referenceVideoURLs
        }
        if !params.referenceAudioURLs.isEmpty {
            if let field = dialect.referenceAudios {
                expected[field.key] = params.referenceAudioURLs
            } else if let field = dialect.referenceAudio, params.referenceAudioURLs.count == 1 {
                expected[field.key] = params.referenceAudioURLs[0]
            } else {
                return "\(model) cannot receive \(params.referenceAudioURLs.count) reference audios."
            }
        }
        guard Set(input.keys) == Set(expected.keys) else {
            return "The final fal request for \(model) sends \(input.keys.sorted()) "
                + "instead of its schema fields \(expected.keys.sorted())."
        }
        for (key, value) in expected.sorted(by: { $0.key < $1.key }) where !sameJSONValue(input[key], value) {
            return "The final fal request for \(model) changed \(key)."
        }
        return nil
    }

    private static func sameJSONValue(_ actual: Any?, _ expected: Any) -> Bool {
        switch expected {
        case let value as String: actual as? String == value
        case let value as Bool: actual as? Bool == value
        case let value as Int: actual as? Int == value
        case let value as Double: actual as? Double == value
        case let value as [String]: actual as? [String] == value
        default: false
        }
    }
}
