import Foundation
import NexGenEngine

enum PipelineShotPlanningWriter {
    /// `continuity` holds one row per shot; omitted rows keep those of the current draft.
    static func write(shots proposed: [ShotPlanningDraftV1.ShotIntent], continuity: [ContinuityRowV1]? = nil,
                      scriptNames: [StoryEvidenceV2.Name] = [], contents: [StoryEvidenceV2.Content] = [],
                      origin: PlanningArtifactHeaderV1.Origin, access: PipelinePlanningWriteAccess) throws -> ShotPlanningDraftV1 {
        guard access.phase == "shot_planning" else { throw GateBlocked("Shot planning has a different phase owner.") }
        let root = access.dataRoot
        let storyboard = try PlanningWriterIO.storyboard(dataRoot: root)
        let revision = try PlanningWriterIO.nextRevision(directory: "shot-planning", suffix: ".v1.json", dataRoot: root)
        if origin == .agentProposal || origin == .agentRevision {
            let previous: ShotPlanningDraftV1?
            var isReplaced = false
            if revision > 1 {
                let saved = try PlanningWriterIO.read(ShotPlanningDraftV1.self, at: ShotPlanningDraftV1.currentPath, dataRoot: root)
                // A draft for a revised Storyboard is replaced, so it no longer has to match the current bundle.
                isReplaced = saved.storyboardRevision != storyboard.timing.header.revision
                previous = isReplaced ? saved : try ProductionPlanningStoreV1.readShotPlanning(dataRoot: root, storyboard: storyboard)
            } else { previous = nil }
            for shot in proposed {
                let selected = previous?.shots.first { $0.shotID == shot.shotID }
                let camera = shot.camera, confirmed = selected?.camera
                let keepsCamera = camera.spatialState == confirmed?.spatialState && camera.spatialCameraID == confirmed?.spatialCameraID
                    && camera.spatialDerivation == confirmed?.spatialDerivation && camera.blockingReference == confirmed?.blockingReference
                // Selections made for an earlier Storyboard may no longer verify; they are dropped and chosen again natively.
                let dropsCamera = isReplaced && camera.spatialState == nil && camera.spatialCameraID == nil
                    && camera.spatialDerivation == nil && camera.blockingReference == nil
                guard shot.sourceInputRange == selected?.sourceInputRange || (isReplaced && shot.sourceInputRange == nil),
                      keepsCamera || dropsCamera else {
                    throw GateBlocked("Only native controls can choose or change source timing and verified spatial camera state. "
                        + (isReplaced ? "Preserve the confirmed selections, or omit them if the revised Storyboard made them outdated; the user then selects them again."
                            : "Preserve the current confirmed selections."))
                }
            }
        }
        let previousRows = revision == 1 ? nil : try PipelineContinuityStore.shotRows(
            PlanningWriterIO.read(ShotPlanningDraftV1.self, at: ShotPlanningDraftV1.currentPath, dataRoot: root), dataRoot: root)
        let ledger: (rows: [ContinuityRowV1], file: (path: String, bytes: Data), reference: CanonicalArtifactReferenceV1)
        do {
            ledger = try PipelineContinuityStore.ledgerFile(.shotPlanning, supplied: continuity, previous: previousRows,
                targetIDs: proposed.map(\.shotID), projectID: storyboard.storyboard.header.projectID, revision: revision)
        } catch let rejected as PlanningProposalRejected {
            let received = ShotPlanningDraftV1(header: .init(projectID: storyboard.storyboard.header.projectID, revision: revision, origin: origin,
                inputs: (try? currentInputs(shots: proposed, storyboard: storyboard, dataRoot: root)) ?? storyboard.references),
                storyboardRevision: storyboard.storyboard.header.revision, shots: proposed)
            throw PlanningProposalRejected(artifact: rejected.artifact,
                problems: ShotPlanningValidatorV1.violations(received, timing: storyboard.timing).map(\.detail) + rejected.problems)
        }
        let surfaced = PipelineContinuityStore.surfacingObligations(proposed, rows: ledger.rows)
        let shown = ledger.rows.flatMap { $0.shows + $0.ends }, inStoryboard = try StoryContext.boardItems(storyboard, dataRoot: root)
        let items = shown + inStoryboard
        let elements = shown.map { StoryElement($0) } + surfaced.flatMap(\.obligations).compactMap { StoryElement($0, items: items) }
        let script = StoryScript(try PlanningWriterIO.script(dataRoot: root))
        var evidence = try StoryEvidenceStore.load(projectID: storyboard.storyboard.header.projectID, dataRoot: root)
        let readable = (try? ProductionReferenceNames.bible(dataRoot: root)) ?? .init()
        try evidence.add(scriptNames, script: script)
        try evidence.settle(contents, elements: elements, readable: readable, script: script)
        if evidence.contents.contains(where: { $0.source != .user }) { evidence.assign(try StoryUserTexts.load(dataRoot: root, chats: []), elements: elements) }
        let shots = evidence.stating(surfaced, items: items)
        let inputs = try currentInputs(shots: shots, storyboard: storyboard, dataRoot: root) + [ledger.reference]
        let draft = ShotPlanningDraftV1(header: .init(projectID: storyboard.storyboard.header.projectID,
            revision: revision, origin: origin, inputs: inputs),
            storyboardRevision: storyboard.storyboard.header.revision, shots: shots)
        try PlanningProposalRejected.require("Shot Planning", ShotPlanningValidatorV1.violations(draft, timing: storyboard.timing).map(\.detail))
        for shot in shots {
            for source in [shot.source, shot.camera.sceneReference, shot.camera.spatialState].compactMap({ $0 }) {
                _ = try ProjectLocalFile.requireHash(source.sha256, at: source.path, dataRoot: root)
            }
        }
        let bytes = try PlanningWriterIO.json(draft)
        evidence.check(.shotPlanning, elements: elements, script: script, storyboard: Set(inStoryboard.map { StoryElement($0).key }),
            sha256: FileDigest.sha256(of: bytes), readable: readable)
        let evidenceFile = try StoryEvidenceStore.file(evidence)
        let files = [(path: ShotPlanningDraftV1.versionPath(revision), bytes: bytes), (path: ShotPlanningDraftV1.currentPath, bytes: bytes),
            ledger.file, evidenceFile]
        try access.publish(files) {
            let saved = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: root, storyboard: storyboard)
            try requireSpatialInputs(saved, dataRoot: root)
        }
        return draft
    }

    static func requireSpatialInputs(_ draft: ShotPlanningDraftV1, dataRoot: URL) throws {
        for shot in draft.shots {
            if let blocking = shot.camera.blockingReference {
                let refs = try PipelineNativeBlockoutStore.references(blocking, shot: shot, dataRoot: dataRoot)
                guard refs.allSatisfy({ ref in draft.header.inputs.contains { $0.path == ref.path && $0.sha256 == ref.sha256 } }) else {
                    throw GateBlocked("Shot Planning does not bind its complete native blockout evidence.")
                }
            }
            guard let state = shot.camera.spatialState else { continue }
            guard let cameraID = shot.camera.spatialCameraID, let scene = shot.camera.sceneReference else {
                throw GateBlocked("A spatial shot needs its verified scene, camera and frame state.")
            }
            _ = try PipelineSpatialDerivationWriter.requirePlanningState(reference: state, cameraID: cameraID,
                sceneReference: scene, shotID: shot.shotID, dataRoot: dataRoot)
            var refs = try PipelineSpatialDerivationWriter.planningStateReferences(reference: state, cameraID: cameraID,
                sceneReference: scene, shotID: shot.shotID, dataRoot: dataRoot)
            if let derivation = shot.camera.spatialDerivation {
                refs += [derivation] + (try PipelineSpatialDerivationWriter.planningDerivationReferences(reference: derivation,
                    stateReference: state, cameraID: cameraID, sceneReference: scene, shotID: shot.shotID, dataRoot: dataRoot))
            }
            guard ([scene, state] + refs).allSatisfy({ reference in
                draft.header.inputs.contains(where: { $0.path == reference.path && $0.sha256 == reference.sha256 })
            }) else {
                throw GateBlocked("Shot planning does not bind the complete verified spatial source and camera state.")
            }
        }
    }

    static func currentInputs(shots: [ShotPlanningDraftV1.ShotIntent], storyboard: StoryboardBundleSnapshot,
                                      dataRoot: URL) throws -> [CanonicalArtifactReferenceV1] {
        var refs = storyboard.references
        for shot in shots {
            refs += [shot.source, shot.camera.sceneReference, shot.camera.spatialState, shot.camera.spatialDerivation, shot.camera.blockingReference].compactMap { $0 }
            if let blocking = shot.camera.blockingReference {
                refs += try PipelineNativeBlockoutStore.references(blocking, shot: shot, dataRoot: dataRoot)
            }
            if let state = shot.camera.spatialState {
                guard let cameraID = shot.camera.spatialCameraID, let scene = shot.camera.sceneReference else {
                    throw GateBlocked("A spatial shot needs its verified scene, camera and frame state.")
                }
                _ = try PipelineSpatialDerivationWriter.requirePlanningState(reference: state, cameraID: cameraID,
                    sceneReference: scene, shotID: shot.shotID, dataRoot: dataRoot)
                refs += try PipelineSpatialDerivationWriter.planningStateReferences(reference: state, cameraID: cameraID,
                    sceneReference: scene, shotID: shot.shotID, dataRoot: dataRoot)
                if let derivation = shot.camera.spatialDerivation {
                    refs += try PipelineSpatialDerivationWriter.planningDerivationReferences(reference: derivation,
                        stateReference: state, cameraID: cameraID, sceneReference: scene, shotID: shot.shotID, dataRoot: dataRoot)
                }
            }
        }
        var result: [CanonicalArtifactReferenceV1] = []
        for ref in refs {
            if let existing = result.first(where: { $0.path == ref.path }) {
                guard existing.sha256 == ref.sha256 else { throw GateBlocked("Shot planning has conflicting source bytes.") }
                continue
            }
            result.append(ref)
        }
        return result
    }

}
