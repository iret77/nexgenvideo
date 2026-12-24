import AppKit
import Foundation
import NexGenEngine

@MainActor
final class ProductionV2GenerationAcceptance {
    let simulator: OwnerFlowData.Simulator
    private(set) var nativeBatchApprovals: [Bool] = []
    var route: OwnerFlowData.Route { simulator.route }
    var session: URLSession { simulator.session }
    var catalog: ModelCatalog { route.catalog }
    var activation: ProviderActivation { route.activation }
    var modelID: String { route.modelID }
    var candidates: [CatalogProductionRouteCandidate] { route.candidates }

    init(modelID: String = "bytedance/seedance-2.5/reference-to-video", catalog: ModelCatalog = ModelCatalog()) throws {
        guard WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested else { throw GateBlocked("The HTTP simulator requires explicit native UI acceptance.") }
        simulator = OwnerFlowData.Simulator(route: try OwnerFlowData.Route(modelID: modelID, catalog: catalog))
    }

    func close() { simulator.close() }

    func discoverImages(driver: ProductionVisualSourcesDriver) async throws {
        let evidence = try await ManualGenerationDiscovery.images(session: session, catalog: catalog)
        try driver.record("actual image catalog via isolated HTTP", fields: evidence)
    }

    func executor(editor: EditorViewModel) -> ToolExecutor { route.executor(editor: editor) }

    func configure(editor: EditorViewModel) { simulator.configure(editor: editor) }

    func proposal(context: ProductionPlanningAcceptanceFixture.Context, timingAudio: Bool = false,
                  frameBoundaries: Bool = false) async throws -> PipelineProductionPlanWriter.ShotProposal {
        try await OwnerFlowData.generatedShot(context: context, route: route, timingAudio: timingAudio, frameBoundaries: frameBoundaries)
    }

    func render(context: ProductionPlanningAcceptanceFixture.Context, sourceVideo: URL,
                driver: ProductionVisualSourcesDriver, timingAudio: Bool = false) async throws -> String {
        let editor = context.editor, window = driver.window
        guard let sessionID = editor.agentService.currentSessionId else { throw GateBlocked("The actual acceptance document has no recording-runtime session.") }
        let take = try await OwnerFlowData.generateTake(context: context, simulator: simulator, sourceVideo: sourceVideo,
            timingAudio: timingAudio, origin: .inAppChat(sessionID: sessionID)) { batchID, ready in
            try await driver.wait("actual generation package awaits native approval") { driver.state("generation-batch.approve", in: window) == true }
            try ready()
            try await driver.reveal("generation-batch.approve", in: window)
            try driver.visible(["generation-batch.decline", "generation-batch.approve", "generation-batch.cost"], in: window)
            try driver.capture("generation-unapproved-exact-inputs", target: window)
            try await driver.click("generation-batch.approve", in: window)
            try await driver.wait("native-approved HTTP output completed", seconds: 60) {
                guard let home = editor.workingRoot, let value = try? GenerationBatchStore.load(id: batchID, home: home),
                      let state = value.journal.executions.first?.state else { return false }
                return [.complete, .blocked, .failed, .canceled].contains(state)
                    && editor.generationBatchCoordinator.activeBatchID == nil && !editor.agentService.isStreaming
            }
        }
        nativeBatchApprovals.append(take.approvedNatively)
        try driver.record("inspected direction bound to submission", fields: ["shotID": take.shotID,
            "reviewFingerprint": take.reviewFingerprint, "promptSHA256": take.promptSHA256])
        if let audio = take.timingAudio {
            try driver.record("real performance timing audio uploaded", fields: ["shotID": take.shotID,
                "audioSHA256": audio.sha256, "byteCount": audio.byteCount, "modeID": audio.modeID,
                "semanticJobID": audio.semanticJobID, "nativeBatchApproved": take.approvedNatively])
        }
        if let musicArc = take.musicArc {
            try driver.record("actual Music Video visual arc compiled", fields: ["sectionID": musicArc.sectionID,
                "visualFunction": musicArc.visualFunction, "changeExplanation": musicArc.changeExplanation,
                "compiledSHA256": take.promptSHA256, "providerPromptMatched": true])
        }
        try driver.record("real HTTP generation approved natively", fields: ["takeID": take.takeID, "batchID": take.batchID,
            "packageSHA256": take.packageID, "outputSHA256": take.outputSHA256,
            "promptSHA256": take.promptSHA256, "providerRequests": take.providerRequests])
        return take.takeID
    }
}
