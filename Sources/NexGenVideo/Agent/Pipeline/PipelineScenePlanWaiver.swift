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

    /// The card's wording belongs to the host: it shows each scene by its title and never by a short name that says something else.
    static func display(_ sections: [AgentDialog.Section]) -> (title: String, sections: [AgentDialog.Section], confirmLabel: String) {
        let keep = String(localized: "scene.plan.waiver.keep", defaultValue: "Keep the plan",
            comment: "Choice that skips no scene continuity plan")
        let shown = sections.map { section in
            guard section.id == sectionID, case .choices(let options, let multiSelect) = section.kind else { return section }
            return AgentDialog.Section(id: section.id,
                label: String(localized: "scene.plan.waiver.question", defaultValue: "Which scenes go without a plan?",
                    comment: "Question for skipping the scene continuity plan"),
                kind: .choices(options: options.map { option in
                    let label = option.id == keepOptionID ? keep : option.label
                    return AgentDialog.Choice(id: option.id, label: label, shortLabel: label)
                }, multiSelect: multiSelect),
                allowsCustom: section.allowsCustom, required: true)
        }
        return (String(localized: "scene.plan.waiver.title", defaultValue: "Skip the scene plan?",
                    comment: "Title for skipping the scene continuity plan"),
                shown, String(localized: "scene.plan.waiver.confirm", defaultValue: "Continue", comment: "Confirms the scene plan choice"))
    }

    static func validate(_ dialog: AgentDialog, scenes: [Scene]) throws {
        let titles = Dictionary(scenes.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        guard dialog.workflowDecision == .scenePlanWaiver, dialog.fileIntake == nil, dialog.withHostWording == dialog,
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

    /// The director's answer as one decision per scene the card offered: a scene that was not chosen keeps its plan.
    static func resolve(_ dialog: AgentDialog, result: AgentDialogResult, recordedAt: String) throws -> [ScenePlanWaiverV1] {
        let selected = result.selectedOptionIDs[sectionID] ?? []
        guard let section = dialog.sections.first, let options = section.kind.options,
              !selected.isEmpty, selected.isSubset(of: Set(options.map(\.id))) else {
            throw ToolError("Choose the scenes to skip, or keep the plan.")
        }
        guard selected == [keepOptionID] || !selected.contains(keepOptionID) else {
            throw ToolError("Choose either the scenes to skip or keeping the plan, not both.")
        }
        let words = [section.label, options.filter { selected.contains($0.id) }.map(\.label).joined(separator: ", "),
                     result.direction.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let scenes = options.map(\.id).filter { $0 != keepOptionID }
        let skipped = scenes.filter(selected.contains), kept = scenes.filter { !selected.contains($0) }
        return [ScenePlanWaiverV1(sceneIDs: skipped, directorWords: words, recordedAt: recordedAt),
                ScenePlanWaiverV1(sceneIDs: kept, directorWords: words, recordedAt: recordedAt, revokesWaiver: true)]
            .filter { !$0.sceneIDs.isEmpty }
    }
}

extension PipelineAgentHarness {
    /// Keeps the answer with its phase and logs the director's waiver or its revocation with it. A choice that says nothing or
    /// contradicts itself leaves both files as they were.
    func recordScenePlanAnswer(_ dialog: AgentDialog, result: AgentDialogResult, editor: EditorViewModel) throws {
        guard let dataRoot = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw ToolError("Open the production before answering this question.")
        }
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard let phase = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order).nextPhase else {
            throw ToolError("The scene continuity plan belongs to an open Shot List.")
        }
        try PipelineScenePlanWaiver.guardPresentation(dialog, phase: phase, dataRoot: dataRoot)
        let decisions = try PipelineScenePlanWaiver.resolve(dialog, result: result, recordedAt: currentTimestamp())
        let ledger = PhaseDecisionLedger.url(dataRoot: dataRoot)
        let earlier = FileManager.default.fileExists(atPath: ledger.path) ? try Data(contentsOf: ledger) : nil
        try recordPhaseAnswer(dialog, result: result, editor: editor)
        do {
            if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
            guard try SceneContinuityPlanStoreV1.record(decisions, dataRoot: dataRoot) else { return }
        } catch {
            if let earlier { try earlier.write(to: ledger, options: .atomic) }
            else if FileManager.default.fileExists(atPath: ledger.path) { try FileManager.default.removeItem(at: ledger) }
            throw error
        }
        editor.onPipelineChanged?()
    }
}
