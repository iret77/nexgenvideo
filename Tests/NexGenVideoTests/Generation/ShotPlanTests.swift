import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Places the current plan still needs", .serialized)
struct ShotPlanTests {
    @Test("neither a video, another frame nor an older plan stands for a required image")
    func onlyTheSamePlaceOfTheCurrentPlanCounts() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let plan = try #require(ShotPlan(dataRoot: fixture.root))
        let shotID = try #require(plan.projection.shots.first?.id)
        func place(_ type: ClipType = .image, _ role: String? = "start", plan fingerprint: String? = nil, shot: String? = nil) -> ShotResult {
            .init(shotID: shot ?? shotID, type: type, frameRole: role, planFingerprint: fingerprint ?? plan.fingerprint)
        }
        #expect(plan.missing(place(plan: "older"), available: []) == place())
        for other in [place(.video, nil), place(.image, "end"), place(plan: "older"), place(shot: "another")] {
            #expect(plan.missing(place(), available: [other]) == place(), "\(other)")
        }
        #expect(plan.missing(place(plan: "older"), available: [place()]) == nil)
        #expect(plan.missing(place(shot: "removed"), available: []) == nil)
        #expect(plan.missing(place(.image, "end"), available: []) == nil)
        #expect(plan.missing(place(.video, nil), available: []) == nil)
    }

    @Test("a recorded image counts only while it passes its proof check")
    func aRecordedImageMustStillBeProven() async throws {
        let fixture = try await ProductionFramesFixture.make()
        defer { fixture.context.document.close() }
        let image = try await fixture.generateNextImage(width: 320)
        let plan = try #require(ShotPlan(dataRoot: fixture.root))
        let place = ShotResult(shotID: image.shotID, type: .image, frameRole: "start", planFingerprint: plan.fingerprint)
        #expect(plan.missing(place, available: []) == place)
        let recorded = try await fixture.object("record_render", ["phase": "frames", "shot_id": image.shotID, "output": image.asset.id])
        let output = fixture.root.appendingPathComponent(try #require(recorded["output"] as? String))
        #expect(plan.missing(place, available: []) == nil)
        try ProductionFramesFixture.writeImage(width: 480, to: output)
        #expect(plan.missing(place, available: []) == place)
    }
}
