import Foundation
import NexGenEngine

/// How the agent fills the scene continuity plan, shown while the Shot List is open.
enum SceneContinuityContext {
    static func prompt(dataRoot: URL, phase: String) throws -> String? {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard phase == "shotlist", revision.appliesEvidenceDoctrine else { return nil }
        let waived = try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: dataRoot).sorted()
        let standing = waived.isEmpty ? "" : "\nThe director waived the plan for: \(waived.joined(separator: ", ")). Every other scene still needs one."
        return """
        # Scene continuity plan (production knowledge \(revision.rawValue), SKILL rule 1 and W5)
        write_shotlist needs proposal.sceneContinuity: an entry for every scene with a generated or AI-enhanced shot, and one boundary for every pair of neighbouring shots, scene changes included. Write it from approved canon in plain words; the director approves it together with the Shot List.
        - ground_plan: the place in words: fixed landmarks, props, light sources, access, the camera axis and the routes people take. camera_position names a point on this plan and what the camera looks toward; background is what that view puts behind the subject.
        - time_and_light: time of day, weather, key light and its direction, valid for every shot of the scene.
        - extras: the background people this view shows, with count, place and activity, derived from the plan and from the time that has passed. No extras is an empty list.
        - fixed_sides: each detail tied to one side of a body (a bag strap, a scar, an eye patch) in every shot, as the subject's own left or right, never a side of the frame.
        - handover: what carries over (posture, gaze, prop, screen direction) and which phase of the action the incoming shot resumes. Never restart the action.
        - At every visible cut the camera moves about 30° or more around the subject, or framing_size changes by a full step; medium_close_up is only half a step from medium and from close_up. Put a jump cut into directed_exception only when the director ordered it for exactly this cut, in the director's own words.
        - No two shots of a scene share size, camera position and action.
        - The acceptance criteria of a shot state what the audience must see or hear between its start and end state, one criterion for each event that can fail on its own. Keep tries, does and succeeds apart: signalling a taxi, stopping it and getting in are three different results.
        Only the director skips a plan. Only after the director asked for it, present show_dialog with workflowDecision=\(AgentDialog.WorkflowDecision.scenePlanWaiver.rawValue): an intro that says what is skipped, and one multi-select section `\(PipelineScenePlanWaiver.sectionID)` with one option per scene concerned (scene ID as id, exact scene title as label) and `\(PipelineScenePlanWaiver.keepOptionID)` as the last option. A waiver covers only the scenes chosen there; stills, canon and take review stay in force. Then write the Shot List without those scenes in the plan.\(standing)
        """
    }
}
