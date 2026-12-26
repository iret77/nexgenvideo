import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Film review finding row")
struct SequenceFindingPresentationTests {
    private let timebase = RationalTimebaseV1(ticksPerSecond: 24_000, fpsNumerator: 24_000, fpsDenominator: 1_001)
    private let reel = CanonicalArtifactReferenceV1(id: "reel", role: "review", path: "reviews/film.mp4", sha256: "abc")

    private func finding(_ severity: SequenceReviewSeverityV1 = .warning, start: Int = 48, end: Int = 60,
                         shots: [String] = []) -> SequenceReviewFindingV1 {
        .init(id: "finding", scope: .wholePlayback, category: .stateAndProps, severity: severity, shotIDs: shots,
            startFrame: start, endFrame: end, evidence: "The coat changes colour.", recommendedAction: .localRepair,
            provenance: .init(kind: .nativeUser, reviewerID: "native-sequence-review"))
    }

    private func clip(_ shot: String?, start: Int, frames: Int) -> ProductionSequenceEDLV2.Clip {
        .init(trackID: "track", clipID: (shot ?? "none") + "-\(start)", shotID: shot, mediaID: nil, source: nil, startFrame: start,
            durationFrames: frames, sourceStartFrame: 0, speed: 1)
    }

    @Test func stillIsExactlyTheFirstFrameAtAFractionalRate() {
        let still = SequenceFindingPresentation.still(finding(), reel: reel, timebase: timebase, dataRoot: URL(fileURLWithPath: "/film"))
        // Frame 48 at 23.976 fps starts at 48 × 1001 of 24000 ticks.
        #expect(still.range?.startTicks == 48_048)
        #expect(still.path == reel.path && still.sha256 == reel.sha256 && !still.isImage)
    }

    @Test func onlyAnUnresolvedBlockingFindingBlocksDelivery() {
        #expect(SequenceFindingPresentation.weight(finding(.blocking), resolution: nil) == .blocking)
        #expect(SequenceFindingPresentation.weight(finding(.blocking), resolution: " \n") == .blocking)
        #expect(SequenceFindingPresentation.weight(finding(.blocking), resolution: "Replaced the take.") == .accepted)
        #expect(SequenceFindingPresentation.weight(finding(.warning), resolution: nil) == .note)
    }

    @Test func shotComesFromTheFindingOrFromThePictureAtItsFirstFrame() {
        // The review film starts at timeline frame 100, so its frame 48 is timeline frame 148.
        let clips = [clip("c", start: 0, frames: 400), clip(nil, start: 1, frames: 400), clip("a", start: 100, frames: 48),
                     clip("b", start: 148, frames: 50)]
        func numbers(_ value: SequenceReviewFindingV1, hidden: Set<String> = ["c-0"]) -> [Int] {
            SequenceFindingPresentation.shotNumbers(value, shotIDs: ["a", "b", "c"], clips: clips,
                visibleClipIDs: Set(clips.map(\.clipID)).subtracting(hidden), outputStart: 100)
        }
        #expect(numbers(finding()) == [2])
        #expect(numbers(finding(start: 47)) == [1])
        #expect(numbers(finding(shots: ["c", "a"])) == [1, 3])
        #expect(numbers(finding(start: 200, end: 210)).isEmpty)
        // Two visible shots leave open which one the finding means.
        #expect(numbers(finding(), hidden: []).isEmpty)
    }

    @Test func placeIsTimeAndShotWhileDetailsKeepTheFrames() {
        let value = finding(start: 288, end: 300)
        #expect(SequenceFindingPresentation.place(value, shotNumbers: [4, 5], framesPerSecond: 24) == "0:12 · Shot 4")
        #expect(SequenceFindingPresentation.place(value, shotNumbers: [], framesPerSecond: 24) == "0:12")
        #expect(SequenceFindingPresentation.range(value, framesPerSecond: 24) == "0:12–0:12.50, frames 288–300")
    }
}
