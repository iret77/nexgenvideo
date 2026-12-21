import Foundation
import NexGenEngine

enum FrameAuditExpectations {
    /// `image` is the audited candidate's file; without it the current frame is meant.
    static func productionExpected(shotID: String, role: String, image: URL? = nil, dataRoot: URL) throws -> [String: String]? {
        let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: FrameInventory.projectHome(of: dataRoot))
        guard try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaration.binding,
            expectedProductionContract: declaration.productionContract)?.isProductionV2 == true else { return nil }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        guard let shot = projection.shots.first(where: { $0.id == shotID }), projection.requiredFrameRoles(for: shotID).contains(role) else {
            throw ToolError("This production shot has no audited image at the requested boundary.")
        }
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        guard let intent = draft.shots.first(where: { $0.shotID == shotID }) else {
            throw ToolError("The current production shot intent is missing.")
        }
        let brief = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
        let expected = try makeProduction(shot: shot, intent: intent, role: role, allowTextOverlays: brief.allowTextOverlays,
            endBoundary: projection.endFrameBoundaries[shotID])
        guard try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine else { return expected }
        let further = try evidence(shot: shot, role: role, picture: expected["visible_zones"] ?? "", projection: projection,
                                   image: image, dataRoot: dataRoot)
        return expected.merging(further) { _, further in further }
    }

    static func makeProduction(shot: ExecutionShotV1, intent: ShotPlanningDraftV1.ShotIntent, role: String,
                               allowTextOverlays: Bool, endBoundary: ProductionFrameBoundaryV1?) throws -> [String: String] {
        guard ["start", "end"].contains(role), intent.shotID == shot.id else { throw ToolError("The production frame boundary changed.") }
        let state = role == "end" ? shot.endState : shot.startState
        let endCamera = shot.camera.endpoint
            ?? (shot.camera.movementID == CameraMovement.static.rawValue ? shot.camera.placement : nil)
        let camera = role == "end" ? endCamera : shot.camera.placement
        let entities = shot.blocking.map(\.entityID).joined(separator: ", ")
        var expected = ["character_count": shot.generationRequirement.map { String($0.visibleEntityCount) } ?? "No extra visible subjects beyond the approved blocking: " + entities,
            "framing": intent.camera.framing.scale, "camera_angle": camera ?? intent.camera.framing.cameraView,
            "camera_height": "Use the approved camera placement: " + (camera ?? intent.camera.framing.cameraView),
            "character_position": shot.blocking.map { $0.entityID + ": " + $0.relation }.joined(separator: "; ") + "; boundary: " + state.summary,
            "gaze": "Match the declared boundary state and blocking: " + state.summary,
            "forbidden_elements": (allowTextOverlays ? "" : "No text overlays or title cards. ") + "No undeclared visible subjects beyond: " + entities,
            "visible_zones": intent.camera.framing.composition,
            "anchor_at_t0": "Exact " + role + " state: " + PipelineProductionFramesWriter.boundaryIntent(shot: shot, role: role, endBoundary: endBoundary),
            "proportion_anchor_match": "Match the exact approved planning references and scene geometry; no invented scale."]
        if role == "end" {
            guard let endBoundary else { throw ToolError("Declare the exact end frame before auditing it.") }
            try endBoundary.validate(movingCamera: shot.camera.movementID != CameraMovement.static.rawValue)
            expected["character_count"] = String(endBoundary.characterCount)
            expected["character_position"] = endBoundary.characterPositions
            expected["gaze"] = endBoundary.gaze
            expected["visible_zones"] = endBoundary.visibleZones.joined(separator: ", ")
            expected["framing"] = endBoundary.framing ?? intent.camera.framing.scale
            expected["camera_angle"] = endBoundary.cameraAngle ?? intent.camera.framing.cameraView
            expected["camera_height"] = endBoundary.cameraHeight ?? "Keep the approved static camera placement: " + (camera ?? "unchanged")
        }
        return expected
    }

    static func executionShot(shotID: String, role: String, dataRoot: URL) throws -> ExecutionShotV1? {
        let url = PipelineLayout.url(PipelineLayout.executionPlanFile, in: dataRoot)
        let tracePaths = [PipelineLayout.executionShotInputsFile, ExecutionPlanV1.publicationArtifactPath]
        let hasTrace = tracePaths.contains { FileManager.default.fileExists(atPath: PipelineLayout.url($0, in: dataRoot).path) }
        guard FileManager.default.fileExists(atPath: url.path) || hasTrace else {
            guard role == "start" else {
                throw ToolError("An end-frame audit requires a current execution plan with a declared end state.")
            }
            return nil
        }
        try PipelineExecutionPlanWriter.requireCurrent(dataRoot: dataRoot)
        try PipelineExecutionPlanWriter.requireCurrentShotlistBinding(dataRoot: dataRoot)
        let (plan, _) = try PipelineExecutionPlanWriter.load(dataRoot: dataRoot)
        guard let shot = plan.shots.first(where: { $0.id == shotID }) else {
            throw ToolError("The current execution plan has no shot: " + shotID)
        }
        return shot
    }

    static func requireCurrent(_ audit: FrameAudit, dataRoot: URL) throws {
        var image: URL?
        if try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine {
            try FrameInspectionCoverageV1.require(audit, dataRoot: dataRoot)
            image = try ProjectLocalFile.resolve(audit.renderPath, dataRoot: dataRoot)
        }
        if let expected = try productionExpected(shotID: audit.shotId, role: audit.role, image: image, dataRoot: dataRoot) {
            guard expected.allSatisfy({ audit.checks[$0.key]?.expected == $0.value }) else {
                throw ToolError("The frame audit uses an earlier production boundary. Inspect and audit the current frame.")
            }
            return
        }
        guard let shot = try loadShotlist(dataRoot: dataRoot)?.shots.first(where: { $0.id == audit.shotId }) else {
            throw ToolError("The audited shot is missing from the current Shot List.")
        }
        let briefPath = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        let brief = FileManager.default.fileExists(atPath: briefPath.path)
            ? try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile) : nil
        let expected = try make(shot: shot, role: audit.role,
            execution: executionShot(shotID: audit.shotId, role: audit.role, dataRoot: dataRoot),
            brief: brief, bible: loadBible(dataRoot: dataRoot),
            boundary: boundary(shotID: audit.shotId, role: audit.role, dataRoot: dataRoot))
        guard expected.allSatisfy({ audit.checks[$0.key]?.expected == $0.value }) else {
            throw ToolError("The frame audit uses an earlier shot plan. Inspect and audit the current frame before accepting deviations.")
        }
    }

    static func boundary(shotID: String, role: String, dataRoot: URL) throws -> FrameBoundaryInput? {
        let path = PipelineLayout.url(PipelineLayout.executionShotInputsFile, in: dataRoot)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let input = try PipelineExecutionShotInputStore.loadCurrent(dataRoot: dataRoot).executionShots.first { $0.id == shotID }
        return role == "end" ? input?.endState.frameBoundary : input?.startState.frameBoundary
    }

    static func make(shot: Shot, role: String, execution: ExecutionShotV1?, brief: Brief?, bible: Bible?, boundary: FrameBoundaryInput? = nil) throws -> [String: String] {
        guard role == "start" || role == "end", execution == nil || execution?.id == shot.id else {
            throw ToolError("Frame audit role or execution shot does not match the shot.")
        }
        let blocking = shot.characterBlocking
        var forbidden = ["no characters beyond declared character_refs"]
        if !(brief?.allowTextOverlays ?? false) { forbidden.insert("no text overlays / title cards", at: 0) }
        let anchor = bible?.locations.first(where: { $0.id == shot.locationRef })?.proportionAnchorShot
        let characterPositions = blocking.map { item -> String in
            let setAnchor = shot.productionPlan?.setAnchor(
                for: item.characterRef
            ) ?? ""
            return "\(item.characterRef)@\(item.position) (\(item.pose), "
                + "anchor=\(setAnchor), relation=\(item.relationToSet))"
        }.joined(separator: "; ")
        let gazes = blocking.map {
            "\($0.characterRef): \($0.gaze)"
        }.joined(separator: "; ")
        let characterCount = ProductionDiscipline.visibleCharacterCount(
            shot,
            bible: bible
        )
        var result: [String: String] = [
            "character_count": String(characterCount),
            "framing": shot.framing?.rawValue ?? "",
            "camera_angle": shot.cameraSetup?.angle.rawValue ?? "",
            "camera_height": shot.cameraSetup?.height.rawValue ?? "",
            "character_position": characterPositions,
            "gaze": gazes,
            "forbidden_elements": forbidden.joined(separator: "; "),
            "visible_zones": shot.visibleZones.joined(separator: ", "),
            "anchor_at_t0": "exact start state: subject in the planned start pose, before the shot's action",
            "proportion_anchor_match": anchor.map { "Match figure-to-set scale in approved shot " + $0 } ?? "",
        ]
        if let execution {
            let state = role == "end" ? execution.endState : execution.startState
            guard !state.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolError("The execution plan must declare the audited boundary state.")
            }
            let expectedState = ([state.summary, state.spatialState ?? ""]
                + state.entityStateIDs.map { "entity state: " + $0 }).filter { !$0.isEmpty }.joined(separator: "; ")
            // The v1 key stays stable; its expectation follows the audited boundary.
            result["anchor_at_t0"] = "Exact \(role) state: " + expectedState
            if role == "end" {
                guard let boundary else {
                    throw ToolError("The end frame needs explicit end_state.frame_boundary in the approved Shot List. Rewind and declare its visible character count, positions, gaze, zones and camera before auditing; do not infer them from the start state.")
                }
                try boundary.validate()
                result["character_count"] = String(boundary.characterCount)
                result["character_position"] = boundary.characterPositions
                result["gaze"] = boundary.gaze
                result["visible_zones"] = boundary.visibleZones.joined(separator: ", ")
                let isStatic = execution.camera.movementID == CameraMovement.static.rawValue
                guard isStatic || (boundary.framing != nil && boundary.cameraAngle != nil && boundary.cameraHeight != nil) else {
                    throw ToolError("A moving camera requires distinct end framing, cameraAngle and cameraHeight in end_state.frame_boundary.")
                }
                if let framing = boundary.framing { result["framing"] = framing }
                if let angle = boundary.cameraAngle { result["camera_angle"] = angle }
                if let height = boundary.cameraHeight { result["camera_height"] = height }
            }
        } else if role == "end" {
            throw ToolError("An end-frame audit requires a declared execution end state.")
        }
        return result
    }
}
