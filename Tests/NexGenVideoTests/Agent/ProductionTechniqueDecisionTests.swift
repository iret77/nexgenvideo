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
        let labels = ["A": "A — Caption Spine", "B": "B — Block structure", "C": "C — Master Style Block + story"]
        var sections: [[String: Any]] = [[
            "id": "production_technique",
            "label": "Which prompting technique should the film use?",
            "type": "choices",
            "allowsCustom": allowsCustom,
            "multiSelect": multiSelect,
            "options": ids.map { ["id": $0, "label": labels[$0] ?? $0] },
        ]]
        if let second { sections.append(second) }
        var args: [String: Any] = ["title": "Prompting technique", "workflowDecision": "production_technique",
                                   "sections": sections]
        if let intro { args["intro"] = intro }
        if textField { args["textField"] = ["placeholder": "Notes"] }
        return try AgentDialog.parse(args)
    }

    private func result(_ selected: [String], test: Bool = false) -> (AgentDialogResult, [String: Set<String>]) {
        (AgentDialogResult(selectedLabels: [:], toggles: ["technique_test": test], direction: ""),
         ["production_technique": Set(selected)])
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
        let (unsure, unsureIDs) = result(["C"], test: true)
        let assumed = try PipelineTechniqueDecision.resolve(dialog, result: unsure, selectedOptionIDs: unsureIDs)
        #expect(assumed.technique == .masterStyleBlock)
        #expect(assumed.status == .assumed)
        #expect(assumed.recommended == .blockStructure)
        #expect(assumed.reason == "Several axes are steered at once, so explicit blocks fit.")
        #expect(assumed.answer.optionIDs == ["B", "A", "C"])
        #expect(assumed.answer.selectedOptionIDs == ["C"])

        let (sure, sureIDs) = result(["B"])
        #expect(try PipelineTechniqueDecision.resolve(dialog, result: sure, selectedOptionIDs: sureIDs).status == .confirmed)

        let byLabel = AgentDialogResult(selectedLabels: ["production_technique": ["A — Caption Spine"]],
                                        toggles: [:], direction: "")
        #expect(try PipelineTechniqueDecision.resolve(dialog, result: byLabel, selectedOptionIDs: [:]).technique == .captionSpine)

        let (none, noneIDs) = result([])
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.resolve(dialog, result: none, selectedOptionIDs: noneIDs)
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
        let (unsure, unsureIDs) = result(["B"], test: true)
        try PipelineTechniqueDecision.record(dialog, result: unsure, selectedOptionIDs: unsureIDs,
            phase: "brief", dataRoot: current.root)
        try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: current.root)
        let assumed = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "shotlist"))
        #expect(assumed.contains("Technique B, Block structure: ASSUMED"))
        #expect(!assumed.contains("Not decided yet"))

        let (sure, sureIDs) = result(["B"])
        try PipelineTechniqueDecision.record(dialog, result: sure, selectedOptionIDs: sureIDs,
            phase: "treatment", dataRoot: current.root)
        let confirmed = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "render"))
        #expect(confirmed.contains("Technique B, Block structure: confirmed by the director"))
        #expect(confirmed.contains("video-prompting ch. 12:"))
        #expect(!confirmed.contains("ASSUMED"))

        let (change, changeIDs) = result(["A"], test: true)
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.record(dialog, result: change, selectedOptionIDs: changeIDs,
                phase: "render", dataRoot: current.root)
        }
        #expect(try ProductionTechniqueStoreV1.technique(dataRoot: current.root) == .blockStructure)
    }

    @Test func aCoreWorkflowRecordsTheDirectorsAnswerAndCarriesItIntoThePhaseContext() throws {
        let current = try makeCore(pinned: true)
        defer { current.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: current.home) }
        let dialog = try menu()
        let harness = current.editor.pipelineAgentHarness
        try harness.guardAgentDecision(dialog, editor: current.editor)
        let (sure, sureIDs) = result(["A"])
        try harness.recordTechniqueDecision(dialog, result: sure, selectedOptionIDs: sureIDs, editor: current.editor)
        let state = try #require(try ProductionTechniqueStoreV1.load(dataRoot: current.root))
        #expect(state.current?.technique == .captionSpine)
        #expect(state.current?.phase == "brief")
        #expect(state.current?.recommended == .blockStructure)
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
        let (unsure, unsureIDs) = result(["B"], test: true)
        try PipelineTechniqueDecision.record(dialog, result: unsure, selectedOptionIDs: unsureIDs,
            phase: "brief", dataRoot: current.root)
        let assumed = try await PromptComposer.inputFingerprint(projectDir: current.home)
        #expect(try assumed == expectedCompilerInputs(technique: "B"))

        let (sure, sureIDs) = result(["B"])
        try PipelineTechniqueDecision.record(dialog, result: sure, selectedOptionIDs: sureIDs,
            phase: "treatment", dataRoot: current.root)
        #expect(try await PromptComposer.inputFingerprint(projectDir: current.home) == assumed)

        let (change, changeIDs) = result(["C"])
        try PipelineTechniqueDecision.record(dialog, result: change, selectedOptionIDs: changeIDs,
            phase: "shotlist", dataRoot: current.root)
        let changed = try await PromptComposer.inputFingerprint(projectDir: current.home)
        #expect(changed != assumed)
        #expect(try changed == expectedCompilerInputs(technique: "C"))
    }
}
