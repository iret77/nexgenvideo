import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine

/// Hard gates: a tool that does a phase's WORK is refused until every earlier phase's gate is approved,
/// so the agent can't run the analysis / draft the brief while an earlier gate is still open.
@MainActor
@Suite("Hard gates")
struct HardGateTests {

    @Test("advancingPhase maps work tools to their phase and leaves read-only / control tools ungated")
    func advancingPhaseMapping() {
        #expect(ToolName.runPhase.advancingPhase(args: ["phase": "analysis"]) == "analysis")
        #expect(ToolName.runPhase.advancingPhase(args: [:]) == nil)          // no phase → tool validates it
        #expect(ToolName.attachSong.advancingPhase(args: [:]) == "analysis")
        #expect(ToolName.recordAffect.advancingPhase(args: [:]) == "brief")
        #expect(ToolName.writeAnalysisInterpretation.advancingPhase(args: [:]) == "analysis")
        #expect(ToolName.writeBrief.advancingPhase(args: [:]) == "brief")
        #expect(ToolName.writeProductionDesign.advancingPhase(args: [:]) == "production_design")
        #expect(ToolName.writeTreatment.advancingPhase(args: [:]) == "treatment")
        #expect(ToolName.writeStoryboard.advancingPhase(args: [:]) == "storyboard")
        #expect(ToolName.writeBible.advancingPhase(args: [:]) == "bible")
        #expect(ToolName.writeShotlist.advancingPhase(args: [:]) == "shotlist")
        #expect(ToolName.runSanity.advancingPhase(args: [:]) == "sanity")
        #expect(ToolName.extractScene3dPovs.advancingPhase(args: [:]) == "bible")
        #expect(ToolName.saveFrameAudit.advancingPhase(args: [:]) == "frames")
        #expect(ToolName.nextRenderShot.advancingPhase(args: ["phase": "frames"]) == "frames")
        #expect(ToolName.recordRender.advancingPhase(args: ["phase": "frames"]) == "frames")
        #expect(ToolName.recordRender.advancingPhase(args: ["phase": "final"]) == "render")
        #expect(ToolName.assembleTimeline.advancingPhase(args: [:]) == "render")
        #expect(ToolName.generateImage.usesCurrentPipelinePhase)
        #expect(ToolName.copyProjectFile.usesCurrentPipelinePhase)
        // Never gated: read-only, the approval tools themselves, init, and the backward rewind.
        #expect(ToolName.getProjectState.advancingPhase(args: [:]) == nil)
        #expect(ToolName.approveGate.advancingPhase(args: [:]) == nil)
        #expect(ToolName.initProject.advancingPhase(args: [:]) == nil)
        #expect(ToolName.rewind.advancingPhase(args: [:]) == nil)
    }

    @Test("only canonical artifact writers can capture phase lineage")
    func phaseMutationClassification() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)

        #expect(
            ToolName.writeBrief.writesPhaseArtifact(
                args: [:],
                dataRoot: root
            )
        )
        #expect(
            ToolName.recordRender.writesPhaseArtifact(
                args: ["phase": "final"],
                dataRoot: root
            )
        )
        #expect(
            !ToolName.assembleTimeline.writesPhaseArtifact(
                args: [:],
                dataRoot: root
            )
        )
        #expect(
            ToolName.attachSong.invalidatesPhaseState(
                args: [:],
                dataRoot: root
            )
        )
        #expect(
            !ToolName.attachSong.writesPhaseArtifact(
                args: [:],
                dataRoot: root
            )
        )
        #expect(
            ToolName.recordAffect.invalidatesPhaseState(
                args: [:],
                dataRoot: root
            )
        )
        #expect(
            !ToolName.recordAffect.writesPhaseArtifact(
                args: [:],
                dataRoot: root
            )
        )
    }

    private func scaffold(
        phaseMutationRecorder: @escaping ToolExecutor.PhaseMutationRecorder = ToolExecutor.defaultPhaseMutationRecorder
    ) throws -> (ToolHarness, URL, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("hard-gate-\(UUID().uuidString)", isDirectory: true)
        let home = tmp.appendingPathComponent("proj", isDirectory: true)
        let saved = try ProjectScaffold.initProject(home: home, name: "demo", mode: .section)
        try CurrentMusicvideoFixture.activate(at: home)
        let harness = ToolHarness(
            enforceHardGates: true,
            phaseMutationRecorder: phaseMutationRecorder
        )
        let dataRoot = try harness.openProject(dataRoot: saved)
        _ = try CurrentMusicvideoFixture.seedAnalysis(dataRoot: dataRoot)
        return (harness, dataRoot, tmp)
    }

    private let brief: [String: Any] = [
        "mission": "single_release", "target_platform": "YouTube", "aspect_ratio": "16:9",
        "project_mode": "section", "concept_type": "abstract", "visual_medium": "live_action_realistic",
        "figures": "none", "lyrics_integration": "metaphorical",
    ]

    /// Runs one writer call as the in-app agent and returns its result with the state the host showed for it.
    private func write(_ name: String, _ args: [String: Any], editor: EditorViewModel,
                       executor: ToolExecutor) async throws -> (result: ToolResult, state: AgentHostStateRecord?) {
        editor.agentService.newChat()
        let sessionID = try #require(editor.agentService.currentSessionId)
        editor.agentService.messages = [AgentMessage(
            role: .assistant,
            blocks: [.toolUse(id: "writer", name: name, inputJSON: "{}")]
        )]
        let result = await executor.execute(
            name: name, args: args, origin: .inAppChat(sessionID: sessionID), toolUseID: "writer"
        )
        return (result, editor.agentService.messages.flatMap(\.hostStateRecords).last)
    }

    @Test("work on a later phase is refused as the agent's own mistake")
    func laterPhaseIsAnAgentCorrection() async throws {
        let (h, _, cleanup) = try scaffold()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let blocked = try await write("write_brief", brief, editor: h.editor, executor: h.executor)
        #expect(blocked.result.isError)
        #expect(ToolHarness.textOf(blocked.result).contains("\"project_init\" is the current phase"))
        #expect(blocked.state == nil)

        _ = try await h.runGateOK("approve_gate", args: ["phase": "project_init"])
        let after = try await write("write_brief", brief, editor: h.editor, executor: h.executor)
        #expect(after.result.isError)
        #expect(ToolHarness.textOf(after.result).contains("\"analysis\" is the current phase"))
    }

    @Test("a changed approved source asks the user to review it instead of the agent to correct its call")
    func changedApprovedSourceNeedsReview() async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(stopBeforeBrief: true)
        defer {
            context.document.close()
            context.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: context.packageURL)
        }
        let song = try #require(AudioProjectLayout.songFiles(dataRoot: context.dataRoot).first)
        try Data("another song".utf8).write(to: song)
        let blocked = try await write("write_brief", brief, editor: context.editor, executor: context.executor)
        #expect(blocked.result.isError)
        #expect(blocked.state?.state == .writeBlocked)
        #expect(blocked.state?.action == .reviewChangedSource)
    }

    @Test("written bytes remain explicit when phase mutation recording fails")
    func phaseRecordFailureIsNotApprovalReady() async throws {
        let (h, dataRoot, cleanup) = try scaffold { _, _, _, _, _, _, _ in
            throw ToolError("injected phase record failure")
        }
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        _ = try await h.runGateOK("approve_gate", args: ["phase": "project_init"])
        let analysis = dataRoot.appendingPathComponent("analysis/song.json")
        let before = try Data(contentsOf: analysis)
        let written = try await write("write_analysis_interpretation", [
            "tempo_multiplier": 1.0,
            "section_labels": [
                ["index": 0, "label": "intro", "confidence": 0.9],
                ["index": 1, "label": "verse", "confidence": 0.9],
            ],
            "anomalies": [],
            "overall_character": "Measured pulse with a clear opening and development.",
        ], editor: h.editor, executor: h.executor)

        #expect(written.result.isError)
        #expect(ToolHarness.textOf(written.result).contains("bytes were written"))
        #expect(try Data(contentsOf: analysis) != before)
        #expect(written.state?.state == .persistedPhaseRecordFailed)
        #expect(written.state?.action == .agentCorrection)
    }
}
