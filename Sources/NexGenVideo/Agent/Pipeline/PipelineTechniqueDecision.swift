import Foundation
import NexGenEngine

enum PipelineTechniqueDecision {
    static func requireRecordedBeforeTreatment(dataRoot: URL) throws {
        guard try TreatmentStore.checkedVersions(dataRoot: dataRoot).isEmpty,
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
            guard current == nil || input != nil else {
                throw ToolError("The technique stays as it is. NexGenVideo changes it only on a message the user writes in its own chat, "
                    + "so repeating this call cannot succeed. Tell the user to ask for the different look in NexGenVideo's chat.")
            }
            guard current != nil, let input, input.role == .user,
                  !input.hidden || input.userPresentation?.typedText != nil,
                  let authored = AgentTranscriptProjection.authoredText(input), quotes(direction, authored) else {
                throw ToolError("A change needs the user's own words from this turn. Set userDirection to the full message or to its "
                    + "whole sentences that ask for the change, unaltered. Keep the existing technique without a new request.")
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

    /// Only whole sentences count, so a quote cannot drop a "not" or an "if". A line break ends none.
    private static func quotes(_ direction: String, _ authored: String) -> Bool {
        let quoted = sentences(direction), said = sentences(authored)
        guard !quoted.isEmpty else { return false }
        if quoted.joined(separator: " ") == said.joined(separator: " ") { return true }
        guard quoted.count <= said.count else { return false }
        return (0...(said.count - quoted.count)).contains { Array(said[$0..<($0 + quoted.count)]) == quoted }
    }

    private static func sentences(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: #"(?<=[.!?…]) "#, with: "\n", options: .regularExpression)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
    }
}

extension ToolExecutor {
    func recordPromptTechnique(_ editor: EditorViewModel, _ args: [String: Any],
                               turn: AgentHostTurnReference?) async throws -> ToolResult {
        let root = try resolveDataRoot(args, editor: editor)
        try requirePhaseIdle(editor, dataRoot: root)
        let prepared = try PipelinePhaseAccess.prepare(dataRoot: root, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract)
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
