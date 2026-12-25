import Foundation

/// Longest difference in seconds between two shot times that still counts as equal.
public let shotlistDurationEpsilon = 1e-3

/// Shot sizes the plan checks classify.
public enum Framing: String, Codable, Sendable, CaseIterable {
    case wide
    case full
    case ms
    case mcu
    case cu
    case ecu
    case ots
    case pov
    case insert
    case aerial
}

/// How a shot's footage is sourced. NexGenVideo is a full NLE: any shot may be
/// AI-generated, imported, or imported-then-AI-post-processed.
///
/// - `generated`: rendered by a provider (the classic image/video pipeline).
/// - `imported`: pre-existing footage the user brings in (usually live action,
///   but any content form: animation, screencast, archive). For material still
///   to be shot the assistant emits directorial specs
///   (framing/camera/light/blocking/style refs), never a generation prompt.
///   Never provider-rendered.
/// - `aiEnhanced`: imported live footage carried through a provider
///   video-to-video pass (the existing "AI Edit" path). Provider-billed.
public enum SourceMode: String, Codable, Sendable, CaseIterable {
    case generated
    case imported
    case aiEnhanced = "ai_enhanced"
}

public enum CameraMovement: String, Codable, Sendable, CaseIterable {
    case `static`
    case pan
    case tilt
    case dollyIn = "dolly_in"
    case dollyOut = "dolly_out"
    case tracking
    case handheld
    case crane
    case orbit
    case zoom
    case other

    public func promptProse(detail: String? = nil) -> String {
        let normalizedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let movement: String
        switch self {
        case .static: movement = "locked-off static camera"
        case .pan: movement = "single controlled pan"
        case .tilt: movement = "single controlled tilt"
        case .dollyIn: movement = "single controlled dolly-in"
        case .dollyOut: movement = "single controlled dolly-out"
        case .tracking: movement = "single controlled tracking move"
        case .handheld: movement = "controlled handheld movement"
        case .crane: movement = "single controlled crane move"
        case .orbit: movement = "single controlled orbit"
        case .zoom: movement = "single controlled optical zoom"
        case .other: movement = normalizedDetail ?? "single controlled camera movement"
        }
        guard self != .other,
              let detail = normalizedDetail,
              !detail.isEmpty else { return movement }
        return "\(movement): \(detail)"
    }
}

public enum NarrativeBeat: String, Codable, Sendable, CaseIterable, Hashable {
    case establish
    case action
    case reaction
    case detail
    case transition
    case performance
    case atmosphere
}

public enum RenderabilityRisk: String, Codable, Sendable, CaseIterable, Hashable {
    case readableInFrameText = "readable_in_frame_text"
    case mirrorReflection = "mirror_reflection"
    case fineMotorHands = "fine_motor_hands"
    case closeUpEatingDrinking = "close_up_eating_drinking"
    case denseFaceCrowd = "dense_face_crowd"
    case continuousFight = "continuous_fight"
    case physicsShowcase = "physics_showcase"
    case vehicleMechanics = "vehicle_mechanics"
    case identityDrift = "identity_drift"
    case nonEnglishLipSync = "non_english_lip_sync"
    case longTake = "long_take"
    case aggressiveCameraMove = "aggressive_camera_move"
    case complexInteraction = "complex_interaction"
}
