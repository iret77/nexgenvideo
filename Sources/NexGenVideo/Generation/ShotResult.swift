import Foundation
import NexGenEngine

/// The place in the film a generated item was made for, under the plan it was compiled from.
struct ShotResult: Hashable, Sendable {
    let shotID: String
    let type: ClipType
    /// Production frames only: "start" or "end".
    let frameRole: String?
    let planFingerprint: String?
}

extension ShotResult {
    init?(_ input: GenerationInput?, type: ClipType) {
        guard let id = input?.productionRouting?.shotID ?? input?.promptShotId, !id.isEmpty, id != "none" else { return nil }
        self.init(shotID: id, type: type, frameRole: input?.frameRole, planFingerprint: input?.promptShotFingerprint)
    }
}

/// The current production plan, read once for every place it is asked about.
struct ShotPlan: Sendable {
    let projection: ProductionPlanProjectionV1
    let fingerprint: String
    let dataRoot: URL

    init?(dataRoot: URL) {
        guard let projection = try? ProductionPlanPresentation.projectionIfPresent(dataRoot: dataRoot),
              let bytes = try? PlanningWriterIO.json(projection) else { return nil }
        self.projection = projection
        self.dataRoot = dataRoot
        fingerprint = FileDigest.sha256(of: bytes)
    }

    /// The same place in this plan; nil when the plan does not need it or a current result already fills it.
    func missing(_ lost: ShotResult, available: Set<ShotResult>) -> ShotResult? {
        let place = ShotResult(shotID: lost.shotID, type: lost.type, frameRole: lost.frameRole, planFingerprint: fingerprint)
        guard let shot = projection.shots.first(where: { $0.id == place.shotID }), !available.contains(place) else { return nil }
        switch place.type {
        case .image:
            guard let role = place.frameRole, projection.requiredFrameRoles(for: shot.id).contains(role) else { return nil }
            let recorded = try? PipelineProductionFramesWriter.recordedFrame(shotID: shot.id, role: role,
                projection: projection, dataRoot: dataRoot)
            return recorded == nil ? place : nil
        case .video:
            guard ShotDeliveryModeResolverV1.resolve(shot) == .providerVideo else { return nil }
            if case .delivered = PipelineProductionRenderWriter.delivery(of: shot, dataRoot: dataRoot) { return nil }
            return place
        default: return nil
        }
    }
}

extension EditorViewModel {
    /// Finished items whose file the project can still use.
    var availableMedia: [MediaAsset] {
        mediaAssets.filter { $0.generationStatus == .none && !isMediaOffline($0.id) }
    }

    func availableShotResults(without asset: MediaAsset? = nil) -> Set<ShotResult> {
        Set(availableMedia.filter { $0.id != asset?.id }.compactMap { ShotResult($0.generationInput, type: $0.type) })
    }
}
