import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Sketches assigned after the Bible follow their Storyboard moment")
struct StoryboardSketchAssignmentTests {
    private typealias Fixture = ProductionPlanningAcceptanceFixture

    private func choose(_ momentID: String, shotID: String, index: Int, in context: Fixture.Context) async throws -> StoryboardBundleSnapshot {
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("Sketch-\(UUID().uuidString).png")
        try Fixture.imageBytes(index: index).write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        return try await PipelineStoryboardEditor.attachImage(from: image, shotID: shotID, momentID: momentID,
            expectedFingerprint: board.fingerprint, editor: context.editor)
    }

    private func openMoments(_ root: URL) -> [String]? {
        do {
            try PipelineStoryboardSketchAssignments.requireComplete(dataRoot: root)
            return []
        } catch let error as PipelineStoryboardSketchAssignments.Incomplete {
            return error.openMoments
        } catch { return nil }
    }

    @Test func aDamagedAssignmentFileKeepsTheBoardReadableBlocksTheShotListAndLetsTheUserChooseAgain() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let approved = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false)
        let shots = approved.timing.shots
        #expect(shots.flatMap(\.moments).map(\.id) == ["moment-1", "moment-2"])
        _ = try await choose("moment-1", shotID: shots[0].id, index: 0, in: context)
        _ = try await choose("moment-2", shotID: shots[1].id, index: 1, in: context)
        #expect(openMoments(root) == [])

        let damaged = Data("{\"schema\": ".utf8)
        try damaged.write(to: root.appendingPathComponent(PipelineStoryboardSketchAssignments.path))
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(board.fingerprint == approved.fingerprint)
        #expect(Set(board.sketchProblems.keys) == ["moment-1", "moment-2"])
        #expect(openMoments(root) == ["Shot 1, Moment 1", "Shot 2, Moment 1"])

        let after = try await choose("moment-1", shotID: shots[0].id, index: 0, in: context)
        #expect(after.sketchProblems.isEmpty)
        #expect(after.timing.shots[0].moments[0].asset != nil)
        #expect(after.timing.shots[1].moments[0].asset == nil)
        #expect(openMoments(root) == ["Shot 2, Moment 1"])
        let kept = "storyboard/sketch-assignments.unreadable-\(FileDigest.sha256(of: damaged)).json"
        #expect(try Data(contentsOf: root.appendingPathComponent(kept)) == damaged)
    }

    @Test func anOwnImageRemovedAfterAStoryboardRewindLeavesTheMomentOpen() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let shot = try #require(PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots.first)
        let assigned = try await choose("moment-1", shotID: shot.id, index: 0, in: context)
        let sketch = try #require(assigned.timing.shots[0].moments[0].asset)

        let home = try #require(context.editor.workingRoot)
        try NativeGateWriter.rewind(projectDir: home, targetPhase: "storyboard", declaredPack: context.editor.declaredPluginName,
            declaredBinding: context.editor.declaredPluginBinding, declaredProductionContract: context.editor.declaredProductionContract,
            executionCoordinator: context.editor.pipelinePhaseRunCoordinator)
        await context.editor.refreshEngineState()
        #expect(context.editor.projectState?.nextPhaseName == "storyboard")
        // The rewound Storyboard still shows the assigned sketch until the moment gets its own image.
        #expect(try PlanningWriterIO.sketchedStoryboard(dataRoot: root).timing.shots[0].moments[0].asset == sketch)

        let own = try await choose("moment-1", shotID: shot.id, index: 1, in: context)
        let ownImage = try #require(own.timing.shots[0].moments[0].asset)
        #expect(ownImage != sketch)
        #expect(try PlanningWriterIO.sketchedStoryboard(dataRoot: root).timing.shots[0].moments[0].asset == ownImage)

        let removed = try await PipelineStoryboardEditor.apply(.removeSketch(shotID: shot.id, momentID: "moment-1"),
            expectedFingerprint: own.fingerprint, editor: context.editor)
        #expect(removed.timing.shots[0].moments[0].asset == nil)
        let shown = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(shown.timing.shots[0].moments[0].asset == nil)
        #expect(shown.sketchProblems["moment-1"] == nil)
    }

    @Test func renderReviewTakesTheSketchThatReplacedAnEarlierOne() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let shots = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots
        let first = try #require(try await choose("moment-1", shotID: shots[0].id, index: 0, in: context).timing.shots[0].moments[0].asset)
        #expect(try PipelineRenderReviewWriter.storyboardEvidence(dataRoot: root)[shots[0].id] == [first.image, first.proof])

        let second = try #require(try await choose("moment-1", shotID: shots[0].id, index: 1, in: context).timing.shots[0].moments[0].asset)
        #expect(second != first)
        #expect(try PipelineRenderReviewWriter.storyboardEvidence(dataRoot: root)[shots[0].id] == [second.image, second.proof])

        // A sketch whose bytes changed is no basis for a review.
        try Data("changed".utf8).write(to: root.appendingPathComponent(second.image.path))
        #expect(throws: GateBlocked.self) { try PipelineRenderReviewWriter.storyboardEvidence(dataRoot: root) }
    }

    @Test func theFramingNoteNamesThePhaseThatNeedsTheSketch() {
        #expect(StoryboardNativeEditSheet.framingNote(sketchPass: true).contains("before Shot List approval"))
        #expect(StoryboardNativeEditSheet.framingNote(sketchPass: false).contains("before Storyboard approval"))
    }
}
