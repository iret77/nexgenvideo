import Foundation

/// Production task a model endpoint serves; raw values are a stable agent tool-schema contract.
enum GenerationTask: String, Codable, Sendable, CaseIterable, Identifiable {
    case imageConcept = "image_concept"
    case imageEdit = "image_edit"
    case imageInpaint = "image_inpaint"
    case imageUpscale = "image_upscale"
    case videoFromText = "video_from_text"
    case videoFromStartFrame = "video_from_start_frame"
    case videoFromFirstLastFrame = "video_from_first_last_frame"
    case videoFromReferences = "video_from_references"
    case videoExtend = "video_extend"
    case videoLipSync = "video_lip_sync"
    case videoEdit = "video_edit"
    case videoCameraControl = "video_camera_control"
    case videoUpscale = "video_upscale"
    case speech
    case dialogue
    case music
    case soundEffect = "sound_effect"
    case voiceChange = "voice_change"
    case stemSeparation = "stem_separation"

    enum Medium: String, Codable, Sendable {
        case image
        case video
        case audio
    }

    var id: String { rawValue }

    var medium: Medium {
        switch self {
        case .imageConcept, .imageEdit, .imageInpaint, .imageUpscale:
            .image
        case .videoFromText, .videoFromStartFrame, .videoFromFirstLastFrame, .videoFromReferences,
             .videoExtend, .videoLipSync, .videoEdit, .videoCameraControl, .videoUpscale:
            .video
        case .speech, .dialogue, .music, .soundEffect, .voiceChange, .stemSeparation:
            .audio
        }
    }

    var sectionTitle: String {
        switch self {
        case .imageConcept: String(localized: "Image Generation")
        case .imageEdit: String(localized: "Image Editing")
        case .imageInpaint: String(localized: "Inpainting")
        case .imageUpscale: String(localized: "Image Upscaling")
        case .videoFromText: String(localized: "Text to Video")
        case .videoFromStartFrame: String(localized: "Start Frame to Video")
        case .videoFromFirstLastFrame: String(localized: "First and Last Frame to Video")
        case .videoFromReferences: String(localized: "Reference to Video")
        case .videoExtend: String(localized: "Video Extension")
        case .videoLipSync: String(localized: "Lip Sync")
        case .videoEdit: String(localized: "Video Editing")
        case .videoCameraControl: String(localized: "Camera Control")
        case .videoUpscale: String(localized: "Video Upscaling")
        case .speech: String(localized: "Speech")
        case .dialogue: String(localized: "Dialogue")
        case .music: String(localized: "Music")
        case .soundEffect: String(localized: "Sound Effects")
        case .voiceChange: String(localized: "Voice Conversion")
        case .stemSeparation: String(localized: "Stem Separation")
        }
    }
}
