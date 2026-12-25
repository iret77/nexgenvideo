import Foundation

public enum SequenceReviewScopeV1: String, Codable, Sendable, Equatable {
    case adjacentPair = "adjacent_pair"
    case wholePlayback = "whole_playback"
}

public enum SequenceReviewCategoryV1: String, Codable, Sendable, Equatable, CaseIterable {
    case identity
    case stateAndProps = "state_and_props"
    case geographyAndScreenDirection = "geography_and_screen_direction"
    case actionAndTransition = "action_and_transition"
    case timingAndPacing = "timing_and_pacing"
    case camera
    case visualArtifact = "visual_artifact"
    case audio
}

public enum SequenceReviewSeverityV1: String, Codable, Sendable, Equatable {
    case info, warning, blocking
}

public enum SequenceReviewActionV1: String, Codable, Sendable, Equatable {
    case accept
    case localRepair = "local_repair"
    case reroll
    case rescue
    case rewind
}

public enum SequenceReviewerKindV1: String, Codable, Sendable, Equatable {
    case deterministicEngine = "deterministic_engine"
    case nativeUser = "native_user"
    case model
}

public struct SequenceReviewerProvenanceV1: Codable, Sendable, Equatable {
    public let kind: SequenceReviewerKindV1
    public let reviewerID: String
    public let modelID: String?
    public let promptPath: String?
    public let promptSHA256: String?
    public let responsePath: String?
    public let responseSHA256: String?

    private enum CodingKeys: String, CodingKey {
        case kind
        case reviewerID = "reviewer_id"
        case modelID = "model_id"
        case promptPath = "prompt_path"
        case promptSHA256 = "prompt_sha256"
        case responsePath = "response_path"
        case responseSHA256 = "response_sha256"
    }

    public init(
        kind: SequenceReviewerKindV1,
        reviewerID: String,
        modelID: String? = nil,
        promptPath: String? = nil,
        promptSHA256: String? = nil,
        responsePath: String? = nil,
        responseSHA256: String? = nil
    ) {
        self.kind = kind
        self.reviewerID = reviewerID
        self.modelID = modelID
        self.promptPath = promptPath
        self.promptSHA256 = promptSHA256
        self.responsePath = responsePath
        self.responseSHA256 = responseSHA256
    }
}

public struct SequenceReviewFindingV1: Codable, Sendable, Equatable {
    public let id: String
    public let scope: SequenceReviewScopeV1
    public let category: SequenceReviewCategoryV1
    public let severity: SequenceReviewSeverityV1
    public let shotIDs: [String]
    public let startFrame: Int
    public let endFrame: Int
    public let evidence: String
    public let recommendedAction: SequenceReviewActionV1
    public let provenance: SequenceReviewerProvenanceV1

    private enum CodingKeys: String, CodingKey {
        case id, scope, category, severity
        case shotIDs = "shot_ids"
        case startFrame = "start_frame"
        case endFrame = "end_frame"
        case evidence
        case recommendedAction = "recommended_action"
        case provenance
    }

    public init(
        id: String,
        scope: SequenceReviewScopeV1,
        category: SequenceReviewCategoryV1,
        severity: SequenceReviewSeverityV1,
        shotIDs: [String],
        startFrame: Int,
        endFrame: Int,
        evidence: String,
        recommendedAction: SequenceReviewActionV1,
        provenance: SequenceReviewerProvenanceV1
    ) {
        self.id = id
        self.scope = scope
        self.category = category
        self.severity = severity
        self.shotIDs = shotIDs
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.evidence = evidence
        self.recommendedAction = recommendedAction
        self.provenance = provenance
    }
}
