import Foundation
import Testing
@testable import NexGenEngine
@testable import NexGenVideo
@testable import MusicvideoPlugin

@Suite("Issue 531 host state", .serialized)
struct Issue531ProjectStateTests {
    @Test("historical approval is distinct from current evidence")
    func staleApprovalDecode() throws {
        let snapshot = ProjectStateBuilder.ProjectState(
            project: "demo",
            mode: "beat",
            budgetEur: 50,
            budgetSpentEur: 0,
            budgetRemainingEur: 50,
            phases: [
                ProjectStateBuilder.PhaseStatus(
                    phase: "brief",
                    approved: true,
                    state: .approved,
                    notes: nil
                ),
            ],
            nextPhase: nil
        )
        let dictionary = NativeCockpitReader.stateDictionary(
            snapshot,
            spend: ProjectSpendSnapshot(
                verifiedEur: 0,
                providerCredits: [],
                unknownCostCount: 0,
                inFlightCount: 0,
                legacyGenerationCount: 0
            ),
            approvalEvidence: [
                "brief": NativeCockpitReader.PhaseApprovalEvidence(
                    current: false,
                    blocker: "The Brief lineage changed."
                ),
            ]
        )
        let data = try NativeCockpitReader.serialize(dictionary)
        let decoded = try JSONDecoder().decode(ProjectStateData.self, from: data)
        let phase = try #require(decoded.phases.first)

        #expect(phase.approved)
        #expect(!phase.approvalCurrent)
        #expect(phase.approvalBlocker == "The Brief lineage changed.")
        #expect(decoded.currentApprovalCount == 0)
        #expect(!decoded.isComplete)
        #expect(decoded.progress == 0)
        #expect(decoded.nextPhaseName == nil)
    }

    @Test("approval evidence binds the exact Brief bytes")
    @MainActor
    func hostApprovalEvidenceUsesCurrentLineage() async throws {
        let context = try await CurrentMusicvideoFixture.makeScript(stopBeforeBrief: true)
        defer {
            context.document.close()
            try? FileManager.default.removeItem(at: context.packageURL)
        }
        let root = context.dataRoot
        let binding = try CurrentMusicvideoFixture.binding
        let resolvedWorkflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: root,
            expectedPack: binding, expectedProductionContract: nil)
        let workflow = try #require(resolvedWorkflow)
        try await ProductionPlanningAcceptanceFixture.run("record_affect", args: [
            "detected": [["tag": "meditative", "weight": 1.0]], "basis": "inferred",
            "rationale": "Deterministic test interpretation of the measured track.",
        ], in: context)
        try await ProductionPlanningAcceptanceFixture.run("write_brief", args: [
            "mission": "single_release", "target_platform": "YouTube", "aspect_ratio": "16:9",
            "project_mode": "section", "concept_type": "abstract", "visual_medium": "live_action_realistic",
            "figures": "none", "lyrics_integration": "metaphorical",
        ], in: context)
        try await ProductionPlanningAcceptanceFixture.approve("brief", in: context)
        let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: root,
            order: PhaseContractRuntime.order(workflow: workflow))
        #expect(NativeCockpitReader.phaseApprovalEvidence(snapshot, dataRoot: root,
            activePack: "musicvideo", workflow: workflow)["brief"]?.current == true)

        let briefURL = root.appendingPathComponent(PipelineLayout.briefFile)
        let originalBrief = try Data(contentsOf: briefURL)
        var changedBrief = originalBrief
        changedBrief.append(Data("\n".utf8))
        try changedBrief.write(to: briefURL)
        let stale = NativeCockpitReader.phaseApprovalEvidence(snapshot, dataRoot: root,
            activePack: "musicvideo", workflow: workflow)["brief"]
        #expect(stale?.current == false)
        #expect(stale?.blocker?.isEmpty == false)
        try originalBrief.write(to: briefURL)
        #expect(NativeCockpitReader.phaseApprovalEvidence(snapshot, dataRoot: root,
            activePack: "musicvideo", workflow: workflow)["brief"]?.current == true)
    }
}
