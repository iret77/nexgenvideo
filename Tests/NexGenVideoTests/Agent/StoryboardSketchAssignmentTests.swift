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

    private func access(_ context: Fixture.Context) throws -> PipelinePlanningWriteAccess {
        try .init(dataRoot: context.dataRoot, declaration: .init(packName: context.editor.declaredPluginName,
            binding: context.editor.declaredPluginBinding, productionContract: context.editor.declaredProductionContract), phase: "shotlist")
    }

    @Test func anAssignmentRecordThatCannotBeReadIsKeptAsideAndDoesNotBlockTheNextChoice() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot, files = FileManager.default
        let shot = try #require(PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots.first)
        // A folder in the record's place exists but yields no bytes, like a file with a read error.
        let record = root.appendingPathComponent(PipelineStoryboardSketchAssignments.path)
        try files.createDirectory(at: record, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: record.appendingPathComponent("content"))

        let after = try await choose("moment-1", shotID: shot.id, index: 0, in: context)
        #expect(after.timing.shots[0].moments[0].asset != nil)
        #expect(after.sketchProblems.isEmpty)
        let kept = try files.contentsOfDirectory(atPath: root.appendingPathComponent("storyboard").path)
            .filter { $0.hasPrefix("sketch-assignments.unreadable-") }
        #expect(kept.count == 1)
        let content = try root.appendingPathComponent("storyboard").appendingPathComponent(#require(kept.first)).appendingPathComponent("content")
        #expect(try Data(contentsOf: content) == Data("kept".utf8))
    }

    @Test func aFailedAssignmentPutsAnUnreadableRecordBack() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot, files = FileManager.default
        let board = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false)
        let shot = try #require(board.timing.shots.first)
        let record = root.appendingPathComponent(PipelineStoryboardSketchAssignments.path)
        try files.createDirectory(at: record, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: record.appendingPathComponent("content"))
        let missing = CanonicalArtifactReferenceV1(id: "missing", role: "core.storyboard-sketch", path: "storyboard/sketches/missing.png",
            sha256: String(repeating: "c", count: 64))
        #expect(throws: (any Error).self) {
            try PipelineStoryboardSketchAssignments.publish(shotID: shot.id, momentID: "moment-1", asset: .init(image: missing, proof: missing),
                files: [], expectedFingerprint: board.fingerprint, access: access(context))
        }
        #expect(try Data(contentsOf: record.appendingPathComponent("content")) == Data("kept".utf8))
        #expect(try files.contentsOfDirectory(atPath: root.appendingPathComponent("storyboard").path)
            .filter { $0.hasPrefix("sketch-assignments.unreadable-") }.isEmpty)
    }

    @Test func aDamagedImageWithoutItsProofIsNotReplacedUnlessItWasGenerated() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let shot = try #require(PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots.first)
        let chosen = try #require(try await choose("moment-1", shotID: shot.id, index: 0, in: context).timing.shots[0].moments[0].asset)
        try Data("unreadable".utf8).write(to: root.appendingPathComponent(chosen.proof.path))
        let board = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(board.sketchProblems["moment-1"] != nil)
        #expect(PipelineStoryboardSketchAssignments.damagedOrigin(chosen, dataRoot: root) == .unknown)
        #expect(throws: GateBlocked.self) {
            try PipelineStoryboardSketchAssignments.requireGeneratedReplacement(board, momentID: "moment-1", dataRoot: root)
        }
        #expect(try PipelineStoryboardSketchAssignments.agentContext(dataRoot: root).contains("may be the user's own"))

        // The generation receipt a sketch's proof is named after still shows that it was generated.
        let receiptID = String(repeating: "e", count: 64)
        let receipt = PipelineStoryboardSketchGeneration.GenerationReceipt(schema: "storyboard-sketch-generation/v1", projectKey: "demo",
            shotID: shot.id, momentID: "moment-1", intentSHA256: "", framingSHA256: "", selection: chosen.image, outputReceipt: chosen.image,
            image: chosen.image, compiled: chosen.image, inputs: [])
        let url = root.appendingPathComponent("storyboard/sketch-generation-receipts/\(receiptID).v1.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PlanningWriterIO.json(receipt).write(to: url)
        let proof = CanonicalArtifactReferenceV1(id: "sketch-proof-" + receiptID, role: chosen.proof.role, path: chosen.proof.path, sha256: chosen.proof.sha256)
        #expect(PipelineStoryboardSketchAssignments.damagedOrigin(.init(image: chosen.image, proof: proof), dataRoot: root) == .generated)
        let other = CanonicalArtifactReferenceV1(id: "other", role: chosen.image.role, path: chosen.image.path, sha256: String(repeating: "f", count: 64))
        #expect(PipelineStoryboardSketchAssignments.damagedOrigin(.init(image: other, proof: proof), dataRoot: root) == .unknown)
    }

    @Test func oneUnreadableSketchLeavesTheOthersOnTheBoard() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let shots = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots
        _ = try await choose("moment-1", shotID: shots[0].id, index: 0, in: context)
        let board = try await choose("moment-2", shotID: shots[1].id, index: 1, in: context)
        #expect(Set(ProductionPlanningPresentation.sketchImages(board, dataRoot: root).keys) == ["moment-1", "moment-2"])

        // Bytes that match their record but are no image.
        let asset = try #require(board.timing.shots[0].moments[0].asset)
        let text = Data("not an image".utf8), path = "storyboard/sketches/undecodable.png"
        try text.write(to: root.appendingPathComponent(path))
        let undecodable = board.replacingSketches(["moment-1": .init(image: .init(id: asset.image.id, role: asset.image.role, path: path,
            sha256: FileDigest.sha256(of: text)), proof: asset.proof)], proofs: [:], problems: [:])
        let images = ProductionPlanningPresentation.sketchImages(undecodable, dataRoot: root)
        #expect(Set(images.keys) == ["moment-2"])
        let tiles = StoryboardBoardPresentation.groups(undecodable, song: nil, images: Set(images.keys)).flatMap(\.tiles)
        #expect(tiles.map(\.sketch) == [.unavailable, .image])

        // Bytes that changed after the Storyboard was read.
        try text.write(to: root.appendingPathComponent(asset.image.path))
        #expect(Set(ProductionPlanningPresentation.sketchImages(board, dataRoot: root).keys) == ["moment-2"])
    }

    /// An assignment as Build 181 wrote it.
    private func removeRecordedRevision(_ root: URL) throws {
        let url = root.appendingPathComponent(PipelineStoryboardSketchAssignments.path)
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try #require(record["entries"] as? [[String: Any]])
        record["entries"] = entries.map { entry in entry.filter { $0.key != "storyboardRevision" } }
        try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes]).write(to: url)
    }

    @Test(arguments: [false, true])
    func anOwnImageRemovedAfterAStoryboardRewindLeavesTheMomentOpen(withoutRevision: Bool) async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let shot = try #require(PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots.first)
        let assigned = try await choose("moment-1", shotID: shot.id, index: 0, in: context)
        let sketch = try #require(assigned.timing.shots[0].moments[0].asset)
        if withoutRevision { try removeRecordedRevision(root) }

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

    @Test func theBoardShowsAnAssignmentOnlyWhileTheStoryStepsBeneathItStand() async throws {
        let context = try await Fixture.makePromotion(attachingSketches: false)
        defer { context.document.close() }
        let root = context.dataRoot
        let shot = try #require(PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false).timing.shots.first)
        let assigned = try await choose("moment-1", shotID: shot.id, index: 0, in: context)
        #expect(assigned.timing.shots[0].moments[0].asset != nil)

        let url = root.appendingPathComponent(PipelineStoryboardSketchAssignments.path)
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try #require(record["entries"] as? [[String: Any]])
        record["entries"] = entries.map { $0.merging(["actionsSHA256": String(repeating: "0", count: 64)]) { _, new in new } }
        try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes]).write(to: url)
        let shown = try PlanningWriterIO.sketchedStoryboard(dataRoot: root)
        #expect(shown.timing.shots[0].moments[0].asset == nil)
        #expect(shown.sketchProblems.isEmpty)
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
}
