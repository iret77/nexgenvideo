import Foundation
import NexGenEngine

/// Host record that an image is the exact crop of one generated output.
struct FrameCropV1: Codable, Sendable, Equatable {
    let source: CanonicalArtifactReferenceV1
    let aspect: String
    let anchor: String
    let output: CanonicalArtifactReferenceV1

    static func path(assetID: String) -> String {
        "frames/crops/" + FileDigest.sha256(of: Data(assetID.utf8)) + ".v1.json"
    }

    static func loadIfPresent(assetID: String, dataRoot: URL) throws -> Self? {
        let path = path(assetID: assetID)
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return nil }
        let value = try PlanningWriterIO.read(Self.self, at: path, dataRoot: dataRoot)
        guard value.output.id == assetID else { throw changedSource() }
        return value
    }

    func requireSource(home: URL) throws {
        do { _ = try ProjectLocalFile.requireHash(source.sha256, at: source.path, dataRoot: home) }
        catch { throw Self.changedSource() }
    }

    static func changedSource() -> GateBlocked {
        GateBlocked("The generated image behind this crop changed or is missing. Crop the current generated image again.")
    }
}
