import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
struct PipelineAgentDecisionContextTests {
    @Test func coreDialogUsesItsTrustedWorkflowAndRejectsConcurrentWork() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let dialog = clarification()
        try fixture.editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: fixture.editor)
        let lease = try #require(fixture.editor.pipelinePhaseRunCoordinator.beginMutation(
            projectRoot: fixture.root, label: "brief"))
        #expect(throws: ToolError.self) {
            try fixture.editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: fixture.editor)
        }
        fixture.editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: fixture.root, id: lease)
        try fixture.editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: fixture.editor)
    }

    @Test func briefRefusesAskingForTheProjectResolutionAgain() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let question = try AgentDialog.parse(["title": "Figures, budget and resolution", "sections": [
            ["id": "output", "label": "Output", "type": "choices", "options": [["id": "a", "label": "720p"], ["id": "b", "label": "1080p"]]],
        ]])
        #expect(throws: ToolError.self) {
            try fixture.editor.pipelineAgentHarness.guardAgentDecision(question, editor: fixture.editor)
        }
        try fixture.editor.pipelineAgentHarness.guardAgentDecision(clarification(), editor: fixture.editor)
    }

    @Test func answeredPhaseChoiceIsNotAskedAgainUntilThePhaseReopens() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let harness = fixture.editor.pipelineAgentHarness
        let footage = try AgentDialog.parse(["title": "Extra footage", "sections": [
            ["id": "cut_handles_mode", "label": "Order extra footage?", "type": "choices", "options": [["id": "with_overlap", "label": "Every shot"], ["id": "back_to_back", "label": "Only at fades"]]],
        ]])
        try harness.guardAgentDecision(footage, editor: fixture.editor)
        try harness.recordPhaseAnswer(footage, result: AgentDialogResult(selectedLabels: ["cut_handles_mode": ["Every shot"]],
            toggles: [:], direction: "", selectedOptionIDs: ["cut_handles_mode": ["with_overlap"]]), editor: fixture.editor)
        let answers = try PhaseDecisionLedger.current(phase: "brief", dataRoot: fixture.root)
        #expect(answers.map(\.answer) == ["Every shot"])
        harness.reset()
        #expect(throws: ToolError.self) { try harness.guardAgentDecision(footage, editor: fixture.editor) }
        try harness.guardAgentDecision(clarification(), editor: fixture.editor)
        let otherQuestion = try AgentDialog.parse(["title": "Second section", "sections": [
            ["id": "cut_handles_mode", "label": "Order extra footage for the second section?", "type": "choices", "options": [["id": "with_overlap", "label": "Every shot"], ["id": "back_to_back", "label": "Only at fades"]]],
        ]])
        try harness.guardAgentDecision(otherQuestion, editor: fixture.editor)

        let store = YAMLArtifactStore(dataRoot: fixture.root)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        _ = try GatesOperations.rewindTo(&gates, target: "brief", order: ProductionWorkflowV2.corePhases)
        try store.save(gates, to: PipelineLayout.gatesFile)
        #expect(try PhaseDecisionLedger.current(phase: "brief", dataRoot: fixture.root).isEmpty)
        try harness.guardAgentDecision(footage, editor: fixture.editor)
    }

    @Test func differentQuestionsWithOneSectionIDKeepTheirOwnAnswers() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let harness = fixture.editor.pipelineAgentHarness
        func ask(_ question: String) throws -> AgentDialog {
            try AgentDialog.parse(["title": "Story", "sections": [
                ["id": "answer", "label": question, "type": "choices", "options": [["id": "yes", "label": "Yes"], ["id": "no", "label": "No"]]],
            ]])
        }
        func answer(_ label: String, _ id: String) -> AgentDialogResult {
            AgentDialogResult(selectedLabels: ["answer": [label]], toggles: [:], direction: "", selectedOptionIDs: ["answer": [id]])
        }
        let ending = try ask("Keep the ending?"), lighting = try ask("Keep the lighting?")
        try harness.recordPhaseAnswer(ending, result: answer("Yes", "yes"), editor: fixture.editor)
        try harness.recordPhaseAnswer(lighting, result: answer("No", "no"), editor: fixture.editor)
        let answers = try PhaseDecisionLedger.current(phase: "brief", dataRoot: fixture.root)
        #expect(answers.map(\.question) == ["Keep the ending?", "Keep the lighting?"])
        #expect(PhaseDecisionLedger.repeated(ending, in: answers)?.answer == "Yes")
        #expect(PhaseDecisionLedger.repeated(lighting, in: answers)?.answer == "No")
        try harness.recordPhaseAnswer(ending, result: answer("No", "no"), editor: fixture.editor)
        let changed = try PhaseDecisionLedger.current(phase: "brief", dataRoot: fixture.root)
        #expect(changed.map(\.question) == ["Keep the lighting?", "Keep the ending?"])
        #expect(changed.map(\.answer) == ["No", "No"])
    }

    @Test func existingStoryboardIsNotOfferedForCreationAgain() async throws {
        let context = try await CurrentMusicvideoFixture.makeStoryboard()
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
        }
        let dialog = try AgentDialog.parse(["title": "Storyboard setup", "workflowDecision": "storyboard_mode", "sections": [
            ["id": "storyboard_mode", "label": "Who writes the step sequences?", "type": "choices", "allowsCustom": true, "options": [
                ["id": "agent_created", "label": "I write them"], ["id": "user_supplied", "label": "I supply it"]]],
        ]])
        do {
            try context.editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: context.editor)
            Issue.record("An existing Storyboard was offered for creation again")
        } catch let error as ToolError {
            #expect(error.message.contains("A Storyboard already exists."))
        }
    }

    @Test func changedCoreDeclarationCannotFallBackToAnUnrestrictedDialog() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let working = try #require(fixture.editor.workingRoot)
        try ProjectPluginSettings.setProductionContract(nil, projectURL: working)
        #expect(throws: PhaseContractError.self) {
            try fixture.editor.pipelineAgentHarness.guardAgentDecision(clarification(), editor: fixture.editor)
        }
    }

    private func makeCore() throws -> (home: URL, root: URL, editor: EditorViewModel) {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Core decision \(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: home)
        let root = try ProjectScaffold.initProject(home: home, name: "Core decision", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        try PhaseContractRuntime.initializeWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        let editor = EditorViewModel(agentService: AgentService(backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The decision fixture does not launch an agent runtime.") }))
        editor.projectURL = home
        let workingRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let store = YAMLArtifactStore(dataRoot: workingRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init")
        try store.save(gates, to: PipelineLayout.gatesFile)
        #expect(editor.declaredProductionContract == .current)
        #expect(try ProjectStateBuilder.buildSnapshot(dataRoot: workingRoot,
            order: ProductionWorkflowV2.corePhases).nextPhase == "brief")
        return (home, workingRoot, editor)
    }

    private func clarification() -> AgentDialog {
        AgentDialog(id: "core-creative-choice", title: "Choose the visual direction", symbol: "film",
            intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil, sections: [])
    }
}
