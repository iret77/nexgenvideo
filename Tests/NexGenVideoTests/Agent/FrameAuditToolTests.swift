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
            ("missing required standard keys: gaze", "clean", { $0["gaze"] = nil }),
            ("needs a concrete image observation", "clean", { $0["framing"]?["observed"] = "  " }),
            ("needs a reason why it is not applicable", "clean", { $0["framing"]?["status"] = "n/a" }),
        ]
        for refusal in refusals {
            let result = try await fixture.audit(shotID: shotID, image: image, overall: refusal.overall, change: refusal.change)
            #expect(result.isError)
            #expect(ToolHarness.textOf(result).contains(refusal.reason), "\(ToolHarness.textOf(result))")
        }
        let unknown = try await fixture.audit(shotID: "invented", image: image)
        #expect(unknown.isError)
        #expect(ToolHarness.textOf(unknown).contains("no audited image at the requested boundary"))
        #expect(try await fixture.object("get_frame_audit", ["shot_id": shotID])["exists"] as? Bool == false)

        let saved = try await fixture.audit(shotID: shotID, image: image) { $0["character_count"]?["expected"] = "999" }
        #expect(!saved.isError, "\(ToolHarness.textOf(saved))")
        let stored = try await fixture.object("get_frame_audit", ["shot_id": shotID])
        #expect(stored["verdict"] as? String == "APPROVE")
        let digest = try FileDigest.sha256(of: image.url)
        #expect(stored["render_sha256"] as? String == digest)
        let checks = try #require(stored["checks"] as? [String: [String: Any]])
        for key in standardAuditCheckKeys { #expect(checks[key]?["expected"] as? String == expected[key], "\(key)") }
    }

    @Test("only a new image raises the attempt counter, and a saved audit outlives an unreadable plan")
    func attemptsAndSavedAudit() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: fixture.root)
        let shotID = try #require(projection.shots.first?.id)
        let image = try fixture.addImage(width: 320, name: "attempt.png")
        func attempt() async throws -> Int? {
            let result = try await fixture.audit(shotID: shotID, image: image, overall: "blocking") {
                $0["framing"]?["status"] = "blocking"
            }
            #expect(!result.isError, "\(ToolHarness.textOf(result))")
            let stored = try await fixture.object("get_frame_audit", ["shot_id": shotID])
            #expect(stored["verdict"] as? String == "RERENDER")
            return stored["auto_rerender_attempt"] as? Int
        }
        #expect(try await attempt() == 0)
        #expect(try await attempt() == 0)
        try ProductionFramesFixture.writeImage(width: 480, to: image.url)
        #expect(try await attempt() == 1)

        let plan = fixture.root.appendingPathComponent(ProductionPlanProjectionV1.versionPath(projection.header.revision))
        try Data("unreadable plan".utf8).write(to: plan)
        let kept = try await fixture.object("get_frame_audit", ["shot_id": shotID])
        #expect(kept["exists"] as? Bool == true)
        #expect(kept["auto_rerender_attempt"] as? Int == 1)
        #expect(kept["current_expected_available"] as? Bool == false)
    }
}
