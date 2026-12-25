import Foundation
import NexGenEngine

enum PipelineProductionCoreInputs {
    enum CoreInputJob {
        case firstFrame
        case lastFrame
        case predecessorLastFrame
        case sourceVideo
        case audioTiming

        var semanticJobID: String {
            switch self {
            case .firstFrame: CoreReferenceSemanticJobIDV1.firstFrame
            case .lastFrame: CoreReferenceSemanticJobIDV1.lastFrame
            case .predecessorLastFrame: CoreReferenceSemanticJobIDV1.predecessorLastFrame
            case .sourceVideo: CoreReferenceSemanticJobIDV1.sourceVideo
            case .audioTiming: CoreReferenceSemanticJobIDV1.audioTiming
            }
        }

        var inputSlotID: String {
            switch self {
            case .firstFrame, .predecessorLastFrame: CoreReferenceInputSlotIDV1.firstFrame
            case .lastFrame: CoreReferenceInputSlotIDV1.lastFrame
            case .sourceVideo: CoreReferenceInputSlotIDV1.sourceVideo
            case .audioTiming: CoreReferenceInputSlotIDV1.audioTiming
            }
        }

        var modality: AssetPhysicalModalityV1 {
            switch self {
            case .firstFrame, .lastFrame, .predecessorLastFrame: .image
            case .sourceVideo: .video
            case .audioTiming: .audio
            }
        }

        func demandID(shotID: String) -> String {
            switch self {
            case .firstFrame: "core-first-frame-\(shotID)"
            case .lastFrame: "core-last-frame-\(shotID)"
            case .predecessorLastFrame: "core-predecessor-last-frame-\(shotID)"
            case .sourceVideo: "core-source-video-\(shotID)"
            case .audioTiming: "core-audio-timing-\(shotID)"
            }
        }
    }

    static func coreDemand(
        _ job: CoreInputJob,
        shotID: String,
        assetID: String,
        modeID: String,
        durationSeconds: Double? = nil,
        expectedSourceShotID: String? = nil
    ) -> ReferenceDemandV1 {
        ReferenceDemandV1(
            id: job.demandID(shotID: shotID),
            assetID: assetID,
            modality: job.modality,
            semanticJobID: job.semanticJobID,
            isRequired: true,
            priority: 0,
            inputSlotID: job.inputSlotID,
            modeID: modeID,
            durationSeconds: durationSeconds,
            expectedSourceShotID: expectedSourceShotID
        )
    }

    static func upsertingAsset(
        path: String,
        modality: AssetPhysicalModalityV1,
        semanticJobID: String,
        provenance: AssetProvenanceV1,
        durationSeconds: Double? = nil,
        assetsByPath: inout [String: AssetGraphNodeV1],
        dataRoot: URL
    ) throws -> AssetGraphNodeV1 {
        let url = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
        let canonicalPath = try canonicalRelativePath(url, dataRoot: dataRoot)
        let sha256 = try FileDigest.sha256(of: url)
        if let existing = assetsByPath[canonicalPath] {
            guard existing.modality == modality,
                  existing.sha256 == sha256,
                  existing.approval == .approved,
                  existing.provenance.kindID == provenance.kindID,
                  existing.provenance.sourceShotID == provenance.sourceShotID,
                  existing.provenance.sourceRoleID == provenance.sourceRoleID,
                  existing.durationSeconds == durationSeconds else {
                throw GateBlocked("Asset \(canonicalPath) conflicts with the published AssetGraph.")
            }
            let refreshedProvenance = existing.provenance != provenance
            let updated = try AssetGraphContentAddressV1.reidentified(AssetGraphNodeV1(
                id: "pending",
                version: existing.version + (refreshedProvenance ? 1 : 0),
                path: existing.path,
                sha256: existing.sha256,
                modality: existing.modality,
                entityID: existing.entityID,
                canonIDs: existing.canonIDs,
                stateID: existing.stateID,
                viewID: existing.viewID,
                approval: existing.approval,
                provenance: provenance,
                allowedUseIDs: Set(existing.allowedUseIDs + [semanticJobID]).sorted(),
                durationSeconds: durationSeconds
            ))
            assetsByPath[canonicalPath] = updated
            return updated
        }
        let node = try AssetGraphContentAddressV1.reidentified(AssetGraphNodeV1(
            id: "pending",
            version: 1,
            path: canonicalPath,
            sha256: sha256,
            modality: modality,
            approval: .approved,
            provenance: provenance,
            allowedUseIDs: [semanticJobID],
            durationSeconds: durationSeconds
        ))
        assetsByPath[canonicalPath] = node
        return node
    }

    private static func canonicalRelativePath(_ url: URL, dataRoot: URL) throws -> String {
        let file = url.standardizedFileURL
        let data = dataRoot.standardizedFileURL
        if file.path.hasPrefix(data.path + "/") {
            return String(file.path.dropFirst(data.path.count + 1))
        }
        let project = FrameInventory.projectHome(of: dataRoot).standardizedFileURL
        guard file.path.hasPrefix(project.path + "/") else {
            throw GateBlocked("\(url.path) is outside the project or crosses a symlink.")
        }
        return String(file.path.dropFirst(project.path.count + 1))
    }
}
