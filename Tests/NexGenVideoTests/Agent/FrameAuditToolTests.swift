import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// `save_frame_audit` / `get_frame_audit` on a production project in Frames: the plan supplies every expectation,
/// the agent supplies observations, and the host owns the image hash and the attempt counter.
@MainActor
@Suite("Frame audit tools", .serialized)
struct FrameAuditToolTests {
    @Test("the plan supplies the expectations and incomplete or contradictory findings are refused")
    func auditRules() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let shotID = try #require(ProductionPlanningLineageV2.projection(dataRoot: fixture.root).shots.first?.id)
        let image = try fixture.addImage(width: 320, name: "observed.png")
        let absent = try await fixture.object("get_frame_audit", ["shot_id": shotID, "role": "start"])
        #expect(absent["exists"] as? Bool == false)
        let expected = try #require(absent["current_expected"] as? [String: String])

        let refusals: [(reason: String, overall: String, change: (inout [String: [String: String]]) -> Void)] = [
            ("must match the most severe", "clean", { $0["framing"]?["status"] = "blocking" }),
            ("missing required field 'gaze'", "clean", { $0["gaze"] = nil }),
            ("needs a concrete image observation", "clean", { $0["framing"]?["observed"] = "  " }),
            ("needs a reason why it is not applicable", "clean", { $0["framing"]?["status"] = "n/a" }),
        ]
        for refusal in refusals {
            let result = try await fixture.audit(shotID: shotID, image: image, overall: refusal.overall, change: refusal.change)
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains(refusal.reason), "\(ToolHarness.textOf(result))")
        }
        let path = FrameInventory.relativePath(of: image.url, to: fixture.home)
        let args: [String: Any] = ["shot_id": shotID, "auditor": "fixture observer", "overall": "clean", "checks": [String: Any](),
            "path": path]
        #expect(ToolHarness.textOf(await fixture.call("save_frame_audit", args)).contains("observation_receipt"))
        let other = try fixture.addImage(width: 480, name: "other.png")
        let unseen = try await fixture.audit(shotID: shotID, image: other, path: path)
        #expect(unseen.isError)
        #expect(ToolHarness.textOf(unseen).contains("Inspect this project's current image again"))
        let unknown = try await fixture.audit(shotID: "invented", image: image)
        #expect(unknown.isError)
        #expect(ToolHarness.textOf(unknown).contains("no audited image at the requested boundary"))
        #expect(try await fixture.object("get_frame_audit", ["shot_id": shotID, "path": path])["exists"] as? Bool == false)

        let saved = try await fixture.audit(shotID: shotID, image: image) { $0["character_count"]?["expected"] = "999" }
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")
        let unaudited = FrameInventory.relativePath(of: other.url, to: fixture.home)
        #expect(try await fixture.object("get_frame_audit", ["shot_id": shotID, "path": unaudited])["exists"] as? Bool == false)
        let stored = try await fixture.object("get_frame_audit", ["shot_id": shotID, "path": path])
        #expect(stored["verdict"] as? String == "APPROVE")
        let digest = try FileDigest.sha256(of: image.url)
        #expect(stored["render_sha256"] as? String == digest)
        let checks = try #require(stored["checks"] as? [String: [String: Any]])
        for key in standardAuditCheckKeys { #expect(checks[key]?["expected"] as? String == expected[key], "\(key)") }
    }

    @Test("recording a frame leaves its phase change to the writer")
    func recordingWritesOnePhaseChange() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let image = try await fixture.generateNextImage(width: 320)
        var phases: [String] = []
        let executor = ToolExecutor(editor: fixture.editor, phaseMutationRecorder: { _, phase, _, _, _, _, _ in phases.append(phase) })
        let revision = fixture.editor.engineStateRevision
        let lineageURL = fixture.root.appendingPathComponent(PipelineLayout.lineageFile)
        let before = try? Data(contentsOf: lineageURL)
        let recorded = await executor.execute(name: "record_render",
            args: ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        #expect(!recorded.isError, "\(ToolHarness.textOf(recorded))")
        #expect(phases.isEmpty)
        #expect(try Data(contentsOf: lineageURL) != before)
        #expect(fixture.editor.engineStateRevision > revision)
    }

    @Test("the same picture in two files keeps two audits, and a repeat rests on the one of the frame recorded from its result")
    func samePictureInTwoFiles() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let image = try await fixture.generateNextImage(width: 320), root = fixture.root
        let recorded = try await fixture.object("record_render", ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        let output = try #require(recorded["output"] as? String)
        let found = try await fixture.audit(shotID: image.shotID, image: image.asset, path: output, overall: "blocking") {
            $0["framing"]?["status"] = "blocking"
        }
        #expect(!found.isError, "\(ToolHarness.textOf(found))")

        let history = try #require(await GenerationRunHistory.load(editor: fixture.editor))
        let target = GenerationRetakeTarget.frame(shotID: image.shotID, role: "start")
        var next = try #require(image.asset.generationInput)
        next.retake = GenerationRetake(previousAssetID: image.asset.id, previousSHA256: try FileDigest.sha256(of: image.asset.url), cause: .chance,
            finding: "The framing is too tight.", change: nil)
        func asks() -> Bool {
            GenerationRetake.needUserDecision([(target: target, plan: next.promptShotFingerprint, retake: next.retake)], history: history)
        }
        try GenerationRetake.requireChecked(target: target, input: next, history: history)
        #expect(!asks())

        let audit = try #require(try loadFrameAudit(dataRoot: root, shotId: image.shotID, frame: FrameEntry(role: "start", path: output)))
        try FrameAuditAcceptanceStoreV1.accept(audit: audit, expectedSnapshot: FrameAuditAcceptanceStoreV1.snapshot(audit: audit, dataRoot: root),
            reason: "The tight framing works.", dataRoot: root)
        let original = try await fixture.audit(shotID: image.shotID, image: image.asset)
        #expect(!original.isError, "\(ToolHarness.textOf(original))")
        #expect(try ProductionPlanFramesV1.requireApprovableFrame(shotID: image.shotID, role: "start", path: output, style: nil, dataRoot: root) == audit)
        #expect(asks())
    }

    @Test("every audited correction raises the attempt counter, and a saved audit outlives an unreadable plan")
    func attemptsAndSavedAudit() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: fixture.root)
        let shotID = try #require(projection.shots.first?.id)
        func render(_ name: String, width: Int, minute: Double) throws -> MediaAsset {
            var input = GenerationInput(prompt: "A marker.", model: "fixture-image", duration: 0, aspectRatio: "16:9")
            input.promptShotId = shotID; input.promptShotFingerprint = "plan"
            let image = try fixture.addImage(width: width, name: name + ".png", input: input)
            fixture.editor.recordFixtureRun(of: image, minute: minute)
            return image
        }
        func audit(_ image: MediaAsset) async throws -> [String: Any] {
            let result = try await fixture.audit(shotID: shotID, image: image, overall: "blocking") {
                $0["framing"]?["status"] = "blocking"
            }
            #expect(!result.isError, "\(ToolHarness.textOf(result))")
            return try await saved(image)
        }
        func saved(_ image: MediaAsset) async throws -> [String: Any] {
            try await fixture.object("get_frame_audit", ["shot_id": shotID, "path": FrameInventory.relativePath(of: image.url, to: fixture.home)])
        }
        let image = try render("first", width: 320, minute: 1)
        for _ in 1...2 {
            let first = try await audit(image)
            #expect(first["verdict"] as? String == "RERENDER")
            #expect(first["auto_rerender_attempt"] as? Int == 0)
        }
        let second = try render("second", width: 480, minute: 2)
        #expect(try await audit(second)["auto_rerender_attempt"] as? Int == 1)
        // An unaudited result is no correction round, and the first picture keeps its count after later runs.
        _ = try render("unaudited", width: 400, minute: 2.5)
        #expect(try await audit(image)["auto_rerender_attempt"] as? Int == 0)
        let newest = try render("third", width: 640, minute: 3)
        let third = try await audit(newest)
        #expect(third["auto_rerender_attempt"] as? Int == 2)
        #expect(third["verdict"] as? String == "USER_DECIDES")
        #expect(try await saved(image)["auto_rerender_attempt"] as? Int == 0)
        // Going back to the first picture is one more round.
        #expect(try await audit(render("fourth", width: 320, minute: 4))["auto_rerender_attempt"] as? Int == 3)

        let plan = fixture.root.appendingPathComponent(ProductionPlanProjectionV1.versionPath(projection.header.revision))
        try Data("unreadable plan".utf8).write(to: plan)
        let kept = try await saved(newest)
        #expect(kept["exists"] as? Bool == true)
        #expect(kept["auto_rerender_attempt"] as? Int == 2)
        #expect(kept["current_expected_available"] as? Bool == false)
    }
}
