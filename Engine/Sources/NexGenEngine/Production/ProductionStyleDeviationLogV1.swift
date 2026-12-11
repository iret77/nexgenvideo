import Foundation

/// One failed recipe Verify check the director kept as a deliberate deviation (skill 3.6.0
/// director-recipes: an off-recipe result is flagged and the director decides; the decision is logged).
public struct ProductionStyleDeviationV1: Codable, Sendable, Equatable {
    /// The criterion's audit key (`style.<criterion id>`).
    public let criterionID: String
    public let recipeID: String
    public let sourceClause: String
    public let expected: String
    /// True for an assembly check (`[edit]`), reviewed on the cut, never a reroll gate.
    public let assemblyOnly: Bool
    /// Fingerprint of the reviewed cut, media and style.
    public let reviewFingerprint: String
    /// The director's reason for keeping the deviation.
    public let reason: String
    public let reviewer: String
    public let recordedAt: String

    public init(criterionID: String, recipeID: String, sourceClause: String, expected: String, assemblyOnly: Bool,
                reviewFingerprint: String, reason: String, reviewer: String, recordedAt: String) {
        self.criterionID = criterionID
        self.recipeID = recipeID
        self.sourceClause = sourceClause
        self.expected = expected
        self.assemblyOnly = assemblyOnly
        self.reviewFingerprint = reviewFingerprint
        self.reason = reason
        self.reviewer = reviewer
        self.recordedAt = recordedAt
    }
}

/// Append-only decision log of kept style deviations.
public struct ProductionStyleDeviationLogV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "production-style-deviation-log/v1"
    public static let relativePath = "review/style-deviations.v1.json"

    public let schema: String
    public let entries: [ProductionStyleDeviationV1]
}

public enum ProductionStyleDeviationLogStoreV1 {
    /// The recorded log, or nil when no deviation was ever kept.
    public static func load(dataRoot: URL) throws -> ProductionStyleDeviationLogV1? {
        let target = dataRoot.appendingPathComponent(ProductionStyleDeviationLogV1.relativePath)
        guard FileManager.default.fileExists(atPath: target.path) else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil {
                throw ProjectLocalFileError.symbolicLink(ProductionStyleDeviationLogV1.relativePath)
            }
            return nil
        }
        let url = try ProjectLocalFile.resolve(ProductionStyleDeviationLogV1.relativePath, dataRoot: dataRoot)
        let log = try JSONDecoder().decode(ProductionStyleDeviationLogV1.self, from: Data(contentsOf: url))
        guard log.schema == ProductionStyleDeviationLogV1.schemaVersion else {
            throw GateBlocked("The style deviation log is unreadable.")
        }
        return log
    }

    /// Appends the kept deviations. An entry already logged for the same criterion and reviewed cut
    /// is kept as it was; existing entries are never rewritten or removed.
    @discardableResult
    public static func record(_ deviations: [ProductionStyleDeviationV1], dataRoot: URL) throws -> ProductionStyleDeviationLogV1? {
        func concrete(_ value: String) -> Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for deviation in deviations {
            guard deviation.criterionID.hasPrefix("style."), concrete(deviation.recipeID), concrete(deviation.sourceClause),
                  concrete(deviation.reviewFingerprint), concrete(deviation.reason), concrete(deviation.reviewer) else {
                throw GateBlocked("A kept style deviation needs its criterion, the reviewed cut and the director's reason.")
            }
        }
        let prior = try load(dataRoot: dataRoot)
        var entries = prior?.entries ?? []
        var logged = Set(entries.map { $0.criterionID + "@" + $0.reviewFingerprint })
        for deviation in deviations where logged.insert(deviation.criterionID + "@" + deviation.reviewFingerprint).inserted {
            entries.append(deviation)
        }
        guard entries.count != (prior?.entries.count ?? 0) else { return prior }
        let log = ProductionStyleDeviationLogV1(schema: ProductionStyleDeviationLogV1.schemaVersion, entries: entries)
        let directory = try ProjectLocalFile.ensureDirectory(
            (ProductionStyleDeviationLogV1.relativePath as NSString).deletingLastPathComponent, dataRoot: dataRoot)
        let target = directory.appendingPathComponent(
            (ProductionStyleDeviationLogV1.relativePath as NSString).lastPathComponent, isDirectory: false)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) == nil else {
            throw ProjectLocalFileError.symbolicLink(ProductionStyleDeviationLogV1.relativePath)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(log).write(to: target, options: .atomic)
        return log
    }
}
