import Foundation
import NexGenEngine

/// The director's choice to skip the scene continuity plan, as a bounded decision of the Shot List phase.
enum PipelineScenePlanWaiver {
    static let sectionID = "scene_plan_waiver"
    static let keepOptionID = "keep_plan"

    struct Scene: Equatable {
        let id: String
        let title: String
    }

    /// The scenes of the approved Shot Planning that need a plan, with their Script titles.
    static func scenes(dataRoot: URL) throws -> [Scene] {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let sceneByStep = Dictionary(board.storyboard.steps.map { ($0.id, $0.sceneID) }, uniquingKeysWith: { first, _ in first })
        let needsPlan = Set(zip(draft.shots, board.timing.shots).compactMap { intent, shot -> String? in
            intent.sourceMode == .imported ? nil : sceneByStep[shot.primaryStepID]
        })
        return try PlanningWriterIO.script(dataRoot: dataRoot).scenes
            .filter { needsPlan.contains($0.id) }.map { Scene(id: $0.id, title: $0.title) }
    }

    static func validate(_ dialog: AgentDialog, scenes: [Scene]) throws {
        let titles = Dictionary(scenes.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        guard dialog.workflowDecision == .scenePlanWaiver, dialog.fileIntake == nil,
              dialog.intro?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              dialog.sections.count == 1, let section = dialog.sections.first, section.id == sectionID, !section.allowsCustom,
              case .choices(let options, let multiSelect) = section.kind, multiSelect,
              options.last?.id == keepOptionID, options.dropLast().allSatisfy({ titles[$0.id] == $0.label }) else {
            throw ToolError(
                "The scene plan waiver dialog needs an intro that says what is skipped and one multi-select scene_plan_waiver section without an Other field: one option per scene the director asked to skip, with the scene ID as id and the exact scene title as label, and keep_plan as the last option. Scenes that need a plan: "
                    + scenes.map { "\($0.id) = \"\($0.title)\"" }.joined(separator: "; ")
            )
        }
    }

    /// Whether the dialog may be presented in this phase of this project.
    static func guardPresentation(_ dialog: AgentDialog, phase: String, dataRoot: URL) throws {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard revision.appliesEvidenceDoctrine else {
            throw ToolError("This project runs on production knowledge \(revision.rawValue), which has no scene continuity plan to skip.")
        }
        guard phase == "shotlist" else {
            throw ToolError("The scene continuity plan is written and waived in Shot List, not during \(PhaseDisplay.label(phase)).")
        }
        try validate(dialog, scenes: scenes(dataRoot: dataRoot))
    }

    /// The waiver the director's answer contains, or nil when the plan stays.
    static func resolve(_ dialog: AgentDialog, answers: [PhaseDecisionLedger.Answer], note: String,
                        recordedAt: String) throws -> ScenePlanWaiverV1? {
        guard let options = dialog.sections.first?.kind.options?.map(\.id),
              let answer = answers.first(where: { $0.sectionID == sectionID && $0.optionIDs == options.sorted() }),
              !answer.selectedOptionIDs.isEmpty else {
            throw ToolError("Choose the scenes to skip, or keep the plan.")
        }
        if answer.selectedOptionIDs == [keepOptionID] { return nil }
        guard !answer.selectedOptionIDs.contains(keepOptionID) else {
            throw ToolError("Choose either the scenes to skip or keeping the plan, not both.")
        }
        let words = [answer.question, answer.answer, note.trimmingCharacters(in: .whitespacesAndNewlines)]
        return ScenePlanWaiverV1(sceneIDs: options.filter(answer.selectedOptionIDs.contains),
            directorWords: words.filter { !$0.isEmpty }.joined(separator: " · "), recordedAt: recordedAt)
    }
}

extension PipelineAgentHarness {
    /// Logs the director's waiver from the answer `recordPhaseAnswer` has just put into the ledger.
    func recordScenePlanWaiver(_ dialog: AgentDialog, result: AgentDialogResult, editor: EditorViewModel) throws {
        guard dialog.workflowDecision == .scenePlanWaiver, dialog.purpose == .chatClarification,
              let dataRoot = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return }
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard let phase = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order).nextPhase else {
            throw ToolError("The scene continuity plan belongs to an open Shot List.")
        }
        try PipelineScenePlanWaiver.guardPresentation(dialog, phase: phase, dataRoot: dataRoot)
        guard let waiver = try PipelineScenePlanWaiver.resolve(dialog,
            answers: PhaseDecisionLedger.current(phase: phase, dataRoot: dataRoot), note: result.direction,
            recordedAt: currentTimestamp()) else { return }
        if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
        try SceneContinuityPlanStoreV1.recordWaiver(waiver, dataRoot: dataRoot)
        editor.onPipelineChanged?()
    }
}
