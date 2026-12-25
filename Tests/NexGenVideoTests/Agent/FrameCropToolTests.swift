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
}
