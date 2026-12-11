import Foundation
import NexGenEngine

/// The prompting technique in the phase context: the offer while it is open, and the session constant
/// read at every session open once it is recorded (W9).
enum ProductionTechniqueContext {
    static func prompt(dataRoot: URL, phase: String) throws -> String? {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard ProductionTechniqueStateV1.offersMenu(revision),
              !PipelineTechniqueDecision.closedPhases.contains(phase) else { return nil }
        let change = "A change is the director's decision: present show_dialog workflowDecision=production_technique again, with the reason for the change as its intro; it makes every prompt compiled under the previous technique stale."
        guard let state = try ProductionTechniqueStoreV1.load(dataRoot: dataRoot), let current = state.current else {
            let when: String
            switch phase {
            case "brief", "production_design": when = "Offer it in this phase, with the other open intake items; Treatment cannot start before the answer is recorded."
            case "treatment": when = "Offer it before the Treatment path choice."
            default: when = "Offer it before the next video prompt is written."
            }
            return """
            # Prompting technique (production knowledge \(revision.rawValue), SKILL rule 4)
            Not decided yet. The menu has no default. \(when) Present show_dialog with workflowDecision=production_technique and one single-select section `\(PipelineTechniqueDecision.sectionID)` whose options are exactly A (Caption Spine), B (block structure) and C (Master Style Block + story), the one you recommend first; the intro gives its reason in one sentence. For a director who is unsure, add the toggle section `\(PipelineTechniqueDecision.testSectionID)` (off by default): the chosen technique then runs as ASSUMED until one draft batch of one beat per candidate, 4 rolls each with the same references, has been judged. Never ask for a bare confirmation of a single technique.
            """
        }
        let technique = current.technique
        let standing: String
        switch current.status {
        case .confirmed:
            standing = "confirmed by the director in \(PhaseDisplay.label(current.phase))"
        case .assumed:
            standing = "ASSUMED since \(PhaseDisplay.label(current.phase)); the director was unsure and asked for the test: one draft batch of one beat per candidate, 4 rolls each, same references. Once the director has judged it, and before the session closes or the next approval is requested, present workflowDecision=production_technique again so the director confirms or changes it; an unconfirmed technique is not canon"
        }
        return """
        # Prompting technique (session constant, production bible B1)
        Technique \(technique.rawValue), \(technique.title): \(standing). Knowledge \(state.knowledgeRevision.rawValue), decision \(current.sequence).
        Write every video prompt in this technique, from its one chapter, \(technique.chapter): read it with get_production_knowledge read_plan for technique \(technique.rawValue). Never open a second technique chapter, never mix two techniques in one prompt, never switch per prompt. Model containers hold in every technique: MiniMax H3 keeps its field schema, Veo 3.1 its one camera line, Kling 4.x and Gemini Omni their vendor containers.
        \(change)
        """
    }
}
