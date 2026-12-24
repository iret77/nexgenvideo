import Foundation
import NexGenEngine

enum PipelineAssetSourceKind: String, Codable, Sendable {
    case identityLookReference = "identity_look_reference"
}

struct PipelineAssetSourceRecord: Codable, Sendable, Equatable {
    let path: String
    let sha256: String
    let sourceKind: PipelineAssetSourceKind
    let sourcePath: String
    let sourceConfirmationID: String
    let role: ConfirmedIdentityAssetRoleV1
    let identityName: String
    let identitySlug: String
    let recordedAt: String

    private enum CodingKeys: String, CodingKey {
        case path
        case sha256
        case sourceKind = "source_kind"
        case sourcePath = "source_path"
        case sourceConfirmationID = "source_confirmation_id"
        case role
        case identityName = "identity_name"
        case identitySlug = "identity_slug"
        case recordedAt = "recorded_at"
    }
}

// The engine's PipelineAssetProof layout crosses the pack boundary, so host-only source kinds live beside it in the same file.
struct PipelineAssetProofDocument: Codable {
    var proof: PipelineAssetProof
    var sourceRecords: [String: PipelineAssetSourceRecord]

    private enum CodingKeys: String, CodingKey {
        case sourceRecords = "source_records"
    }

    init(proof: PipelineAssetProof, sourceRecords: [String: PipelineAssetSourceRecord] = [:]) {
        self.proof = proof
        self.sourceRecords = sourceRecords
    }

    init(from decoder: any Decoder) throws {
        proof = try PipelineAssetProof(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceRecords = try container.decodeIfPresent(
            [String: PipelineAssetSourceRecord].self,
            forKey: .sourceRecords
        ) ?? [:]
    }

    func encode(to encoder: any Encoder) throws {
        try proof.encode(to: encoder)
        guard !sourceRecords.isEmpty else { return }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceRecords, forKey: .sourceRecords)
    }

    static func load(dataRoot: URL, scope: String) throws -> Self {
        let relative = PipelineLayout.assetProofFile(scope: scope)
        guard FileManager.default.fileExists(
            atPath: PipelineLayout.url(relative, in: dataRoot).path
        ) else {
            return Self(proof: try loadPipelineAssetProof(dataRoot: dataRoot, scope: scope))
        }
        return try JSONArtifactStore(dataRoot: dataRoot).load(Self.self, at: relative)
    }

    func save(dataRoot: URL) throws {
        try JSONArtifactStore(dataRoot: dataRoot).save(
            self,
            to: PipelineLayout.assetProofFile(scope: proof.scope)
        )
    }
}
