import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("No paid production content before the approved Bible")
struct ProductionBibleGateTests {
    private typealias Fixture = ProductionPlanningAcceptanceFixture
    private static let sketchTools: [ToolName] = [.compileStoryboardSketch, .assignStoryboardSketch, .generateImage, .prepareGenerationBatch]

    private func guardedPhase(_ tool: ToolName, _ context: Fixture.Context) throws -> String? {
        let editor = context.editor
        return try editor.pipelineAgentHarness.guardCurrentPhaseWork(tool: tool, dataRoot: context.dataRoot,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract)
    }

    private func refusal(_ tool: ToolName, _ context: Fixture.Context) -> String? {
        do { _ = try guardedPhase(tool, context); return nil }
        catch let error as ToolError { return error.message }
        catch { return "unexpected error: \(error)" }
    }

    @Test func storyboardApprovesWithoutSketchesAndGenerationWaitsForTheNamedAnchor() async throws {
        let context = try await Fixture.makeScript()
        defer { context.document.close() }
        let scenes: [ScriptV1.Scene] = [
            .init(id: "red", title: "Red circle", adaptation: "One quiet crossing.",
                events: [.init(id: "event-red", action: "A courier crosses a pale street.", treatmentBeatIDs: ["beat-red"])]),
            .init(id: "blue", title: "Blue square", adaptation: "One quiet pause.",
                events: [.init(id: "event-blue", action: "The courier rests beside a blue door.", treatmentBeatIDs: ["beat-blue"])]),
        ]
        try await Fixture.run("write_script", args: ["origin": "agentRevision", "summary": "Two quiet moments.",
            "scenes": try Fixture.object(scenes)], in: context)
        try await Fixture.approve("script", in: context)
        let board = try await Fixture.writeStoryboard(in: context)
        let shot = try #require(board.timing.shots.first)
        let moment = try #require(shot.moments.first)
        #expect(board.timing.shots.flatMap(\.moments).allSatisfy { $0.asset == nil })
        for tool in Self.sketchTools + [.generateVideo] {
            #expect(refusal(tool, context)?.contains("locked until the Bible is approved") == true, "\(tool.rawValue) in Storyboard")
        }
        let compile = await context.executor.execute(name: "compile_storyboard_sketch", args: ["shot_id": shot.id,
            "moment_id": moment.id, "model": "fal-ai/flux/schnell", "expected_fingerprint": board.fingerprint])
        #expect(compile.isError)
        #expect(ToolHarness.textOf(compile).contains("locked until the Bible is approved"))

        try await Fixture.approve("storyboard", in: context)
        #expect(context.editor.projectState?.nextPhaseName == "shot_planning")
        let intents = board.timing.shots.map { planned in
            ShotPlanningDraftV1.ShotIntent(shotID: planned.id, sourceMode: .generated,
                camera: .init(framing: planned.framing, movement: .static),
                obligations: [.init(id: "courier", kind: .characterIdentity, subject: "Courier",
                    requirement: "Keep the same courier in every shot.", required: true)])
        }
        try await Fixture.run("write_shot_planning_draft", args: ["origin": "agentProposal", "shots": try Fixture.object(intents),
            "continuity": try Fixture.object(Fixture.emptyContinuity(intents))], in: context)
        #expect(refusal(.generateImage, context)?.contains("Courier (character, not in the Bible)") == true)
        try await Fixture.approve("shot_planning", in: context)

        // The Bible phase makes the anchors; everything else still waits and names what is missing.
        #expect(try guardedPhase(.generateImage, context) == "bible")
        #expect(refusal(.generateVideo, context)?.contains("Courier (character, not in the Bible)") == true)
        #expect(refusal(.compileStoryboardSketch, context)?.contains("locked until the Bible is approved") == true)
        try await Fixture.writeBible(in: context)
        await #expect(throws: (any Error).self) { try await Fixture.approve("bible", in: context) }
        #expect(context.editor.projectState?.nextPhaseName == "bible")
    }

    @Test func theSketchPassChecksAnUnchangedBibleOnce() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let editor = context.editor, harness = editor.pipelineAgentHarness, root = context.dataRoot
        // The approved look reference lies beside the pipeline folder, where a project path resolves too.
        let look = "production_design/refs/lighting.png", beside = FrameInventory.projectHome(of: root).appendingPathComponent(look)
        try FileManager.default.createDirectory(at: beside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appendingPathComponent(look), to: beside)
        harness.reset()
        try await harness.prepareApprovedBible(tool: .prepareGenerationBatch, dataRoot: root, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract)
        let prepared = try #require(harness.bibleCheck)
        for tool in Self.sketchTools {
            #expect(try guardedPhase(tool, context) == "shotlist")
            #expect(harness.bibleCheck === prepared, "\(tool.rawValue) checked the unchanged Bible again")
        }

        let url = try ProjectLocalFile.resolve(look, dataRoot: root)
        #expect(!url.path.hasPrefix(root.standardizedFileURL.path + "/"))
        let bytes = try Data(contentsOf: url)
        try Data("changed".utf8).write(to: url)
        // A step that just confirmed the Bible does not read its files again.
        #expect(try harness.guardCurrentPhaseWork(tool: .generateImage, dataRoot: root, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract, confirmed: prepared) == "shotlist")
        #expect(refusal(.generateImage, context) != nil)
        #expect(harness.bibleCheck == nil)
        // The check away from the main actor passes its finding on.
        await #expect { try await harness.prepareApprovedBible(tool: .generateImage, dataRoot: root, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract) } throws: { ($0 as? ToolError)?.kind == .reviewChangedSource }
        #expect(harness.bibleCheck == nil)
        try bytes.write(to: url)
        #expect(try guardedPhase(.generateImage, context) == "shotlist")
        #expect(harness.bibleCheck != nil && harness.bibleCheck !== prepared)
    }

    @Test func sketchPassFollowsTheBibleKeepsApprovalsAndCompletesTheShotList() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        #expect(context.editor.projectState?.nextPhaseName == "shotlist")
        for tool in Self.sketchTools { #expect(try guardedPhase(tool, context) == "shotlist") }
        #expect(refusal(.generateVideo, context) != nil)
        await #expect(throws: (any Error).self) { try await Fixture.approve("shotlist", in: context) }
        let before = try PlanningWriterIO.storyboard(dataRoot: root)
        do {
            try PipelineStoryboardSketchAssignments.requireComplete(dataRoot: root)
            Issue.record("A Shot List without sketches passed")
        } catch let error as PipelineStoryboardSketchAssignments.Incomplete {
            #expect(error.openMoments == ["Shot 1, Moment 1", "Shot 2, Moment 1"])
        }

        let gates = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile))
        let lineage = try Data(contentsOf: root.appendingPathComponent(PipelineLayout.lineageFile))
        _ = try await Fixture.attachSketches(in: context)
        #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.gatesFile)) == gates)
        #expect(try Data(contentsOf: root.appendingPathComponent(PipelineLayout.lineageFile)) == lineage)
        #expect(try PlanningWriterIO.storyboard(dataRoot: root) == before)
        let sketched = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(sketched.fingerprint == before.fingerprint)
        #expect(sketched.sketchProblems.isEmpty)
        #expect(sketched.timing.shots.flatMap(\.moments).allSatisfy { $0.asset != nil })
        let workflow = try HostWorkflowKey.core(.current)
        for phase in ["storyboard", "shot_planning", "bible"] {
            let registry = PackCatalog.registry(activePack: nil)
            try PipelineGateEvidenceValidator.requireCurrent(phase: phase, dataRoot: root,
                requirement: PhaseContractRuntime.gateRequirement(workflow: workflow, phase: phase, registry: registry), workflow: workflow)
        }

        let moment = try #require(sketched.timing.shots.first?.moments.first)
        #expect(throws: GateBlocked.self) {
            try PipelineStoryboardSketchAssignments.requireGeneratedReplacement(sketched, momentID: moment.id, dataRoot: root)
        }
        let image = root.appendingPathComponent(try #require(moment.asset).image.path)
        let bytes = try Data(contentsOf: image)
        try Data("changed".utf8).write(to: image)
        #expect(throws: PipelineStoryboardSketchAssignments.Incomplete.self) {
            try PipelineStoryboardSketchAssignments.requireComplete(dataRoot: root)
        }
        // A damaged image the user chose is chosen again by the user, never replaced by a paid sketch.
        let damaged = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(damaged.sketchProblems[moment.id] != nil)
        #expect(throws: GateBlocked.self) {
            try PipelineStoryboardSketchAssignments.requireGeneratedReplacement(damaged, momentID: moment.id, dataRoot: root)
        }
        try bytes.write(to: image)
        try await Fixture.approve("shotlist", in: context)
        #expect(context.editor.projectState?.nextPhaseName == "sanity")
    }
}
