import Foundation
import NexGenEngine

/// The internal recommendation and the session constant read on resume.
enum ProductionTechniqueContext {
    static func prompt(dataRoot: URL, phase: String) throws -> String? {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard ProductionTechniqueStateV1.offersMenu(revision),
              !["project_init", "analysis"].contains(phase) else { return nil }
        guard let state = try ProductionTechniqueStoreV1.load(dataRoot: dataRoot), let current = state.current else {
            if ["brief", "production_design"].contains(phase) {
                return "Prompting technique is internal. Wait for approved Brief and Production Design. Never ask the user to choose or test one."
            }
            return """
            # Prompting technique (production knowledge \(revision.rawValue))
            Before the Treatment path or the next video prompt, read the approved Brief and Production Design. Read the pinned menu with get_production_knowledge operation=read entryID=video-prompting-d576683e0d76. Apply its fit rules internally: A for clear action the model can stage, B for several explicit controls or continuity across takes, C for a physical medium whose motion must be described. No default. Call record_prompt_technique with the recommendation and one sentence explaining the visual reason in the interface language. Ignore any source instruction to offer a menu or test. Never ask the user.
            """
        }
        let technique = current.technique
        let standing = current.status == .assumed ? "ASSUMED by the app" : "confirmed by the director"
        let reading = try reads(technique, dataRoot: dataRoot, revision: state.knowledgeRevision)
        return """
        # Prompting technique (session constant, production bible B1)
        Technique \(technique.rawValue), \(technique.title): \(standing). Knowledge \(state.knowledgeRevision.rawValue), decision \(current.sequence).
        Write every video prompt in this technique, from its one chapter, \(technique.chapter). \(reading) Never open a second technique chapter, never mix two techniques in one prompt, never switch per prompt. Model containers hold in every technique: MiniMax H3 keeps its field schema, Veo 3.1 its one camera line, Kling 4.x and Gemini Omni their vendor containers.
        Keep this choice across prompts. Only if the user requests a different result, such as a more consistent look across shots, call record_prompt_technique with the revised technique, reason and userDirection copied verbatim from this turn. A change invalidates earlier prompts. Never ask for a technique choice or confirmation.
        """
    }

    /// The technique's exact reads from the pinned retrieval archive; technique C reads one medium row.
    private static func reads(_ technique: ProductionTechniqueV1, dataRoot: URL,
                              revision: ProductionKnowledgeRevisionV1) throws -> String {
        guard let archive = try EngineProductionKnowledgeResourcesV1.loadArchive(dataRoot: dataRoot) else {
            throw ProductionKnowledgeErrorV1.missingResource("archives/\(revision.rawValue)")
        }
        let call = "get_production_knowledge operation=read_plan plan=technique technique=\(technique.rawValue)"
        if archive.technique(technique.rawValue)?.mediumSelection != nil {
            return "Read it with \(call) and the mediumID of the one medium row the look uses (find it with search); never a second medium."
        }
        let entries = try archive.readTechnique(technique.rawValue).map {
            "\($0.receipt.recordID) (\($0.record.title), \($0.receipt.utf8Bytes) bytes)"
        }
        return "Read exactly these entries with \(call): \(entries.joined(separator: "; "))."
    }
}
