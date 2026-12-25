import Foundation

public struct FrameReferenceUsageV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "frame-reference-usage/v1"

    public let schema: String
    public let shotID: String
    public let role: String
    public let outputPath: String
    public let outputSHA256: String
    public let modelID: String
    public let generationPackageID: String
    public let plan: FrameReferencePlanV1

    public init(
        shotID: String,
        role: String,
        outputPath: String,
        outputSHA256: String,
        modelID: String,
        generationPackageID: String,
        plan: FrameReferencePlanV1
    ) {
        schema = Self.schemaVersion
        self.shotID = shotID
        self.role = role
        self.outputPath = outputPath
        self.outputSHA256 = outputSHA256
        self.modelID = modelID
        self.generationPackageID = generationPackageID
        self.plan = plan
    }
}

public enum FrameReferenceUsageStoreV1 {
    public static func path(shotID: String, role: String) -> String {
        "frames/reference-usage/\(shotID)-\(role).v1.json"
    }

    public static func encode(_ usage: FrameReferenceUsageV1) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(usage)
    }

    public static func load(
        shotID: String,
        role: String,
        dataRoot: URL
    ) throws -> FrameReferenceUsageV1 {
        let relativePath = path(shotID: shotID, role: role)
        let url = try ProjectLocalFile.resolve(relativePath, dataRoot: dataRoot)
        let data = try Data(contentsOf: url)
        let usage = try JSONDecoder().decode(FrameReferenceUsageV1.self, from: data)
        guard try encode(usage) == data else {
            throw GateBlocked("The frame reference proof is not canonical.")
        }
        return usage
    }
}
