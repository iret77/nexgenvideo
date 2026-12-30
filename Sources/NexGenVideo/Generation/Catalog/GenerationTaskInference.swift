import Foundation

/// The use case a generation request serves, read from the inputs it carries.
enum GenerationTaskInference {
    static func video(
        startFrame: Bool,
        endFrame: Bool,
        references: Bool,
        sourceVideo: Bool,
        extendsSource: Bool = false
    ) -> GenerationTask {
        if sourceVideo { return extendsSource ? .videoExtend : .videoEdit }
        if endFrame { return .videoFromFirstLastFrame }
        if startFrame { return .videoFromStartFrame }
        return references ? .videoFromReferences : .videoFromText
    }

    /// A panel request: what the selected model does with the source video decides between editing and extending it.
    static func video(
        startFrame: Bool,
        endFrame: Bool,
        references: Bool,
        sourceVideo: Bool,
        operation: VideoSourceOperationV1?
    ) -> GenerationTask {
        let extends = switch operation {
        case .extendForward, .extendBackward: true
        case .transform, nil: false
        }
        return video(startFrame: startFrame, endFrame: endFrame, references: references, sourceVideo: sourceVideo,
                     extendsSource: extends)
    }

    static func image(mask: Bool, references: Bool) -> GenerationTask {
        if mask { return .imageInpaint }
        return references ? .imageEdit : .imageConcept
    }

    /// Speech with a voice, music with lyrics or an instrumental choice; other audio requests name no single use case.
    static func audio(voice: Bool, lyrics: Bool, instrumental: Bool) -> GenerationTask? {
        if voice { return .speech }
        return lyrics || instrumental ? .music : nil
    }

    static func upscale(video: Bool) -> GenerationTask {
        video ? .videoUpscale : .imageUpscale
    }

    /// Use cases a planned shot's conditioning can serve, the most likely first.
    static func shot(_ conditioning: PipelineProductionPlanWriter.Conditioning) -> [GenerationTask] {
        switch conditioning {
        case .none: [.videoFromText, .videoFromReferences]
        case .start, .predecessorFrame: [.videoFromStartFrame]
        case .end, .startEnd: [.videoFromFirstLastFrame]
        case .nativeExtension: [.videoExtend]
        case .sourceVideo: [.videoEdit]
        }
    }
}
