import Foundation
import NexGenEngine

/// The prompting-technique menu (SKILL rule 4) as a bounded workflow decision of a production workflow.
enum PipelineTechniqueDecision {
    static let sectionID = "production_technique"
    static let testSectionID = "technique_test"
    /// Before the director's first answer: Project Init, and Audio Analysis until it is approved.
    static let closedPhases: Set<String> = ["project_init", "analysis"]

    struct Resolved: Equatable {
        let technique: ProductionTechniqueV1
        let status: ProductionTechniqueStatusV1
        let recommended: ProductionTechniqueV1
        let reason: String
        let answer: ProductionTechniqueDecisionV1.Answer
    }

    /// The menu line: one single-select section with A, B and C, the recommended technique first, its
    /// reason as the intro, and optionally the unsure director's test toggle. Returns the recommendation.
    @discardableResult
    static func validate(_ dialog: AgentDialog) throws -> ProductionTechniqueV1 {
        let menu = Set(ProductionTechniqueV1.allCases.map(\.rawValue))
        guard dialog.workflowDecision == .productionTechnique,
              dialog.fileIntake == nil, dialog.textField == nil,
              dialog.intro?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              (1...2).contains(dialog.sections.count),
              let section = dialog.sections.first, section.id == sectionID, !section.allowsCustom,
              case .choices(let options, let multiSelect) = section.kind, !multiSelect,
              options.count == menu.count, Set(options.map(\.id)) == menu,
              let recommended = options.first.flatMap({ ProductionTechniqueV1(rawValue: $0.id) }) else {
            throw ToolError(
                "The prompting technique dialog must contain one single-select production_technique section with exactly the options A, B and C, the recommended one first, no Other field, and the recommendation's one-sentence reason as its intro; it must not request text or a file."
            )
        }
        if dialog.sections.count == 2 {
            guard dialog.sections[1].id == testSectionID, dialog.sections[1].kind == .toggle(defaultOn: false) else {
                throw ToolError(
                    "The only second section of the prompting technique dialog is the technique_test toggle, off by default, for a director who is unsure."
                )
            }
        }
        return recommended
    }

    static func resolve(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        selectedOptionIDs: [String: Set<String>]
    ) throws -> Resolved {
        let recommended = try validate(dialog)
        guard case .choices(let options, _) = dialog.sections[0].kind else {
            throw ToolError("Choose one prompting technique before continuing.")
        }
        var selected = selectedOptionIDs[sectionID] ?? []
        if selected.isEmpty {
            let labels = Set(result.labels(sectionID))
            selected = Set(options.filter { labels.contains($0.label) }.map(\.id))
        }
        guard selected.count == 1, let id = selected.first, let technique = ProductionTechniqueV1(rawValue: id) else {
            throw ToolError("Choose one prompting technique before continuing.")
        }
        let test = dialog.sections.count == 2 && result.toggles[testSectionID] == true
        var answer = result.values(sectionID).joined(separator: ", ")
        if answer.isEmpty { answer = technique.rawValue }
        if test { answer += " · " + dialog.sections[1].label }
        return Resolved(
            technique: technique,
            status: test ? .assumed : .confirmed,
            recommended: recommended,
            reason: dialog.intro ?? "",
            answer: .init(sectionID: sectionID, question: dialog.sections[0].label, optionIDs: options.map(\.id),
                          selectedOptionIDs: [technique.rawValue], answer: answer)
        )
    }

    /// Whether the dialog may be presented in this phase of this project.
    static func guardPresentation(_ dialog: AgentDialog, phase: String, dataRoot: URL) throws {
        try validate(dialog)
        guard try ProductionTechniqueStoreV1.offersMenu(dataRoot: dataRoot) else {
            throw ToolError(
                "This project runs on production knowledge 3.1.1, whose prompt shape is fixed. Do not offer a prompting technique."
            )
        }
        guard !closedPhases.contains(phase) else {
            throw ToolError(
                "The prompting technique is decided from Brief on (in Music Video after the approved Audio Analysis), not during \(PhaseDisplay.label(phase))."
            )
        }
    }

    /// Treatment starts only after the project's technique is recorded.
    static func requireRecordedBeforeTreatment(dataRoot: URL) throws {
        guard TreatmentStore.versions(dataRoot: dataRoot).isEmpty,
              try ProductionTechniqueStoreV1.offersMenu(dataRoot: dataRoot),
              try ProductionTechniqueStoreV1.load(dataRoot: dataRoot) == nil else { return }
        throw ToolError(
            "Before the Treatment path, offer the prompting technique with show_dialog workflowDecision=production_technique and record the director's answer."
        )
    }

    @discardableResult
    static func record(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        selectedOptionIDs: [String: Set<String>],
        phase: String,
        dataRoot: URL,
        now: Date = Date()
    ) throws -> ProductionTechniqueDecisionV1 {
        try guardPresentation(dialog, phase: phase, dataRoot: dataRoot)
        let resolved = try resolve(dialog, result: result, selectedOptionIDs: selectedOptionIDs)
        do {
            return try ProductionTechniqueStoreV1.record(
                technique: resolved.technique, status: resolved.status, recommended: resolved.recommended,
                reason: resolved.reason, phase: phase, answer: resolved.answer, dataRoot: dataRoot, now: now
            )
        } catch let blocked as GateBlocked {
            throw ToolError(blocked.message)
        }
    }
}

extension PipelineAgentHarness {
    /// Persists the director's technique answer with the open production phase.
    func recordTechniqueDecision(
        _ dialog: AgentDialog,
        result: AgentDialogResult,
        selectedOptionIDs: [String: Set<String>],
        editor: EditorViewModel
    ) throws {
        guard dialog.workflowDecision == .productionTechnique,
              let dataRoot = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return }
        let prepared = try PipelinePhaseAccess.prepare(
            dataRoot: dataRoot,
            declaredPack: editor.declaredPluginName,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract
        )
        guard prepared.contract != nil,
              let phase = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: prepared.order).nextPhase else {
            throw ToolError("The prompting technique belongs to an open phase of a production workflow.")
        }
        let before = try ProductionTechniqueStoreV1.load(dataRoot: dataRoot)
        try PipelineTechniqueDecision.record(dialog, result: result, selectedOptionIDs: selectedOptionIDs,
            phase: phase, dataRoot: dataRoot)
        guard try ProductionTechniqueStoreV1.load(dataRoot: dataRoot) != before else { return }
        if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
        editor.onPipelineChanged?()
    }
}
