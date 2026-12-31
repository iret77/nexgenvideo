import Foundation

/// The Shot List for display: a missing or changed file marks the shots it belongs to instead of hiding the plan.
/// Writers, gates and renders keep the strict reads.
public struct ProductionPlanDisplayReadV1: Sendable, Equatable {
    public enum Damage: String, Sendable, CaseIterable {
        case footage, cameraReference, sketch, plannedInputs
    }

    public let projection: ProductionPlanProjectionV1
    public let draft: ShotPlanningDraftV1
    /// By shot; empty when every file matches.
    public let damage: [String: Set<Damage>]

    /// Throws when a file is missing or changed that belongs to no single shot.
    public static func read(dataRoot: URL, storyboard: StoryboardBundleSnapshot) throws -> Self {
        let projection = try ProductionPlanningLineageV2.storedProjection(dataRoot: dataRoot)
        try ProductionPlanProjectionValidatorV1.validate(projection)
        try PlanningValidation.require(try ProductionPlanningLineageV2.latestProjectionRevision(dataRoot: dataRoot)
            == projection.header.revision, "productionPlan.latestRevision")
        let draft = try ProductionPlanningStoreV1.storedShotPlanning(dataRoot: dataRoot, storyboard: storyboard)
        try ProductionPlanProjectionValidatorV1.validate(projection, storyboard: storyboard, draft: draft)
        let owners = Self.owners(projection: projection, draft: draft, timing: storyboard.timing, dataRoot: dataRoot)
        var damage: [String: Set<Damage>] = [:]
        for shot in storyboard.timing.shots where shot.moments.contains(where: { storyboard.sketchProblems[$0.id] != nil }) {
            damage[shot.id, default: []].insert(.sketch)
        }
        var checked = Set<CanonicalArtifactReferenceV1>()
        var references: [CanonicalArtifactReferenceV1] = projection.header.inputs
        references += draft.header.inputs
        references += projection.sourceBindings
        references += [projection.draftReference, projection.storyboardReference, projection.executionPlan.creativeContext]
        for value in projection.executionPlan.extensionReferences {
            references.append(.init(id: value.id, role: "extension", path: value.path, sha256: value.sha256))
        }
        for shot in draft.shots {
            references += [shot.source, shot.camera.sceneReference, shot.camera.spatialState, shot.camera.spatialDerivation].compactMap { $0 }
        }
        for reference in references where checked.insert(reference).inserted {
            do { _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot) }
            catch {
                guard let found = owners[reference.path] else { throw error }
                for owner in found { damage[owner.shotID, default: []].insert(owner.damage) }
            }
        }
        let planPath = ShotPlanningPromotionV1.executionPlanPath(revision: projection.header.revision)
        guard try JSONDecoder().decode(ExecutionPlanV1.self, from: Data(contentsOf: ProjectLocalFile.resolve(planPath,
            dataRoot: dataRoot))) == projection.executionPlan else { throw ProductionPlanningError.stale(planPath) }
        return .init(projection: projection, draft: draft, damage: damage)
    }

    private struct Owner {
        let shotID: String
        let damage: Damage
    }

    /// The files that belong to single shots.
    private static func owners(projection: ProductionPlanProjectionV1, draft: ShotPlanningDraftV1, timing: StoryboardTimingV1,
                               dataRoot: URL) -> [String: [Owner]] {
        var result: [String: [Owner]] = [:]
        func own(_ paths: [String?], _ shotID: String, _ damage: Damage) {
            for path in paths.compactMap({ $0 }) { result[path, default: []].append(.init(shotID: shotID, damage: damage)) }
        }
        let revision = projection.header.revision
        for shot in projection.shots {
            own([projection.source(for: shot.id)?.path], shot.id, .footage)
            own([ShotPlanningPromotionV1.routePath(shotID: shot.id, revision: revision),
                 ShotPlanningPromotionV1.inputTemplatePath(shotID: shot.id, revision: revision),
                 ShotPlanningPromotionV1.demandPath(shotID: shot.id, revision: revision)], shot.id, .plannedInputs)
        }
        for shot in draft.shots {
            own([shot.source?.path], shot.shotID, .footage)
            own([shot.camera.sceneReference?.path, shot.camera.spatialState?.path, shot.camera.spatialDerivation?.path],
                shot.shotID, .cameraReference)
        }
        for shot in timing.shots {
            for asset in shot.moments.compactMap(\.asset) {
                own([asset.image.path, asset.proof.path], shot.id, .sketch)
                guard let url = try? ProjectLocalFile.resolve(asset.proof.path, dataRoot: dataRoot), let bytes = try? Data(contentsOf: url),
                      let proof = try? JSONDecoder().decode(StoryboardSketchProofV1.self, from: bytes) else { continue }
                own(proof.sourceReferences.map(\.path), shot.id, .sketch)
            }
        }
        return result
    }
}
