import Foundation
import NexGenEngine

/// The director's choice to skip the scene continuity plan, as a bounded decision of the Shot List phase.
enum PipelineScenePlanWaiver {
    static let sectionID = "scene_plan_waiver"
    static let keepOptionID = "keep_plan"

    struct Scene: Equatable {
        let id: String
        /// The scene's place in the Script, as the Script shows it.
        let number: Int
        let title: String

        /// The choice in the director's words: the number first, so equal or long titles stay apart, then what choosing it does.
        var choiceLabel: String {
            String(localized: "scene.plan.waiver.skip", defaultValue: "Scene \(number) without a plan · \(title)",
                comment: "Choice that skips the continuity plan of one scene: its number in the Script and its title")
        }
    }

    /// The scenes of the approved Shot Planning that need a plan, with their Script titles.
    static func scenes(dataRoot: URL) throws -> [Scene] {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let sceneByStep = Dictionary(board.storyboard.steps.map { ($0.id, $0.sceneID) }, uniquingKeysWith: { first, _ in first })
        let needsPlan = Set(zip(draft.shots, board.timing.shots).compactMap { intent, shot -> String? in
            intent.sourceMode == .imported ? nil : sceneByStep[shot.primaryStepID]
        })
        return try PlanningWriterIO.script(dataRoot: dataRoot).scenes.enumerated()
            .filter { needsPlan.contains($0.element.id) }
            .map { Scene(id: $0.element.id, number: $0.offset + 1, title: $0.element.title) }
    }

    /// The card as the director sees it: the agent names each scene by its title, the host adds the number and the action.
    /// A scene the agent named wrongly keeps that name, which `validate` refuses.
    static func numbered(_ dialog: AgentDialog, scenes: [Scene]) -> AgentDialog {
        guard dialog.workflowDecision == .scenePlanWaiver else { return dialog }
        let named = Dictionary(scenes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return dialog.replacingSections(dialog.sections.map { section in
            guard section.id == sectionID, case .choices(let options, let multiSelect) = section.kind else { return section }
            return AgentDialog.Section(id: section.id, label: section.label, shortLabel: section.shortLabel,
                kind: .choices(options: options.map { option in
                    guard option.id != keepOptionID, let scene = named[option.id], scene.title == option.label else { return option }
                    return AgentDialog.Choice(id: option.id, label: scene.choiceLabel, shortLabel: scene.choiceLabel)
                }, multiSelect: multiSelect),
                allowsCustom: section.allowsCustom, required: section.required)
        })
    }

    /// The card's wording belongs to the host: it shows each scene by its label and never by a short name that says something else.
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
        let labels = Dictionary(scenes.map { ($0.id, $0.choiceLabel) }, uniquingKeysWith: { first, _ in first })
        guard dialog.workflowDecision == .scenePlanWaiver, dialog.fileIntake == nil, dialog.withHostWording == dialog,
              dialog.intro?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              dialog.sections.count == 1, let section = dialog.sections.first, section.id == sectionID, !section.allowsCustom,
              case .choices(let options, let multiSelect) = section.kind, multiSelect,
              options.last?.id == keepOptionID, options.dropLast().allSatisfy({ labels[$0.id] == $0.label }) else {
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
    /// The host's wording of a scene plan card, for one the agent presents and for one saved before the host numbered the scenes.
    func numberedScenePlanDialog(_ dialog: AgentDialog, editor: EditorViewModel) -> AgentDialog {
        guard dialog.workflowDecision == .scenePlanWaiver,
              let dataRoot = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let scenes = try? PipelineScenePlanWaiver.scenes(dataRoot: dataRoot) else { return dialog }
        return PipelineScenePlanWaiver.numbered(dialog, scenes: scenes)
    }

    /// Logs the director's waiver or its revocation and keeps the answer with its phase. The log is written first and alone
    /// decides; an answer that does not match it, as after an interruption between the two writes, no longer counts
    /// (`PhaseDecisionLedger.current`). A choice that says nothing or contradicts itself leaves both files as they were.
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
        let log = dataRoot.appendingPathComponent(ScenePlanWaiverLogV1.relativePath)
        let earlier = FileManager.default.fileExists(atPath: log.path) ? try Data(contentsOf: log) : nil
        if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
        let changed = try SceneContinuityPlanStoreV1.record(decisions, dataRoot: dataRoot)
        do {
            guard try storePhaseAnswer(dialog, result: result, editor: editor) || changed else { return }
        } catch {
            if changed {
                if let earlier { try earlier.write(to: log, options: .atomic) } else { try FileManager.default.removeItem(at: log) }
            }
            throw error
        }
        editor.onPipelineChanged?()
    }
}
