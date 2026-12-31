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

    private let recommendation = ["technique": "B", "reason": "The lighting and camera moves need to match across shots."]

    private func project() throws -> (home: URL, root: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("technique-\(UUID().uuidString)")
        let root = try ProjectScaffold.initProject(home: home, name: "technique-test")
        return (home, root)
    }

    private func makeCore() throws -> (home: URL, root: URL, editor: EditorViewModel) {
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
        return (home, workingRoot, editor)
    }

    private func expectedCompilerInputs(technique: String?) throws -> String {
        var hashes = [PipelineLayout.ledgerFile: "absent", PipelineLayout.briefFile: "absent"]
        if let technique {
            hashes["production-technique.json"] = FileDigest.sha256(of: Data("production-technique/v1|3.8.2|\(technique)".utf8))
        }
        return FileDigest.sha256(of: try GenerationPackageV1.canonicalData(CompilerInputs(
            compositionPolicy: "approved-artifacts/v2", artifactHashes: hashes, directives: [], locked: [])))
    }

    @Test func theTechniqueMenuIsNoLongerAUserDecision() async throws {
        let harness = ToolHarness()
        let invalid = await harness.runRaw("show_dialog", args: [
            "title": "Prompting technique", "workflowDecision": "production_technique",
            "sections": [["id": "answer", "label": "Which one?", "type": "text"]],
        ])
        #expect(invalid.isError)
        let disguised = await harness.runRaw("show_dialog", args: [
            "title": "Choose a style", "sections": [["id": "style", "label": "Style", "type": "choices",
                "options": [["id": "A", "label": "Caption Spine"], ["id": "B", "label": "Block structure"]]]],
        ])
        #expect(disguised.isError)
        #expect(harness.editor.agentService.pendingDialog == nil)
    }

    @Test func approvedDesignAllowsOneAutomaticRecordWithoutAUserTurn() async throws {
        let current = try makeCore()
        defer { current.editor.releaseWorkingCopy(); try? FileManager.default.removeItem(at: current.home) }
        let executor = ToolExecutor(editor: current.editor)
        let early = await executor.execute(name: "record_prompt_technique", args: recommendation)
        #expect(early.isError)
        #expect(try ProductionTechniqueStoreV1.load(dataRoot: current.root) == nil)
        let store = YAMLArtifactStore(dataRoot: current.root)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        for phase in ["brief", "production_design"] { GatesOperations.approve(&gates, phase: phase) }
        try store.save(gates, to: PipelineLayout.gatesFile)
        let context = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "treatment"))
        #expect(context.contains("record_prompt_technique"))
        #expect(!context.contains("show_dialog"))
        #expect(throws: ToolError.self) { try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: current.root) }

        let messages = current.editor.agentService.messages
        let result = await executor.execute(name: "record_prompt_technique", args: recommendation)
        #expect(!result.isError, "\(ToolHarness.textOf(result))")
        try PipelineTechniqueDecision.requireRecordedBeforeTreatment(dataRoot: current.root)
        #expect(current.editor.agentService.messages == messages)
        #expect(current.editor.agentService.pendingDialog == nil)
        let state = try #require(try ProductionTechniqueStoreV1.load(dataRoot: current.root))
        let first = try #require(state.current)
        #expect(first.status == .assumed && first.answer == nil)
        #expect(first.phase == "treatment" && first.technique == .blockStructure && first.recommended == first.technique)
        let history = DecisionHistoryProjection(messages: [], techniques: state.decisions)
        #expect(history.answers.count == 1)
        #expect(history.answers.first?.value == "Block structure")
        #expect(history.answers.first?.reason == "The lighting and camera moves need to match across shots.")
        let resumed = try #require(try ProductionTechniqueContext.prompt(dataRoot: current.root, phase: "render"))
        #expect(resumed.contains("Technique B, Block structure: ASSUMED"))
        #expect(resumed.contains("get_production_knowledge operation=read_plan plan=technique technique=B"))
        #expect(resumed.contains("video-prompting-711dce0e97b1 ("))
        #expect(resumed.contains("video-prompting-2754d80e7b56-u16374 ("))
        #expect(!resumed.contains("video-prompting-2754d80e7b56 ("))
        #expect(!resumed.contains("show_dialog"))
    }

    @Test func anExistingConfirmedChoiceSurvivesAConflictingRecommendation() throws {
        let current = try project()
        defer { try? FileManager.default.removeItem(at: current.home) }
        try ProductionTechniqueStoreV1.record(technique: .captionSpine, status: .confirmed, recommended: .blockStructure,
            reason: "A short action line is enough.", phase: "brief",
            answer: .init(sectionID: "production_technique", question: "Which technique?", optionIDs: ["B", "A", "C"],
                          selectedOptionIDs: ["A"], answer: "Caption Spine"), dataRoot: current.root)
        let url = ProductionTechniqueStoreV1.url(dataRoot: current.root)
        let before = try Data(contentsOf: url)
        try PipelineTechniqueDecision.record(recommendation, phase: "treatment", dataRoot: current.root, input: nil)
        #expect(try Data(contentsOf: url) == before)
        #expect(try ProductionTechniqueStoreV1.requireForCompile(dataRoot: current.root) == .captionSpine)
    }

    @Test func changesAreBoundToNewUserDirection() throws {
        let current = try project()
        defer { try? FileManager.default.removeItem(at: current.home) }
        try PipelineTechniqueDecision.record(recommendation, phase: "treatment", dataRoot: current.root, input: nil)
        let direction = "The look drifts between shots."
        let change = ["technique": "C", "reason": "The ink strokes should move the same way throughout.", "userDirection": direction]
        let user = AgentMessage(role: .user, blocks: [.text(direction)])
        for input in [AgentMessage(role: .user, blocks: [.text(direction)], hidden: true),
                      AgentMessage(role: .user, blocks: [.text("Continue.")])] {
            #expect(throws: ToolError.self) {
                try PipelineTechniqueDecision.record(change, phase: "render", dataRoot: current.root, input: input)
            }
        }
        let message = AgentMessage(role: .user, blocks: [.text("The first shots are great. Don't change the light. The look  drifts between shots.")])
        for invented in ["The look drifts between all shots.", "change the light.", "The look drifts"] {
            var altered = change
            altered["userDirection"] = invented
            #expect(throws: ToolError.self) {
                try PipelineTechniqueDecision.record(altered, phase: "render", dataRoot: current.root, input: message)
            }
        }
        // A line break inside a sentence does not make its rest a whole one.
        var broken = change
        broken["userDirection"] = "wechsle den Stil."
        #expect(throws: ToolError.self) {
            try PipelineTechniqueDecision.record(broken, phase: "render", dataRoot: current.root,
                input: AgentMessage(role: .user, blocks: [.text("Auf keinen Fall\nwechsle den Stil.")]))
        }
        let mixed = AgentMessage(role: .user, blocks: [.text("The first shots are great. \(direction) Go on.")])
        let copy = try project()
        defer { try? FileManager.default.removeItem(at: copy.home) }
        try PipelineTechniqueDecision.record(recommendation, phase: "treatment", dataRoot: copy.root, input: nil)
        try PipelineTechniqueDecision.record(change, phase: "render", dataRoot: copy.root, input: mixed)
        #expect(try ProductionTechniqueStoreV1.load(dataRoot: copy.root)?.current?.answer?.answer == direction)

        let url = ProductionTechniqueStoreV1.url(dataRoot: current.root)
        let before = try Data(contentsOf: url)
        do {
            try PipelineTechniqueDecision.record(change, phase: "render", dataRoot: current.root, input: nil)
            Issue.record("A change without the user's own chat message must be refused.")
        } catch let error as ToolError {
            #expect(error.localizedDescription.contains("ask for the different look in NexGenVideo's chat"))
        }
        #expect(try Data(contentsOf: url) == before)
        try PipelineTechniqueDecision.record(change, phase: "render", dataRoot: current.root, input: user)
        let state = try #require(try ProductionTechniqueStoreV1.load(dataRoot: current.root))
        #expect(state.decisions.map(\.status) == [.assumed, .confirmed])
        #expect(state.current?.technique == .masterStyleBlock && state.current?.changesTechnique == true)
        #expect(state.current?.answer?.answer == direction)
        var replay = change
        replay["technique"] = "A"
        #expect(throws: ProductionKnowledgeErrorV1.self) {
            try PipelineTechniqueDecision.record(replay, phase: "render", dataRoot: current.root, input: user)
        }
    }

    @Test func aTechniqueChangeMakesCompiledPromptInputsStale() async throws {
        let current = try project()
        defer { try? FileManager.default.removeItem(at: current.home) }
        #expect(try await PromptComposer.inputFingerprint(projectDir: current.home)
            == expectedCompilerInputs(technique: nil))

        try PipelineTechniqueDecision.record(recommendation, phase: "treatment", dataRoot: current.root, input: nil)
        let assumed = try await PromptComposer.inputFingerprint(projectDir: current.home)
        #expect(try assumed == expectedCompilerInputs(technique: "B"))

        let keep = "Keep the camera and lighting consistent."
        var confirmed = recommendation
        confirmed["userDirection"] = keep
        try PipelineTechniqueDecision.record(confirmed, phase: "treatment", dataRoot: current.root,
                                             input: AgentMessage(role: .user, blocks: [.text(keep)]))
        #expect(try await PromptComposer.inputFingerprint(projectDir: current.home) == assumed)

        let direction = "The look drifts between shots."
        try PipelineTechniqueDecision.record(["technique": "C", "reason": "Keep the painted texture.", "userDirection": direction],
            phase: "shotlist", dataRoot: current.root, input: AgentMessage(role: .user, blocks: [.text(direction)]))
        let changed = try await PromptComposer.inputFingerprint(projectDir: current.home)
        #expect(changed != assumed)
        #expect(try changed == expectedCompilerInputs(technique: "C"))
    }
}
