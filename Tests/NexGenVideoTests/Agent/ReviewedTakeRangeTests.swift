import Foundation
import Testing
@testable import NexGenEngine
@testable import NexGenVideo

@Suite("Independently reviewed take ranges")
struct ReviewedTakeRangeTests {
    private func record(findings: [TakeReview.Finding]) -> ReviewedTakeRange {
        .init(schema: "reviewed-take-range/v1", takeID: String(repeating: "a", count: 64),
            source: .init(path: "media/take.mp4", sha256: String(repeating: "b", count: 64)),
            range: .init(startFrame: 48, endFrame: 96, fps: 24), sourceDurationValue: 240,
            sourceDurationTimescale: 24, reviewer: "native-user", findings: findings, reviewedAt: "2026-09-08T22:00:00Z")
    }

    @Test func aRangeNeedsAllSixOwnPassesInsideItsDuration() throws {
        let findings = TakeReview.Pass.allCases.map {
            TakeReview.Finding(pass: $0, verdict: .conforms, observation: "Observed \($0.rawValue) throughout the selected source range.",
                startSeconds: 0, endSeconds: 2)
        }
        try record(findings: findings).validate()
        #expect(throws: (any Error).self) { try record(findings: Array(findings.prefix(1))).validate() }
        var rejected = findings
        rejected[0] = .init(pass: .identity, verdict: .rejected, observation: "Identity drifts inside this range.", startSeconds: 0, endSeconds: 2)
        #expect(throws: (any Error).self) { try record(findings: rejected).validate() }
        let wholeTakeFindings = TakeReview.Pass.allCases.map {
            TakeReview.Finding(pass: $0, verdict: .conforms, observation: "Reviewed the ten-second original.", startSeconds: 0, endSeconds: 10)
        }
        #expect(throws: (any Error).self) { try record(findings: wholeTakeFindings).validate() }
    }

    @Test func onlyARangeOfTheShotsLengthAndRateCanStandForIt() {
        let shot = ReviewedTakeRange.ShotLength(frames: 125, fps: 25)
        #expect(shot.problem(with: .init(startFrame: 10, endFrame: 135, fps: 25)) == nil)
        #expect(shot.problem(with: .init(startFrame: 0, endFrame: 100, fps: 25)) == "This shot needs 125 frames. This range has 100.")
        #expect(shot.problem(with: .init(startFrame: 0, endFrame: 126, fps: 25)) == "This shot needs 125 frames. This range has 126.")
        #expect(shot.problem(with: .init(startFrame: 0, endFrame: 125, fps: 24)) == "This shot runs at 25 fps. Review a range at that frame rate.")
    }

    @Test func aRangeCannotStandForItsShotAfterTheTimelineRateChanged() {
        let shot = ReviewedTakeRange.ShotLength(frames: 125, fps: 25)
        let range = ReviewedTakeRange.Range(startFrame: 0, endFrame: 125, fps: 25)
        #expect(range.useProblem(shotLength: shot, timelineFPS: 25) == nil)
        #expect(range.useProblem(shotLength: shot, timelineFPS: 30) == "This range runs at 25 fps, the timeline at 30 fps.")
        #expect(range.useProblem(shotLength: nil, timelineFPS: 30) != nil)
        #expect(range.useProblem(shotLength: .init(frames: 100, fps: 25), timelineFPS: 25) == "This shot needs 100 frames. This range has 125.")
    }

    @Test func frameRangesAreHalfOpenAndCannotEscapeTheOriginal() throws {
        let range = ReviewedTakeRange.Range(startFrame: 24, endFrame: 48, fps: 24)
        try range.validate(sourceDuration: 2)
        #expect(range.durationSeconds == 1)
        #expect(throws: (any Error).self) { try range.validate(sourceDuration: 1.99) }
        #expect(throws: (any Error).self) { try ReviewedTakeRange.Range(startFrame: -1, endFrame: 24, fps: 24).validate(sourceDuration: 2) }
        #expect(throws: (any Error).self) { try ReviewedTakeRange.Range(startFrame: 24, endFrame: 24, fps: 24).validate(sourceDuration: 2) }
        #expect(throws: (any Error).self) { try ReviewedTakeRange.Range(startFrame: 0, endFrame: 24, fps: 0).validate(sourceDuration: 2) }
        #expect(throws: (any Error).self) { try range.validate(sourceDuration: .infinity) }
    }
}
