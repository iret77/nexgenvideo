import Foundation

/// A model-owned prompt axis that the approved plan records but a 3.6.0 video prompt states only
/// when it is deliberately steered (economy doctrine, skill 3.6.0 rules 4, 6 and 7).
public enum PromptSteeringAxisV1: String, Codable, Sendable, CaseIterable, Comparable {
    /// The camera line: planned camera movement and the structured camera setup (lens and height).
    case camera
    case continuityLocks = "continuity_locks"
    case matchActionCue = "match_action_cue"
    case rescueCut = "rescue_cut"

    public static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// Why a model-owned axis is steered. "I don't trust the model" is not a reason.
public enum PromptSteeringReasonV1: String, Codable, Sendable, CaseIterable {
    /// The canon states it in so many words.
    case canon
    /// The look needs exactly that control.
    case deliberateLook = "deliberate_look"
    /// A failed batch of this take showed the model doing that one thing against the canon.
    case failedBatch = "failed_batch"
}

/// One recorded reason for projecting a model-owned axis into a 3.6.0 video prompt.
/// It is listed in the Render Slate's Crew choices.
public struct PromptSteeringV1: Codable, Sendable, Equatable {
    public let axis: PromptSteeringAxisV1
    public let reason: PromptSteeringReasonV1
    /// The canon line, the look decision or the failed batch the reason rests on.
    public let basis: String
    /// The camera line of a free compile (axis `camera` only): a prompt without a planned shot has no
    /// plan to take the camera from, so the steering entry carries it. Nil for planned shots, whose
    /// camera comes verbatim from the plan; omitted from the encoded bytes when nil.
    public let camera: String?

    public init(axis: PromptSteeringAxisV1, reason: PromptSteeringReasonV1, basis: String, camera: String? = nil) {
        self.axis = axis
        self.reason = reason
        self.basis = basis
        self.camera = camera
    }

    /// Validated steering in axis order: one entry per axis, each with a non-empty basis.
    public static func canonical(_ steering: [PromptSteeringV1]) throws -> [PromptSteeringV1] {
        var seen = Set<PromptSteeringAxisV1>()
        for item in steering {
            guard seen.insert(item.axis).inserted else {
                throw PromptEconomyErrorV1.duplicateAxis(item.axis.rawValue)
            }
            guard !item.basis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PromptEconomyErrorV1.missingBasis(item.axis.rawValue)
            }
            if let camera = item.camera {
                guard item.axis == .camera, !camera.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PromptEconomyErrorV1.cameraOffAxis(item.axis.rawValue)
                }
            }
        }
        return steering.sorted { $0.axis < $1.axis }
    }
}

public enum PromptEconomyErrorV1: Error, Sendable, Equatable, LocalizedError {
    case duplicateAxis(String)
    case missingBasis(String)
    case steeringWithoutEconomy
    case techniqueWithoutEconomy
    case candidateWithoutTechnique
    case cameraOffAxis(String)

    public var errorDescription: String? {
        switch self {
        case .duplicateAxis(let axis):
            return "Steer the \(axis) axis at most once per prompt."
        case .missingBasis(let axis):
            return "Steering the \(axis) axis needs its basis: the canon line, the look decision or the failed batch."
        case .steeringWithoutEconomy:
            return "This project's production knowledge projects every plan directive; steering applies only to projects pinned to knowledge 3.6.0 or later."
        case .techniqueWithoutEconomy:
            return "A prompting technique applies only to projects pinned to knowledge 3.6.0 or later."
        case .candidateWithoutTechnique:
            return "A technique candidate compile names the candidate technique."
        case .cameraOffAxis(let axis):
            return "A steering entry carries a camera line only on the camera axis, and not empty (entry: \(axis))."
        }
    }
}

/// Which plan directives a compiled video prompt states, and how the prompt is wrapped.
/// Legacy (3.1.1) projects every plan directive and keeps the `OUTPUT:` line, byte for byte.
public struct VideoPromptProjectionV1: Sendable, Equatable {
    public let revision: ProductionKnowledgeRevisionV1
    /// Canonical steering (axis order). Always empty for a revision without the economy doctrine.
    public let steering: [PromptSteeringV1]
    /// The project's recorded prompting technique (`ProductionTechniqueStoreV1.requireForCompile`);
    /// nil for legacy projects and for gates that only check the projected directives. It sets the
    /// 3.6.0 layout (A Caption Spine, B labelled blocks, C Master Style Block; nil compiles as B).
    public let technique: ProductionTechniqueV1?
    /// The model's container states the approved camera in every prompt (Veo); see `VideoPromptCameraDutyV1`.
    public let cameraDuty: Bool
    /// The prompt compiles a technique candidate for the director's draft-batch test while the
    /// recorded technique is ASSUMED; such a compile never counts as a production compile.
    public let techniqueCandidate: Bool

    public static let legacy = VideoPromptProjectionV1(
        uncheckedRevision: .legacy, steering: [], technique: nil, cameraDuty: false, techniqueCandidate: false)

    /// The projection of `revision` with nothing steered: the core every compiled prompt states,
    /// plus the camera where the model's container states it in every prompt.
    public static func unsteered(
        _ revision: ProductionKnowledgeRevisionV1,
        cameraDuty: Bool = false
    ) -> VideoPromptProjectionV1 {
        VideoPromptProjectionV1(uncheckedRevision: revision, steering: [], technique: nil,
                                cameraDuty: cameraDuty && revision.appliesEconomyDoctrine, techniqueCandidate: false)
    }

    public init(
        revision: ProductionKnowledgeRevisionV1,
        steering: [PromptSteeringV1] = [],
        technique: ProductionTechniqueV1? = nil,
        cameraDuty: Bool = false,
        techniqueCandidate: Bool = false
    ) throws {
        guard revision.appliesEconomyDoctrine || technique == nil else {
            throw PromptEconomyErrorV1.techniqueWithoutEconomy
        }
        guard revision.appliesEconomyDoctrine || steering.isEmpty else {
            throw PromptEconomyErrorV1.steeringWithoutEconomy
        }
        guard !techniqueCandidate || technique != nil else {
            throw PromptEconomyErrorV1.candidateWithoutTechnique
        }
        self.init(uncheckedRevision: revision, steering: try PromptSteeringV1.canonical(steering),
                  technique: technique, cameraDuty: cameraDuty && revision.appliesEconomyDoctrine,
                  techniqueCandidate: techniqueCandidate)
    }

    private init(uncheckedRevision revision: ProductionKnowledgeRevisionV1,
                 steering: [PromptSteeringV1], technique: ProductionTechniqueV1?,
                 cameraDuty: Bool, techniqueCandidate: Bool) {
        self.revision = revision
        self.steering = steering
        self.technique = technique
        self.cameraDuty = cameraDuty
        self.techniqueCandidate = techniqueCandidate
    }

    public var appliesEconomy: Bool { revision.appliesEconomyDoctrine }

    /// True when the prompt states this axis: always for legacy; otherwise when steered, and the
    /// camera also where the model's container requires its camera line.
    public func projects(_ axis: PromptSteeringAxisV1) -> Bool {
        !appliesEconomy || (axis == .camera && cameraDuty) || steering.contains { $0.axis == axis }
    }

    /// Settings (duration, aspect, mode) belong to the Render Slate from 3.6.0 on, not the prose.
    public var emitsOutputLine: Bool { !appliesEconomy }

    public var steeredAxes: Set<PromptSteeringAxisV1> { Set(steering.map(\.axis)) }
}

/// The dialect duty to state the approved camera (skill rule 4, video-prompting 12g): Veo 3.1 writes
/// its one camera line in every prompt, in every technique. It is a container rule, not a steering
/// reason, and it never invents a camera: a shot without an approved camera is blocked before compile.
public enum VideoPromptCameraDutyV1 {
    public static func requiresCameraLine(modelID: String) -> Bool {
        modelID.lowercased().contains("veo")
    }

    public static func requiresCameraLine(dialect: VideoPromptDialectV1) -> Bool {
        dialect.id.lowercased().hasPrefix("veo")
    }
}
