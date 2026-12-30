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
        let cut = Fixtures.videoTrack(clips: [Fixtures.clip(id: "a", start: 100, duration: 48), Fixtures.clip(id: "b", start: 148, duration: 50)])
        func numbers(_ value: SequenceReviewFindingV1, above: Clip? = nil) -> [Int] {
            var timeline = Timeline()
            timeline.tracks = (above.map { [Fixtures.videoTrack(clips: [$0])] } ?? []) + [cut]
            let picture = ProductionVisiblePicture(timeline: timeline, shotID: { $0.id == "added" ? nil : $0.id }, isOpaqueImage: { _ in true })
            return SequenceFindingPresentation.shotNumbers(value, shotIDs: ["a", "b", "c"], picture: picture, outputStart: 100)
        }
        #expect(numbers(finding()) == [2])
        #expect(numbers(finding(start: 47)) == [1])
        #expect(numbers(finding(shots: ["c", "a"])) == [1, 3])
        #expect(numbers(finding(start: 200, end: 210)).isEmpty)
        var above = Fixtures.clip(id: "c", start: 0, duration: 400)
        #expect(numbers(finding(), above: above) == [3])
        // Two visible shots leave open which one the finding means.
        above.opacity = 0.5
        #expect(numbers(finding(), above: above).isEmpty)
        // Faded out exactly at the finding's first frame, the shot above is not in the picture.
        above.opacity = 1
        above.opacityTrack = KeyframeTrack(keyframes: [Keyframe(frame: 0, value: 1), Keyframe(frame: 148, value: 0), Keyframe(frame: 200, value: 1)])
        #expect(numbers(finding(), above: above) == [2])
        // Added footage that covers the shot belongs to no shot.
        #expect(numbers(finding(), above: Fixtures.clip(id: "added", start: 0, duration: 400)).isEmpty)
    }

    @Test func placeIsTimeAndShotWhileDetailsKeepTheFrames() {
        let value = finding(start: 288, end: 300)
        #expect(SequenceFindingPresentation.place(value, shotNumbers: [4, 5], framesPerSecond: 24) == "0:12 · Shot 4")
        #expect(SequenceFindingPresentation.place(value, shotNumbers: [], framesPerSecond: 24) == "0:12")
        #expect(SequenceFindingPresentation.place(finding(start: 23, end: 30), shotNumbers: [], framesPerSecond: 24) == "0:00")
        #expect(SequenceFindingPresentation.place(finding(start: 24, end: 30), shotNumbers: [], framesPerSecond: 24) == "0:01")
        #expect(SequenceFindingPresentation.range(value, framesPerSecond: 24) == "0:12–0:12.50, frames 288–300")
    }
}
