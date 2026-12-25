import Foundation

public struct ProductionProfileID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        rawValue = value
    }

    public static let generativeFilm: Self = "generative_film"
    public static let narrativeStorytelling: Self = "narrative_storytelling"
}

public enum ProductionProfileActivation: Sendable, Equatable {
    case always
    case metadataValue(key: String, allowedValues: Set<String>)

    public func matches(_ metadata: [String: String]) -> Bool {
        switch self {
        case .always:
            return true
        case .metadataValue(let key, let allowedValues):
            guard let value = metadata[key]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
                !value.isEmpty else { return false }
            return allowedValues.contains(value)
        }
    }

}

public struct ProductionProfile: Sendable, Equatable {
    public let id: ProductionProfileID
    public let activation: ProductionProfileActivation

    public init(id: ProductionProfileID, activation: ProductionProfileActivation) {
        self.id = id
        self.activation = activation
    }
}

public enum StandardProductionProfiles {
    public static let generativeFilm = ProductionProfile(
        id: .generativeFilm,
        activation: .always
    )

    public static let narrativeStorytelling = ProductionProfile(
        id: .narrativeStorytelling,
        activation: .metadataValue(
            key: "concept_type",
            allowedValues: ["narrative", "hybrid"]
        )
    )
}

public enum ProductionDiscipline {
    @available(*, deprecated, message: "Resolve visible-character capacity from the selected route")
    public static let maximumGeneratedVisibleCharacters = 2
    @available(*, deprecated, message: "Resolve duration capacity from the selected route")
    public static let normalGeneratedShotMaximumDuration = 12.0

    public static func requiresProductionPlan(_ shot: Shot) -> Bool {
        shot.sourceMode != .imported
    }

    public static func visibleCharacterCount(
        _ shot: Shot,
        bible: Bible?
    ) -> Int {
        let ensembleCounts = Dictionary(
            uniqueKeysWithValues: (bible?.ensembles ?? []).map {
                ($0.id, $0.memberCount)
            }
        )
        return shot.characterRefs.reduce(into: 0) { count, reference in
            count += ensembleCounts[reference] ?? 1
        }
    }

    @available(*, deprecated, message: "Revalidate ProductionRequirementV1 against a selected route")
    public static func hasTooManyVisibleCharacters(
        _ shot: Shot,
        bible: Bible? = nil
    ) -> Bool {
        hasTooManyVisibleCharacters(shot, bible: bible, route: nil)
    }

    public static func hasTooManyVisibleCharacters(
        _ shot: Shot,
        bible: Bible?,
        route: ProductionRouteDisciplineV1?
    ) -> Bool {
        guard let maximum = route?.maximumVisibleCharacters else { return false }
        return shot.sourceMode == .generated
            && visibleCharacterCount(shot, bible: bible)
                > maximum
    }

    @available(*, deprecated, message: "Revalidate ProductionRequirementV1 against a selected route")
    public static func hasUndeclaredLongTake(_ shot: Shot) -> Bool {
        hasUndeclaredLongTake(shot, route: nil)
    }

    public static func hasUndeclaredLongTake(
        _ shot: Shot,
        route: ProductionRouteDisciplineV1?
    ) -> Bool {
        guard let maximum = route?.maximumDurationSeconds else { return false }
        guard shot.sourceMode == .generated,
              shot.durationS > maximum,
              let plan = shot.productionPlan else { return false }
        return !plan.risks.contains(.longTake)
    }

    public static func exceedsReferenceCapacity(
        _ shot: Shot,
        route: ProductionRouteDisciplineV1? = nil
    ) -> Bool {
        guard let maximum = route?.maximumReferences else { return false }
        return shot.sourceMode != .imported
            && shot.referenceImageRefs.count > maximum
    }

    public static func hasUnanchoredCharacterBlocking(_ shot: Shot) -> Bool {
        let plan = shot.productionPlan
        return shot.sourceMode == .generated
            && shot.characterBlocking.contains {
                !hasValidSetAnchor(
                    plan?.setAnchor(for: $0.characterRef),
                    relationToSet: $0.relationToSet,
                    declaredAnchors: shot.visibleZones + shot.propRefs
                )
            }
    }

    public static func hasUnanchoredCharacterBlocking(_ step: Step) -> Bool {
        step.sourceMode == .generated
            && step.characterBlocking.contains {
                !hasValidSetAnchor(
                    $0["set_anchor"],
                    relationToSet: $0["relation_to_set"],
                    declaredAnchors: step.visibleZones + step.propRequest
                )
            }
    }

    private static func hasValidSetAnchor(
        _ setAnchor: String?,
        relationToSet: String?,
        declaredAnchors: [String]
    ) -> Bool {
        guard let setAnchor,
              !setAnchor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isDirectionOnlyAnchor(setAnchor),
              let relationToSet,
              !relationToSet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let normalized = normalizeAnchor(setAnchor)
        return declaredAnchors.contains {
            normalizeAnchor($0) == normalized
        }
    }

    private static let directionOnlyAnchorTokens: Set<String> = [
        "the", "of", "screen", "camera", "frame", "image", "shot", "stage",
        "upper", "lower", "top", "bottom", "left", "right", "center", "centre",
        "middle", "foreground", "background", "front", "back", "near", "far",
        "edge", "side", "third", "corner", "area", "region", "zone", "quadrant",
        "portion", "plane",
    ]

    private static func isDirectionOnlyAnchor(_ value: String) -> Bool {
        let tokens = normalizeAnchor(value).split(separator: " ").map(String.init)
        return !tokens.isEmpty && tokens.allSatisfy(directionOnlyAnchorTokens.contains)
    }

    private static func normalizeAnchor(_ value: String) -> String {
        value.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
