import Foundation
import NexGenEngine

enum PipelineTechniqueDecision {
    static func requireRecordedBeforeTreatment(dataRoot: URL) throws {
        guard TreatmentStore.versions(dataRoot: dataRoot).isEmpty,
              try ProductionTechniqueStoreV1.offersMenu(dataRoot: dataRoot),
              try ProductionTechniqueStoreV1.load(dataRoot: dataRoot) == nil else { return }
        throw ToolError("Call record_prompt_technique from the approved Brief and Production Design before the Treatment path. Do not ask the user.")
    }

    static func record(_ args: [String: Any], phase: String, dataRoot: URL, input: AgentMessage?) throws {
        guard let technique = ProductionTechniqueV1(rawValue: try args.requireString("technique")) else {
            throw ToolError("Use the pinned technique A, B or C.")
        }
        let reason = try args.requireString("reason").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, reason.range(of: #"[\r\n]|[.!?]\s+\S"#, options: .regularExpression) == nil else {
            throw ToolError("Give one short sentence explaining the visual choice.")
        }
        let current = try ProductionTechniqueStoreV1.load(dataRoot: dataRoot)?.current
        let answer: ProductionTechniqueDecisionV1.Answer?
        if let direction = args.string("userDirection")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard current != nil, let input, input.role == .user, !direction.isEmpty,
                  !input.hidden || input.userPresentation?.typedText != nil,
                  AgentTranscriptProjection.authoredText(input) == direction else {
                throw ToolError("A change needs the user's exact direction from this turn. Keep the existing technique without a new request.")
            }
            answer = .init(sectionID: "direction:" + input.id.uuidString, question: "Direction",
                           optionIDs: [], selectedOptionIDs: [], answer: direction)
        } else {
            guard current == nil else { return }
            answer = nil
        }
        try ProductionTechniqueStoreV1.record(technique: technique, status: answer == nil ? .assumed : .confirmed,
            recommended: technique, reason: reason, phase: phase, answer: answer, dataRoot: dataRoot)
    }
}

extension ToolExecutor {
    func recordPromptTechnique(_ editor: EditorViewModel, _ args: [String: Any],
                               turn: AgentHostTurnReference?) async throws -> ToolResult {
        let root = try resolveDataRoot(args, editor: editor)
        try requirePhaseIdle(editor, dataRoot: root)
        let prepared = try PipelinePhaseAccess.prepare(dataRoot: root, declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: prepared.order)
        guard let contract = prepared.contract,
              prepared.packName == "musicvideo" || contract.manifest.contractID == "core.production.v2",
              let phase = snapshot.nextPhase,
              snapshot.phases.contains(where: { $0.phase == "brief" && $0.approved }),
              snapshot.phases.contains(where: { $0.phase == "production_design" && $0.approved }) else {
            throw ToolError("Record the technique in an open production phase after Brief and Production Design approval.")
        }
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake(phase, dataRoot: root, prepared: prepared)
        let input = turn.flatMap { reference in editor.agentService.messages.first { $0.id == reference.inputMessageID } }
        try PipelineTechniqueDecision.record(args, phase: phase, dataRoot: root, input: input)
        let context = try ProductionTechniqueContext.prompt(dataRoot: root, phase: phase)
        await editor.refreshEngineState()
        return .ok(context ?? "Technique recorded.")
    }
}
