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
