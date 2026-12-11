import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Production technique decision")
@MainActor
struct ProductionTechniqueDecisionTests {
    private struct CompilerInputs: Encodable {
        let compositionPolicy: String
        let artifactHashes: [String: String]
        let directives: [String]
        let locked: [String]
    }

    private static let labels = ["A": "A — Caption Spine", "B": "B — Block structure", "C": "C — Master Style Block + story"]

    private func project(pinned: Bool) throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("technique-\(UUID().uuidString)")
        let root = try ProjectScaffold.initProject(home: home, name: "technique-test")
        if pinned { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root) }
        return (home, root)
    }

    private func makeCore(pinned: Bool) throws -> (home: URL, root: URL, editor: EditorViewModel) {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Technique decision \(UUID().uuidString).ngv")
        try Fixtures.prepareProjectPackage(at: home)
        let root = try ProjectScaffold.initProject(home: home, name: "Technique decision", mode: .generic)
        try ProjectPluginSettings.setProductionContract(.current, projectURL: home)
        try PhaseContractRuntime.initializeWorkflowState(dataRoot: root, workflow: HostWorkflowKey.core(.current))
        let editor = EditorViewModel(agentService: AgentService(backend: .claudeCode,
            refreshBackendStatusOnInit: false,
            runtimeReadinessOverride: { .upstream("The technique fixture does not launch an agent runtime.") }))
        editor.projectURL = home
        let workingRoot = try #require(editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let store = YAMLArtifactStore(dataRoot: workingRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.approve(&gates, phase: "project_init")
        try store.save(gates, to: PipelineLayout.gatesFile)
        if pinned { try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: workingRoot) }
        return (home, workingRoot, editor)
    }

    private func menu(
        _ ids: [String] = ["B", "A", "C"],
        intro: String? = "Several axes are steered at once, so explicit blocks fit.",
        allowsCustom: Bool = false,
        multiSelect: Bool = false,
        second: [String: Any]? = ["id": "technique_test", "label": "I'm unsure: test the candidates on one beat",
                                  "type": "toggle"],
        textField: Bool = false
    ) throws -> AgentDialog {
        var sections: [[String: Any]] = [[
            "id": "production_technique",
            "label": "Which prompting technique should the film use?",
            "type": "choices",
            "allowsCustom": allowsCustom,
            "multiSelect": multiSelect,
            "options": ids.map { ["id": $0, "label": Self.labels[$0] ?? $0] },
        ]]
        if let second { sections.append(second) }
        var args: [String: Any] = ["title": "Prompting technique", "workflowDecision": "production_technique",
                                   "sections": sections]
        if let intro { args["intro"] = intro }
        if textField { args["textField"] = ["placeholder": "Notes"] }
        return try AgentDialog.parse(args)
    }

    private func result(_ selected: [String], test: Bool = false) -> AgentDialogResult {
        var result = AgentDialogResult(selectedLabels: ["production_technique": selected.compactMap { Self.labels[$0] }],
                                       toggles: ["technique_test": test], direction: "")
        result.selectedOptionIDs = ["production_technique": Set(selected)]
        return result
    }

    private func answer(_ selected: [String], _ text: String) -> PhaseDecisionLedger.Answer {
        PhaseDecisionLedger.Answer(sectionID: "production_technique", question: "Which prompting technique should the film use?",
                                   optionIDs: ["A", "B", "C"], selectedOptionIDs: selected, answer: text)
    }

    private func testToggle(_ on: Bool) -> PhaseDecisionLedger.Answer {
        PhaseDecisionLedger.Answer(sectionID: "technique_test", question: "I'm unsure: test the candidates on one beat",
                                   optionIDs: [], selectedOptionIDs: [], answer: on ? "on" : "off")
    }

    private func record(_ dialog: AgentDialog, _ answered: AgentDialogResult, phase: String, dataRoot: URL) throws {
        try PhaseDecisionLedger.record(dialog, result: answered, phase: phase, dataRoot: dataRoot)
        try PipelineTechniqueDecision.record(dialog, phase: phase, dataRoot: dataRoot)
    }

    private func expectedCompilerInputs(technique: String?) throws -> String {
        var hashes = [PipelineLayout.ledgerFile: "absent", PipelineLayout.briefFile: "absent"]
        if let technique {
            hashes["production-technique.json"] = FileDigest.sha256(of: Data("production-technique/v1|3.6.0|\(technique)".utf8))
        }
        return FileDigest.sha256(of: try GenerationPackageV1.canonicalData(CompilerInputs(
            compositionPolicy: "approved-artifacts/v2", artifactHashes: hashes, directives: [], locked: [])))
    }

    @Test func onlyTheFullMenuLineIsAcceptedAsTheTechniqueDecision() throws {
        #expect(try PipelineTechniqueDecision.validate(menu()) == .blockStructure)
        #expect(try PipelineTechniqueDecision.validate(menu(["C", "A", "B"], second: nil)) == .masterStyleBlock)

        let malformed: [AgentDialog] = [
            try menu(["B", "C"]),
            try menu(["B", "A", "D"]),
            try menu(intro: nil),
            try menu(intro: "  "),
            try menu(allowsCustom: true),
            try menu(multiSelect: true),
            try menu(textField: true),
            try menu(second: ["id": "technique_test", "label": "Test first", "type": "toggle", "defaultOn": true]),
            try menu(second: ["id": "style", "label": "Look", "type": "choices",
                              "options": [["id": "a", "label": "Warm"], ["id": "b", "label": "Cold"]]]),
        ]
        for dialog in malformed {
            #expect(throws: ToolError.self) { try PipelineTechniqueDecision.validate(dialog) }
        }
    }

    @Test func theAnswerCarriesStatusRecommendationAndReason() throws {
        let dialog = try menu()
        let assumed = try PipelineTechniqueDecision.resolve(dialog,
            answers: [answer(["C"], "C — Master Style Block + story"), testToggle(true)])
        #expect(assumed.technique == .masterStyleBlock)
        #expect(assumed.status == .assumed)
        #expect(assumed.recommended == .blockStructure)
        #expect(assumed.reason == "Several axes are steered at once, so explicit blocks fit.")
        #expect(assumed.answer.optionIDs == ["A", "B", "C"])
        #expect(assumed.answer.selectedOptionIDs == ["C"])
        #expect(assumed.answer.answer == "C — Master Style Block + story · I'm unsure: test the candidates on one beat")

        #expect(try PipelineTechniqueDecision.resolve(dialog,
            answers: [answer(["B"], "B — Block structure"), testToggle(false)]).status == .confirmed)
        #expect(try PipelineTechniqueDecision.resolve(menu(second: nil),
            answers: [answer(["B"], "B — Block structure"), testToggle(true)]).status == .confirmed)
        #expect(try PipelineTechniqueDecision.resolve(dialog,
            answers: [answer([], "A — Caption Spine")]).technique == .captionSpine)

        #expect(throws: ToolError.self) { try PipelineTechniqueDecision.resolve(dialog, answers: []) }
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.resolve(dialog, answers: [answer(["A", "B"], "A — Caption Spine, B — Block structure")])
        }
    }

    @Test func theMenuIsOfferedFromBriefOnlyInPinnedProjects() throws {
        let legacy = try project(pinned: false)
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.guardPresentation(menu(), phase: "brief", dataRoot: legacy.root)
        }
        #expect(try ProductionTechniqueContext.prompt(dataRoot: legacy.root, phase: "brief") == nil)
        try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: legacy.root)

        let current = try project(pinned: true)
        for phase in ["project_init", "analysis"] {
            #expect(throws: ToolError.self) {
                try PipelineTechniqueDecision.guardPresentation(menu(), phase: phase, dataRoot: current.root)
            }
            #expect(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: phase) == nil)
        }
        try PipelineTechniqueDecision.guardPresentation(menu(), phase: "brief", dataRoot: current.root)
        let offer = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "brief"))
        #expect(offer.contains("Not decided yet"))
        #expect(offer.contains("workflowDecision=production_technique"))
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: current.root)
        }
    }

    @Test func theRecordedTechniqueIsTheSessionConstant() throws {
        let current = try project(pinned: true)
        let dialog = try menu()
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.record(dialog, phase: "brief", dataRoot: current.root)
        }
        try record(dialog, result(["B"], test: true), phase: "brief", dataRoot: current.root)
        try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: current.root)
        let assumed = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "shotlist"))
        #expect(assumed.contains("Technique B, Block structure: ASSUMED"))
        #expect(!assumed.contains("Not decided yet"))

        try record(dialog, result(["B"]), phase: "treatment", dataRoot: current.root)
        let confirmed = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "render"))
        #expect(confirmed.contains("Technique B, Block structure: confirmed by the director"))
        #expect(confirmed.contains("video-prompting ch. 12."))
        #expect(confirmed.contains("get_production_knowledge operation=read_plan plan=technique technique=B"))
        #expect(confirmed.contains("video-prompting-711dce0e97b1 ("))
        #expect(confirmed.contains("video-prompting-2754d80e7b56-u14442 ("))
        #expect(!confirmed.contains("video-prompting-2754d80e7b56 ("))
        #expect(!confirmed.contains("ASSUMED"))

        try PhaseDecisionLedger.record(dialog, result: result(["A"], test: true), phase: "render", dataRoot: current.root)
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.record(dialog, phase: "render", dataRoot: current.root)
        }
        #expect(try ProductionTechniqueStoreV1.technique(dataRoot: current.root) == .blockStructure)
    }

    @Test func aCoreWorkflowRecordsTheDirectorsAnswerAndCarriesItIntoThePhaseContext() throws {
        let current = try makeCore(pinned: true)
        defer { current.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: current.home) }
        let dialog = try menu()
        let harness = current.editor.pipelineAgentHarness
        try harness.guardAgentDecision(dialog, editor: current.editor)
        try harness.recordPhaseAnswer(dialog, result: result(["A"]), editor: current.editor)
        try harness.recordTechniqueDecision(dialog, editor: current.editor)
        let state = try #require(try ProductionTechniqueStoreV1.load(dataRoot: current.root))
        #expect(state.current?.technique == .captionSpine)
        #expect(state.current?.phase == "brief")
        #expect(state.current?.recommended == .blockStructure)
        #expect(state.current?.answer.answer == "A — Caption Spine")
        let context = try PipelineProductionRuntimeContext.instructions(dataRoot: current.root,
            workflow: HostWorkflowKey.core(.current), phase: "brief")
        #expect(context.contains("Technique A, Caption Spine: confirmed by the director"))

        let legacy = try makeCore(pinned: false)
        defer { legacy.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: legacy.home) }
        #expect(throws: ToolError.self) {
            try legacy.editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: legacy.editor)
        }
        let legacyContext = try PipelineProductionRuntimeContext.instructions(dataRoot: legacy.root,
            workflow: HostWorkflowKey.core(.current), phase: "brief")
        #expect(!legacyContext.contains("Prompting technique"))
    }

    @Test func aTechniqueChangeMakesCompiledPromptInputsStaleAndLegacyInputsStayUnchanged() async throws {
        let legacy = try project(pinned: false)
        #expect(try await PromptComposer.inputFingerprint(projectDir: legacy.home)
            == expectedCompilerInputs(technique: nil))

        let current = try project(pinned: true)
        #expect(try await PromptComposer.inputFingerprint(projectDir: current.home)
            == expectedCompilerInputs(technique: nil))

        let dialog = try menu()
        try record(dialog, result(["B"], test: true), phase: "brief", dataRoot: current.root)
        let assumed = try await PromptComposer.inputFingerprint(projectDir: current.home)
        #expect(try assumed == expectedCompilerInputs(technique: "B"))

        try record(dialog, result(["B"]), phase: "treatment", dataRoot: current.root)
        #expect(try await PromptComposer.inputFingerprint(projectDir: current.home) == assumed)

        try record(dialog, result(["C"]), phase: "shotlist", dataRoot: current.root)
        let changed = try await PromptComposer.inputFingerprint(projectDir: current.home)
        #expect(changed != assumed)
        #expect(try changed == expectedCompilerInputs(technique: "C"))
    }
}
