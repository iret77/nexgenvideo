import Foundation

/// Port of `sanity/models.py::Level`.
public enum Level: String, Codable, Sendable, Equatable {
    case info
    case warn
    case error
}

/// One sanity-check result. Port of `sanity/models.py::Finding`.
public struct Finding: Codable, Sendable, Equatable {
    public var level: Level
    public var code: String
    public var shotId: String?
    public var relatedShotIds: [String]
    public var message: String

    public init(level: Level, code: String, shotId: String? = nil, relatedShotIds: [String] = [], message: String) {
        self.level = level
        self.code = code
        self.shotId = shotId
        self.relatedShotIds = relatedShotIds
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case level
        case code
        case shotId = "shot_id"
        case relatedShotIds = "related_shot_ids"
        case message
    }
}

/// The aggregate result of an audit run. Port of `sanity/models.py::SanityReport`.
public struct SanityReport: Codable, Sendable, Equatable {
    public var project: String
    public var findings: [Finding]

    public init(project: String, findings: [Finding] = []) {
        self.project = project
        self.findings = findings
    }

    /// Port of `SanityReport.errors`.
    public var errors: [Finding] { findings.filter { $0.level == .error } }

    /// Port of `SanityReport.warnings`.
    public var warnings: [Finding] { findings.filter { $0.level == .warn } }

    /// Port of `SanityReport.is_clean`.
    public var isClean: Bool { errors.isEmpty }
}

public struct SanityArtifact: Codable, Sendable, Equatable {
    public let schema: String
    public let project: String
    public let generated: String
    public let inputFingerprint: String
    public let findings: [Finding]

    private enum CodingKeys: String, CodingKey {
        case schema
        case project
        case generated
        case inputFingerprint = "input_fingerprint"
        case findings
    }

    public init(
        report: SanityReport,
        inputFingerprint: String,
        generated: String = currentTimestamp()
    ) {
        schema = "sanity/v1"
        project = report.project
        self.generated = generated
        self.inputFingerprint = inputFingerprint
        findings = report.findings
    }

    public var errors: [Finding] { findings.filter { $0.level == .error } }
}

public enum SanityArtifactStore {
    public static func load(dataRoot: URL) throws -> SanityArtifact {
        try JSONArtifactStore(dataRoot: dataRoot).load(
            SanityArtifact.self,
            at: PipelineLayout.sanityReportFile
        )
    }
}
