import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Frames tools follow the current plan", .serialized)
struct FrameCropToolTests {
    @Test("a generated image is cropped, recorded, audited, and refused once its source changed")
    func cropKeepsItsGeneratedSource() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let planned = try ProductionPlanningLineageV2.projection(dataRoot: fixture.root).shots.map(\.id)
        try #require(planned.count == 2)
        let empty = try await fixture.object("get_render_manifest", ["phase": "frames"])
        #expect((empty["shots"] as? [[String: Any]])?.compactMap { $0["shot_id"] as? String } == planned)
        #expect(empty["missing"] as? [String] == planned)

        let first = try await fixture.generateNextImage(width: 640)
        #expect(first.shotID == planned[0])
        let crop = try await fixture.object("crop_to_aspect",
            ["shot_id": first.shotID, "media": first.asset.id, "aspect": "16:9", "anchor": "right"])
        let cropID = try #require(crop["asset_id"] as? String)
        let cropped = try #require(fixture.editor.mediaAssets.first { $0.id.hasPrefix(cropID) })
        let pixels = try FrameRasterizer.loadImage(at: cropped.url)
        #expect(pixels.width == 320 && pixels.height == 180)
        let sourceID = try #require(crop["source_asset_id"] as? String)
        #expect(first.asset.id.hasPrefix(sourceID))
        let nested = await fixture.call("crop_to_aspect", ["shot_id": first.shotID, "media": cropID, "aspect": "1:1"])
        #expect(nested.isError && ToolHarness.textOf(nested).contains("needs an unchanged image generated for shot"))

        let recorded = try await fixture.object("record_render", ["phase": "frames", "shot_id": first.shotID, "output": cropID])
        let output = try #require(recorded["output"] as? String)
        #expect(recorded["status"] as? String == "rendered")
        #expect(try FileDigest.sha256(of: fixture.root.appendingPathComponent(output)) == FileDigest.sha256(of: cropped.url))
        let audit = try await fixture.audit(shotID: first.shotID, image: cropped, path: output)
        #expect(!audit.isError, "\(ToolHarness.textOf(audit))")
        let half = try await fixture.object("get_render_manifest", ["phase": "frames"])
        #expect((half["shots"] as? [[String: Any]])?.compactMap { $0["shot_id"] as? String } == planned)
        #expect(half["missing"] as? [String] == [planned[1]])

        let second = try await fixture.generateNextImage(width: 640)
        #expect(second.shotID == planned[1])
        let stale = try await fixture.object("crop_to_aspect", ["shot_id": second.shotID, "media": second.asset.id, "aspect": "16:9"])
        try ProductionFramesFixture.writeImage(width: 480, to: second.asset.url)
        let refused = await fixture.call("record_render", ["phase": "frames", "shot_id": second.shotID,
            "output": try #require(stale["asset_id"] as? String)])
        #expect(refused.isError)
        #expect(ToolHarness.textOf(refused).contains("The generated image behind this crop changed or is missing."),
            "\(ToolHarness.textOf(refused))")
        let unchanged = try await fixture.object("get_render_manifest", ["phase": "frames"])
        #expect(unchanged["missing"] as? [String] == [planned[1]])
    }

    @Test("the manifest separates what is missing from what no longer checks out")
    func manifestSeparatesMissingFromInvalid() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let shots = try ProductionPlanningLineageV2.projection(dataRoot: fixture.root).shots
        try #require(shots.count == 2)
        let empty = try await fixture.object("get_render_manifest", ["phase": "final"])
        #expect(empty["missing"] as? [String] == shots.map(\.id))
        #expect(empty["invalid"] as? [String] == [])
        #expect(empty["publication_error"] == nil)

        let still = ShotDeliveryModeResolverV1.resolve(shots[0]) == .timelineAnimatedStill
        for path in [still ? PipelineProductionRenderWriter.stillPath(shots[0].id) : PipelineProductionRenderWriter.currentPath(shots[0].id),
                     RenderRecordPublicationV1.artifactPath(phase: "final")] {
            let file = fixture.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("damaged".utf8).write(to: file)
        }
        let damaged = try await fixture.object("get_render_manifest", ["phase": "final"])
        #expect(damaged["missing"] as? [String] == [shots[1].id])
        #expect(damaged["invalid"] as? [String] == [shots[0].id])
        #expect(damaged["publication_error"] is String)
        let rows = try #require(damaged["shots"] as? [[String: Any]])
        #expect(rows.first?["invalid_reason"] is String)
        #expect(rows.last?["status"] as? String == "pending")
    }

    @Test("Frames can be entered again after the plan dropped every end image")
    func droppedEndImagesReconcile() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        for _ in 0..<2 {
            let image = try await fixture.generateNextImage(width: 320)
            _ = try await fixture.object("record_render", ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        }
        let current = try loadFramesManifest(dataRoot: fixture.root)
        try #require(current.shots.count == 2)
        var frames = current
        var ledger = try loadRenderManifest(dataRoot: fixture.root, phase: "frames")
        for shot in current.shots {
            let end = "frames/\(shot.shotId)-end.png"
            try ProductionFramesFixture.writeImage(width: 320, to: fixture.root.appendingPathComponent(end))
            frames = frames.upserting(shotId: shot.shotId, keyframeStrategy: "start_end", frame: .init(role: "end", path: end))
            ledger.entries[shot.shotId]?.output = end
        }
        let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: fixture.home)
        let publication = try PipelineRenderRecordWriter.requireCurrentPublicationIfPresent(dataRoot: fixture.root, phase: "frames")
        _ = try PipelineRenderRecordWriter.publish(manifest: ledger, proof: nil, routingProof: nil, framesManifest: frames,
            replacingShotID: nil, preparedLastFrame: nil, reconciledLastFrames: [:],
            expectedPublicationTransactionID: publication?.transactionID, dataRoot: fixture.root,
            declaredPack: declaration.packName, declaredBinding: declaration.binding,
            declaredProductionContract: declaration.productionContract)

        // The plan asks for start images only.
        let next = try await fixture.object("next_render_shot", ["phase": "frames"])
        #expect(next["done"] as? Bool == true)
        #expect(try loadFramesManifest(dataRoot: fixture.root).shots.map(\.frames) == current.shots.map(\.frames))
        let entries = try loadRenderManifest(dataRoot: fixture.root, phase: "frames").entries
        #expect(current.shots.allSatisfy { entries[$0.shotId]?.output == $0.frames.first?.path })
    }
}
