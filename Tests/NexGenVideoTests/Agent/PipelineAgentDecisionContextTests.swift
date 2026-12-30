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

    @Test func theSameQuestionIsRecognizedUnderAnotherSectionID() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let harness = fixture.editor.pipelineAgentHarness
        func ask(_ id: String, _ question: String, _ options: [String]?) throws -> AgentDialog {
            var section: [String: Any] = ["id": id, "label": question, "type": options == nil ? "text" : "choices"]
            if let options { section["options"] = options.map { ["id": $0, "label": "The door is \($0)"] } }
            return try AgentDialog.parse(["title": "Story", "sections": [section]])
        }
        func answers() throws -> [PhaseDecisionLedger.Answer] { try PhaseDecisionLedger.current(phase: "brief", dataRoot: fixture.root) }
        try harness.recordPhaseAnswer(try ask("ending", "How does it end?", ["open", "shut"]), result: AgentDialogResult(
            selectedLabels: ["ending": ["The door is open"]], toggles: [:], direction: "", selectedOptionIDs: ["ending": ["open"]]),
            editor: fixture.editor)
        harness.reset()
        for repeated in [try ask("story_end", "How does it end?", ["open", "shut"]), try ask("story_end", "How does it end", nil)] {
            #expect(throws: ToolError.self) { try harness.guardAgentDecision(repeated, editor: fixture.editor) }
        }
        try harness.guardAgentDecision(try ask("story_end", "How does it end?", ["burning", "gone"]), editor: fixture.editor)
        try harness.guardAgentDecision(try ask("story_end", "How does it start?", ["open", "shut"]), editor: fixture.editor)
        try harness.recordPhaseAnswer(try ask("story_end", "How does it end?", ["open", "shut"]), result: AgentDialogResult(
            selectedLabels: ["story_end": ["The door is shut"]], toggles: [:], direction: "", selectedOptionIDs: ["story_end": ["shut"]]),
            editor: fixture.editor)
        #expect(try answers().map(\.answer) == ["The door is shut"])

        let card = AgentDialog(id: "light", title: "What light?", symbol: "film", intro: nil, costHint: nil,
            confirmLabel: "Continue", textField: .init(placeholder: "The light", multiline: false), sections: [])
        try harness.recordPhaseAnswer(card, result: AgentDialogResult(selectedLabels: [:], toggles: [:], direction: "Cold dawn"),
            editor: fixture.editor)
        #expect(throws: ToolError.self) { try harness.guardAgentDecision(card, editor: fixture.editor) }
        #expect(PhaseDecisionLedger.repeated(try ask("light", "What light?", nil), in: try answers())?.answer == "Cold dawn")
    }

    @Test func askingForSuggestionsLeavesTheQuestionOpen() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let open = try AgentDialog.parse(["title": "Story", "sections": [
            ["id": "place", "label": "Where does it happen?", "type": "text", "offersProposals": true]]])
        let suggestion = AgentDialog.proposalChoice
        try PhaseDecisionLedger.record(open, result: AgentDialogResult(selectedLabels: ["place": [suggestion.label]], toggles: [:],
            direction: "", selectedOptionIDs: ["place": [suggestion.id]]), phase: "brief", dataRoot: fixture.root)
        let offered = try AgentDialog.parse(["title": "Story", "sections": [
            ["id": "place_options", "label": "Where does it happen?", "type": "choices", "options": [
                ["id": "pier", "label": "An empty pier"], ["id": "roof", "label": "A hotel roof"]]]]])
        #expect(PhaseDecisionLedger.repeated(offered, in: try PhaseDecisionLedger.current(phase: "brief", dataRoot: fixture.root)) == nil)
    }

    @Test func anUnreadableTreatmentNeverOffersItsAuthorAgain() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let harness = fixture.editor.pipelineAgentHarness
        #expect(try harness.openTreatmentPath(dataRoot: fixture.root) == nil)
        let directory = fixture.root.appendingPathComponent(PipelineLayout.treatmentDir)
        try? FileManager.default.removeItem(at: directory)
        try Data("not a directory".utf8).write(to: directory)
        #expect(throws: (any Error).self) { try harness.openTreatmentPath(dataRoot: fixture.root) }
        #expect(throws: (any Error).self) { try harness.guardFirstTreatment(origin: .agentProposal, dataRoot: fixture.root) }
    }

    private func treatmentPath(_ first: String, _ second: String) throws -> AgentDialog {
        try AgentDialog.parse(["title": "Treatment", "intro": "Paste your treatment next.", "workflowDecision": "treatment_path", "sections": [
            ["id": "treatment_path", "label": "Treatment?", "type": "choices", "allowsCustom": true, "options": [
                ["id": "agent_proposal", "label": first], ["id": "user_supplied", "label": second]]],
        ]])
    }

    @Test func swappedTreatmentLabelsCannotReachTheUser() throws {
        let dialog = try treatmentPath("I bring my own", "Write it for me")
        #expect(dialog.sections.first?.kind.options?.map(\.label) == ["Develop variants for me", "Write my own"])
        #expect(dialog.intro == nil)
        let saved = AgentDialog(id: "saved", title: "Treatment", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue",
            textField: nil, sections: [.init(id: "treatment_path", label: "Treatment?", kind: .choices(options: [
                .init(id: "agent_proposal", label: "I bring my own"), .init(id: "user_supplied", label: "Write it for me"),
            ], multiSelect: false), allowsCustom: true)], workflowDecision: .treatmentPath)
        #expect(saved.withHostWording.sections.first?.kind.options?.map(\.label) == ["Develop variants for me", "Write my own"])
        #expect(saved.withHostWording.id == "saved")
    }

    @Test func onlyTheUsersOwnPathAcceptsTreatmentTextInAnyField() throws {
        func card(_ section: [String: Any]) throws -> AgentDialog { try AgentDialog.parse(["title": "Treatment", "sections": [section]]) }
        let shapes = [
            try card(["id": "t", "label": "What is your treatment?", "type": "text"]),
            try card(["id": "t", "label": "What is your treatment?", "type": "text", "multiline": true]),
            try card(["id": "t", "label": "What happens?", "type": "text", "offersProposals": true]),
            AgentDialog(id: "field", title: "Treatment", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue",
                textField: .init(placeholder: "Your treatment", multiline: false), sections: []),
            AgentDialog(id: "file", title: "Treatment", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue",
                textField: nil, sections: [], fileIntake: .init(accept: ["text"], prompt: nil, allowsMultiple: false,
                    attachAs: nil, namePrompt: nil, required: true)),
        ]
        for shape in shapes {
            #expect(throws: ToolError.self) { try PipelineAgentHarness.guardTreatmentText(shape, creationPath: .agentProposal) }
            #expect(throws: ToolError.self) { try PipelineAgentHarness.guardTreatmentText(shape, creationPath: .custom) }
            try PipelineAgentHarness.guardTreatmentText(shape, creationPath: .userSupplied)
        }
        try PipelineAgentHarness.guardTreatmentText(clarification(), creationPath: .agentProposal)
    }

    @Test func treatmentAnswersKeepTheirPathAcrossARelaunch() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let dialog = try treatmentPath("a", "b")
        func path(labels: [String], ids: Set<String>, custom: String? = nil) throws -> PipelineAgentHarness.TreatmentCreationPath? {
            try PhaseDecisionLedger.record(dialog, result: AgentDialogResult(selectedLabels: ["treatment_path": labels], toggles: [:],
                direction: "", customValues: custom.map { ["treatment_path": $0] } ?? [:],
                selectedOptionIDs: ids.isEmpty ? [:] : ["treatment_path": ids]), phase: "treatment", dataRoot: fixture.root)
            let answers = try PhaseDecisionLedger.current(phase: "treatment", dataRoot: fixture.root)
            #expect(answers.filter { $0.sectionID == "treatment_path" }.count <= 1)
            return PipelineAgentHarness.treatmentCreationPath(answers: answers)
        }
        #expect(try path(labels: ["Develop variants for me"], ids: ["agent_proposal"]) == .agentProposal)
        #expect(try path(labels: ["Develop variants for me"], ids: []) == .agentProposal)
        #expect(try path(labels: ["Write my own"], ids: ["user_supplied"]) == .userSupplied)
        #expect(try path(labels: [], ids: [], custom: "Stay close to the lyrics") == .custom)
        // A card from before the host worded it stored the AI path's label under the user's path.
        #expect(try path(labels: ["Create proposals for me"], ids: ["user_supplied"]) == nil)
    }

    @Test func rewordedWorkflowDecisionReplacesItsEarlierAnswer() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        func answer(_ question: String, _ id: String, _ label: String) throws {
            let dialog = AgentDialog(id: question, title: "Treatment", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue",
                textField: nil, sections: [.init(id: "treatment_path", label: question, kind: .choices(options: [
                    .init(id: "agent_proposal", label: "Develop variants for me"), .init(id: "user_supplied", label: "Write my own"),
                ], multiSelect: false), allowsCustom: true)], workflowDecision: .treatmentPath)
            try PhaseDecisionLedger.record(dialog, result: AgentDialogResult(selectedLabels: ["treatment_path": [label]], toggles: [:],
                direction: "", selectedOptionIDs: ["treatment_path": [id]]), phase: "treatment", dataRoot: fixture.root)
        }
        try answer("Who develops it?", "user_supplied", "Write my own")
        try answer("Who writes the treatment?", "agent_proposal", "Develop variants for me")
        let answers = try PhaseDecisionLedger.current(phase: "treatment", dataRoot: fixture.root)
        #expect(answers.map(\.selectedOptionIDs) == [["agent_proposal"]])
    }

    @Test func recordedAnswersReachTheAgentAgain() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        let workflow = try HostWorkflowKey.core(.current)
        #expect(try PhaseDecisionLedger.prompt(phase: "brief", dataRoot: fixture.root) == nil)
        let card = AgentDialog(id: "ending", title: "How does it end?", symbol: "film", intro: nil, costHint: nil,
            confirmLabel: "Continue", textField: .init(placeholder: "The ending", multiline: false), sections: [])
        try fixture.editor.pipelineAgentHarness.recordPhaseAnswer(card, result: AgentDialogResult(selectedLabels: [:], toggles: [:],
            direction: "The door stays open"), editor: fixture.editor)
        let context = try PipelineProductionRuntimeContext.instructions(dataRoot: fixture.root, workflow: workflow, phase: "brief")
        #expect(context.contains("How does it end? = The door stays open"))
        let other = try PipelineProductionRuntimeContext.instructions(dataRoot: fixture.root, workflow: workflow, phase: "production_design")
        #expect(!other.contains("The door stays open"))
    }

    @Test func bareCandidateLabelsAreRefusedOutsideTreatmentToo() throws {
        let fixture = try makeCore()
        defer { fixture.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: fixture.home) }
        func choice(_ labels: [String], media: Bool = false) throws -> AgentDialog {
            AgentDialog(id: "pick", title: "Pick", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue", textField: nil,
                sections: [.init(id: "pick", label: "Which one?", kind: .choices(options: labels.enumerated().map {
                    .init(id: "\($0)", label: $1, mediaRef: media ? "asset-\($0)" : nil)
                }, multiSelect: false), allowsCustom: true)])
        }
        for labels in [["A · Gifts", "B · Prisoner"], ["Variant A", "Variant B"], ["Option 1", "Option 2"]] {
            let dialog = try choice(labels)
            #expect(throws: ToolError.self) { try fixture.editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: fixture.editor) }
        }
        for labels in [["16:9 wide", "9:16 tall"], ["1 - 2 minutes", "3 - 4 minutes"], ["Cold tungsten night", "Warm dawn haze"]] {
            try fixture.editor.pipelineAgentHarness.guardAgentDecision(try choice(labels), editor: fixture.editor)
        }
        #expect(!PipelineAgentHarness.offersBareCandidates(try choice(["Variant A", "Variant B"], media: true)))
        // The buttons show only the short label.
        #expect(PipelineAgentHarness.offersBareCandidates(try choice(["Variant A — A courier at night", "Variant B — A locked room"])))
        let hidden = AgentDialog(id: "pick", title: "Pick", symbol: "film", intro: nil, costHint: nil, confirmLabel: "Continue",
            textField: nil, sections: [.init(id: "pick", label: "Which one?", kind: .choices(options: [
                .init(id: "0", label: "Cold tungsten night", shortLabel: "Variant A"),
                .init(id: "1", label: "Warm dawn haze", shortLabel: "Variant B"),
            ], multiSelect: false))])
        #expect(throws: ToolError.self) { try fixture.editor.pipelineAgentHarness.guardAgentDecision(hidden, editor: fixture.editor) }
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
