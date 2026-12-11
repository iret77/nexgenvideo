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

    public init(axis: PromptSteeringAxisV1, reason: PromptSteeringReasonV1, basis: String) {
        self.axis = axis
        self.reason = reason
        self.basis = basis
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
        }
        return steering.sorted { $0.axis < $1.axis }
    }
}

public enum PromptEconomyErrorV1: Error, Sendable, Equatable, LocalizedError {
    case duplicateAxis(String)
    case missingBasis(String)
    case steeringWithoutEconomy
    case techniqueWithoutEconomy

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
    /// nil for legacy projects and for gates that only check the projected directives. The compiled
    /// layout does not vary by technique; the technique reaches the compile token through its fingerprint.
    public let technique: ProductionTechniqueV1?

    public static let legacy = VideoPromptProjectionV1(uncheckedRevision: .legacy, steering: [], technique: nil)

    /// The projection of `revision` with nothing steered: the core every compiled prompt states.
    public static func unsteered(_ revision: ProductionKnowledgeRevisionV1) -> VideoPromptProjectionV1 {
        VideoPromptProjectionV1(uncheckedRevision: revision, steering: [], technique: nil)
    }

    public init(
        revision: ProductionKnowledgeRevisionV1,
        steering: [PromptSteeringV1] = [],
        technique: ProductionTechniqueV1? = nil
    ) throws {
        guard revision.appliesEconomyDoctrine || technique == nil else {
            throw PromptEconomyErrorV1.techniqueWithoutEconomy
        }
        guard revision.appliesEconomyDoctrine || steering.isEmpty else {
            throw PromptEconomyErrorV1.steeringWithoutEconomy
        }
        self.init(uncheckedRevision: revision, steering: try PromptSteeringV1.canonical(steering),
                  technique: technique)
    }

    private init(uncheckedRevision revision: ProductionKnowledgeRevisionV1,
                 steering: [PromptSteeringV1], technique: ProductionTechniqueV1?) {
        self.revision = revision
        self.steering = steering
        self.technique = technique
    }

    public var appliesEconomy: Bool { revision.appliesEconomyDoctrine }

    /// True when the prompt states this axis: always for legacy, otherwise only when steered.
    public func projects(_ axis: PromptSteeringAxisV1) -> Bool {
        !appliesEconomy || steering.contains { $0.axis == axis }
    }

    /// Settings (duration, aspect, mode) belong to the Render Slate from 3.6.0 on, not the prose.
    public var emitsOutputLine: Bool { !appliesEconomy }

    public var steeredAxes: Set<PromptSteeringAxisV1> { Set(steering.map(\.axis)) }
}
