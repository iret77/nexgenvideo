import CoreGraphics
import Foundation
import ImageIO
import NexGenEngine
import Testing
import UniformTypeIdentifiers
@testable import NexGenVideo

@MainActor
@Suite("Cut checks of the review film")
struct ProductionCutChecksTests {
    // MARK: Measurement

    private func picture(red: Int = 0, _ level: (Int, Int) -> Int) throws -> CGImage {
        let width = 320, height = 180
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let value = level(x, y)
                bytes += [UInt8(value + red), UInt8(value), UInt8(value), 255]
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    @Test func framesAreMeasuredForSimilarityAndLight() throws {
        func texture(_ x: Int, _ y: Int) -> Int { 60 + (x / 5 * 7 + y / 5 * 13) % 97 }
        let base = try picture(texture)
        let turned = try picture { x, y in texture(319 - x, 179 - y) }
        let warm = try picture(red: 20, texture), slightlyWarm = try picture(red: 10, texture)
        let same = try #require(ProductionCutMeasurement(outgoing: base, incoming: base))
        #expect(same.isNearDuplicate && !same.isLightJump)
        let other = try #require(ProductionCutMeasurement(outgoing: base, incoming: turned))
        #expect(!other.isNearDuplicate && !other.isLightJump)
        let warmer = try #require(ProductionCutMeasurement(outgoing: base, incoming: warm))
        #expect(warmer.isLightJump)
        #expect(abs(warmer.incoming.red - warmer.outgoing.red - 20) < 1 && abs(warmer.incoming.blue - warmer.outgoing.blue) < 1)
        let slightlyWarmer = try #require(ProductionCutMeasurement(outgoing: base, incoming: slightlyWarm))
        #expect(!slightlyWarmer.isLightJump)
    }

    // MARK: Picture cuts

    private func visible(_ tracks: [Track], shots: [String: String] = ["a": "shot-a", "b": "shot-b"],
                         opaqueImages: Set<String> = []) -> ProductionVisiblePicture {
        var timeline = Timeline()
        timeline.tracks = tracks
        return ProductionVisiblePicture(timeline: timeline, shotID: { shots[$0.id] }, isOpaqueImage: { opaqueImages.contains($0.id) })
    }

    private func scope(_ tracks: [Track], range: Range<Int> = 0..<120, shots: [String: String] = ["a": "shot-a", "b": "shot-b"],
                       generated: Set<String> = []) -> ProductionCutScope {
        let picture = visible(tracks, shots: shots)
        return ProductionCutScope(cuts: picture.cuts(in: range), mirrored: picture.mirrored(in: range, shotIDs: generated))
    }

    private let first = Fixtures.clip(id: "a", mediaRef: "one", start: 0, duration: 60)
    private let second = Fixtures.clip(id: "b", mediaRef: "two", start: 60, duration: 60)

    @Test func titlesAndSmallOverlaysAreNoPictureCuts() {
        var logo = Fixtures.clip(id: "logo", start: 20, duration: 30)
        logo.transform.width = 0.3
        logo.transform.height = 0.3
        let title = Fixtures.clip(id: "title", mediaType: .text, start: 10, duration: 70)
        let tracks = [Fixtures.videoTrack(clips: [title]), Fixtures.videoTrack(clips: [logo]), Fixtures.videoTrack(clips: [first, second])]
        #expect(scope(tracks).cuts == [.init(outgoingClipID: "a", incomingClipID: "b", outgoingShotID: "shot-a", incomingShotID: "shot-b",
            cutFrame: 60, outgoingFrame: 59, incomingFrame: 60)])
        #expect(scope(tracks, range: 30..<120).cuts.map(\.cutFrame) == [30])
    }

    @Test func aSplitInsideOneShotIsACutOnlyWhenItsPictureJumps() {
        let shots = ["a": "shot-a", "rest": "shot-a"]
        let continued = Fixtures.clip(id: "rest", mediaRef: "one", start: 60, duration: 60, trimStart: 60)
        #expect(scope([Fixtures.videoTrack(clips: [first, continued])], shots: shots).cuts.isEmpty)
        let jumped = Fixtures.clip(id: "rest", mediaRef: "one", start: 60, duration: 60, trimStart: 90)
        #expect(scope([Fixtures.videoTrack(clips: [first, jumped])], shots: shots).cuts.map(\.cutFrame) == [60])
        let stills = [Fixtures.clip(id: "a", mediaRef: "one", mediaType: .image, start: 0, duration: 60),
                      Fixtures.clip(id: "rest", mediaRef: "one", mediaType: .image, start: 60, duration: 60)]
        #expect(scope([Fixtures.videoTrack(clips: stills)], shots: shots).cuts.isEmpty)
    }

    @Test func aChangedFramingAtASplitIsACutInsideTheShot() throws {
        let shots = ["a": "shot-a", "rest": "shot-a"]
        func cuts(_ change: (inout Clip) -> Void, type: ClipType = .video) -> [ProductionPictureCut] {
            var rest = Fixtures.clip(id: "rest", mediaRef: "one", mediaType: type, start: 60, duration: 60, trimStart: type == .video ? 60 : 0)
            change(&rest)
            let opening = Fixtures.clip(id: "a", mediaRef: "one", mediaType: type, start: 0, duration: 60)
            return visible([Fixtures.videoTrack(clips: [opening, rest])], shots: shots).cuts(in: 0..<120)
        }
        #expect(cuts { _ in }.isEmpty)
        let punchIn = try #require(cuts { $0.transform.width = 1.2; $0.transform.height = 1.2 }.first)
        #expect(punchIn.cutFrame == 60 && punchIn.isInsideShot)
        #expect(cuts { $0.transform.centerX = 0.6 }.count == 1)
        #expect(cuts { $0.crop.left = 0.1 }.count == 1)
        #expect(cuts { $0.transform.flipVertical = true }.count == 1)
        #expect(cuts({ $0.transform.width = 1.2; $0.transform.height = 1.2 }, type: .image).count == 1)
    }

    @Test func aSplitInsideAMovingFramingStaysContinuous() {
        var whole = Fixtures.clip(id: "a", mediaRef: "one", start: 0, duration: 120)
        whole.scaleTrack = .init(keyframes: [.init(frame: 0, value: AnimPair(a: 1, b: 1), interpolationOut: .linear),
            .init(frame: 119, value: AnimPair(a: 1.5, b: 1.5), interpolationOut: .linear)])
        let left = whole.animationWindow(originOffset: 0, duration: 60)
        var right = whole.animationWindow(originOffset: 60, duration: 60)
        right.id = "rest"
        right.startFrame = 60
        right.trimStartFrame = 60
        let shots = ["a": "shot-a", "rest": "shot-a"]
        #expect(visible([Fixtures.videoTrack(clips: [left, right])], shots: shots).cuts(in: 0..<120).isEmpty)
        right.scaleTrack = nil
        #expect(visible([Fixtures.videoTrack(clips: [left, right])], shots: shots).cuts(in: 0..<120).count == 1)
    }

    @Test func aFullFrameStillIsPictureOnlyWhenItHidesTheShot() throws {
        let photo = Fixtures.clip(id: "photo", mediaRef: "photo", mediaType: .image, start: 40, duration: 40)
        let tracks = [Fixtures.videoTrack(clips: [photo]), Fixtures.videoTrack(clips: [first, second])]
        #expect(visible(tracks, opaqueImages: ["photo"]).cuts(in: 0..<120).map(\.cutFrame) == [40, 80])
        #expect(visible(tracks).cuts(in: 0..<120).map(\.cutFrame) == [60])
        func turned(_ degrees: Double, scale: Double = 1) -> [Int] {
            var still = photo
            still.transform = Transform(width: scale, height: scale, rotation: degrees)
            return visible([Fixtures.videoTrack(clips: [still]), tracks[1]], opaqueImages: ["photo"]).cuts(in: 0..<120).map(\.cutFrame)
        }
        #expect(turned(180) == [40, 80])
        #expect(turned(30) == [60])
        #expect(turned(30, scale: 2) == [40, 80])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Still \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func still(_ name: String, transparentRows: Int) throws -> URL {
            let side = 64
            let bytes = (0..<side * side).flatMap { $0 / side < transparentRows ? [UInt8](repeating: 0, count: 4) : [200, 200, 200, 255] }
            let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
            let image = try #require(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let url = folder.appendingPathComponent(name)
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return url
        }
        #expect(ProductionVisiblePicture.isOpaqueImage(at: try still("photo.png", transparentRows: 0)))
        #expect(!ProductionVisiblePicture.isOpaqueImage(at: try still("frame.png", transparentRows: 32)))
    }

    @Test func anOpacityAnimationNeverHidesAHardCut() {
        func cuts(_ values: [(Int, Double)]) -> [ProductionPictureCut] {
            var animated = second
            animated.opacityTrack = KeyframeTrack(keyframes: values.map { Keyframe(frame: $0.0, value: $0.1, interpolationOut: .linear) })
            let third = Fixtures.clip(id: "c", mediaRef: "three", start: 120, duration: 30)
            return visible([Fixtures.videoTrack(clips: [first, animated, third])], shots: ["a": "shot-a", "b": "shot-b", "c": "shot-c"])
                .cuts(in: 0..<150)
        }
        let falling = cuts([(0, 1), (59, 0)])
        #expect(falling.map(\.outgoingClipID) == ["a", "b"] && falling.map(\.incomingClipID) == ["b", "c"])
        #expect(falling.first?.cutFrame == 60 && falling.first?.outgoingFrame == 59 && falling.first?.incomingFrame == 60)
        let rising = cuts([(0, 0.2), (59, 1)])
        #expect(rising.map(\.incomingClipID) == ["b", "c"])
        #expect(rising.last?.cutFrame == 120 && rising.last?.outgoingFrame == 119)
        #expect(rising.first?.outgoingFrame == 59 && rising.first?.incomingFrame == 60)
        #expect(cuts([(0, 0), (30, 1), (59, 0)]).map(\.incomingClipID) == ["b", "c"])
    }

    @Test func aPictureThatNeverHoldsStillKeepsItsCut() {
        func cuts(_ values: [(Int, Double)]) -> [ProductionPictureCut] {
            var animated = second
            animated.opacityTrack = KeyframeTrack(keyframes: values.map { Keyframe(frame: $0.0, value: $0.1, interpolationOut: .linear) })
            return visible([Fixtures.videoTrack(clips: [first, animated])]).cuts(in: 0..<100)
        }
        // A hard cut is measured where it is, whether the opacity rises past the end of the film or up to its last frame.
        for last in [59, 39] {
            #expect(cuts([(0, 0.9), (last, 1)]) == [.init(outgoingClipID: "a", incomingClipID: "b", outgoingShotID: "shot-a",
                incomingShotID: "shot-b", cutFrame: 60, outgoingFrame: 59, incomingFrame: 60)], "\(last)")
        }
        // A fade-in that the film ends before is still a change of picture, seen best in the last frame.
        let unfinished = cuts([(0, 0), (59, 1)])
        #expect(unfinished.map(\.cutFrame) == [60] && unfinished.map(\.outgoingFrame) == [59] && unfinished.map(\.incomingFrame) == [99])
    }

    @Test func aFadeThatRunsAcrossASplitKeepsTheCutBeforeIt() {
        var whole = Fixtures.clip(id: "b", mediaRef: "two", start: 60, duration: 60)
        whole.fadeInFrames = 40
        let faded = visible([Fixtures.videoTrack(clips: [first, whole])]).cuts(in: 0..<120)
        #expect(faded.map(\.cutFrame) == [60] && faded.map(\.incomingFrame) == [100])
        whole.fadeInFrames = 0
        whole.opacityTrack = KeyframeTrack(keyframes: [Keyframe(frame: 0, value: 0, interpolationOut: .linear),
            Keyframe(frame: 40, value: 1, interpolationOut: .linear)])
        let left = whole.animationWindow(originOffset: 0, duration: 20)
        var right = whole.animationWindow(originOffset: 20, duration: 40)
        right.id = "rest"
        right.startFrame = 80
        right.trimStartFrame = 20
        let split = visible([Fixtures.videoTrack(clips: [first, left, right])], shots: ["a": "shot-a", "b": "shot-b", "rest": "shot-b"])
            .cuts(in: 0..<120)
        #expect(split.map(\.cutFrame) == [60] && split.map(\.incomingFrame) == [100] && split.map(\.incomingClipID) == ["rest"])
    }

    @Test func aFadeAcrossASplitIsNoCut() {
        var whole = Fixtures.clip(id: "a", mediaRef: "one", start: 0, duration: 120)
        whole.opacityTrack = KeyframeTrack(keyframes: [Keyframe(frame: 0, value: 1, interpolationOut: .linear),
            Keyframe(frame: 119, value: 0.1, interpolationOut: .linear)])
        let left = whole.animationWindow(originOffset: 0, duration: 60)
        var right = whole.animationWindow(originOffset: 60, duration: 60)
        right.id = "rest"
        right.startFrame = 60
        right.trimStartFrame = 60
        #expect(visible([Fixtures.videoTrack(clips: [left, right])], shots: ["a": "shot-a", "rest": "shot-a"]).cuts(in: 0..<120).isEmpty)
    }

    @Test func addedFootageThatFillsThePictureReplacesTheCutBelowIt() {
        let added = Fixtures.clip(id: "added", mediaRef: "three", start: 40, duration: 40)
        let cuts = scope([Fixtures.videoTrack(clips: [added]), Fixtures.videoTrack(clips: [first, second])]).cuts
        #expect(cuts.map(\.cutFrame) == [40, 80])
        #expect(cuts.map(\.outgoingShotID) == ["shot-a", nil] && cuts.map(\.incomingShotID) == [nil, "shot-b"])
    }

    @Test func aDissolveIsComparedOutsideItsTransition() {
        let outgoing = Fixtures.clip(id: "a", mediaRef: "one", start: 0, duration: 70)
        var incoming = second
        incoming.fadeInFrames = 10
        let cut = scope([Fixtures.videoTrack(clips: [incoming]), Fixtures.videoTrack(clips: [outgoing])]).cuts.first
        #expect(cut?.cutFrame == 60 && cut?.outgoingFrame == 59 && cut?.incomingFrame == 70)
    }

    @Test func onlyMirroredGeneratedShotsCarryAnOpenPoint() {
        var left = first, right = second
        left.transform.flipHorizontal = true
        right.transform.flipHorizontal = true
        let mirrored = scope([Fixtures.videoTrack(clips: [left, right])], generated: ["shot-a"]).mirrored
        #expect(mirrored == [.init(clipID: "a", shotID: "shot-a")])
        var row = ProductionCutChecksV1.Mirror(clip: mirrored[0])
        #expect(!row.isAnswered)
        row.harmless = ProductionCutChecksV1.MirrorPoint.allCases.filter { $0 != .text }
        row.observation = "One plain shape on a pale wall."
        #expect(!row.isAnswered)
        row.harmless = ProductionCutChecksV1.MirrorPoint.allCases
        #expect(row.isAnswered)
        let rebuilt = ProductionCutChecksV1.mirrors([.init(clip: row.clip)], keeping: [row])
        #expect(rebuilt.map(\.observation) == [row.observation] && rebuilt.allSatisfy { !$0.isAnswered })
        let other = ProductionCutChecksV1.Mirror(clip: .init(clipID: "b", shotID: "shot-a"))
        #expect(ProductionCutChecksV1.mirrors([other], keeping: [row]) == [other])
    }

    @Test func aConfirmedLightChangeIsNoLongerAProblem() {
        #expect(ProductionCutChecksView.notices(row(incomingLuma: 116), plan: plan()).map(\.needsAttention) == [true])
        #expect(ProductionCutChecksView.notices(row(incomingLuma: 116, intended: true), plan: plan()).map(\.needsAttention) == [false])
    }

    // MARK: Used source

    @Test func theUsedSourceFollowsSplitsSpeedAndCoveringFootage() {
        let shots = ["a": "shot-a", "rest": "shot-a"]
        let fast = Fixtures.clip(id: "a", mediaRef: "one", start: 0, duration: 30, trimStart: 10, speed: 2)
        let rest = Fixtures.clip(id: "rest", mediaRef: "one", start: 30, duration: 30, trimStart: 100)
        let cover = Fixtures.clip(id: "cover", mediaRef: "two", start: 50, duration: 10)
        let tracks = [Fixtures.videoTrack(clips: [cover]), Fixtures.videoTrack(clips: [fast, rest])]
        #expect(visible(tracks, shots: shots).usedSource(in: 0..<60) == ["shot-a": [10..<70, 100..<120]])
        #expect(visible(tracks, shots: shots).usedSource(in: 10..<40) == ["shot-a": [30..<70, 100..<110]])
        let hidden = [Fixtures.videoTrack(clips: [second]), Fixtures.videoTrack(clips: [Fixtures.clip(id: "a", start: 60, duration: 60)])]
        #expect(visible(hidden).usedSource(in: 0..<120)["shot-a"] == [])
    }

    @Test func onlySourceFramesInsideThePictureAreUsed() {
        func used(_ change: (inout Clip) -> Void) -> [Range<Double>]? {
            var clip = first
            change(&clip)
            return visible([Fixtures.videoTrack(clips: [clip])]).usedSource(in: 0..<60)["shot-a"]
        }
        #expect(used { _ in } == [0..<60])
        #expect(used { $0.fadeInFrames = 10 } == [0..<60])
        #expect(used { $0.transform.centerX = 2 } == [])
        func opacity(_ values: [(Int, Double)]) -> KeyframeTrack<Double> {
            KeyframeTrack(keyframes: values.map { Keyframe(frame: $0.0, value: $0.1, interpolationOut: .linear) })
        }
        // Only the edge of a real fade counts with its picture; frames without opacity inside or beside it do not.
        #expect(used { $0.opacityTrack = opacity([(0, 0), (10, 1), (49, 1), (59, 0)]) } == [0..<60])
        #expect(used { $0.opacityTrack = opacity([(29, 1), (30, 0), (31, 0), (32, 1)]) } == [0..<30, 32..<60])
        #expect(used { $0.opacityTrack = opacity([(0, 0), (1, 0), (2, 1)]) } == [2..<60])
        #expect(used { $0.positionTrack = KeyframeTrack(keyframes: [Keyframe(frame: 0, value: AnimPair(a: 0, b: 0), interpolationOut: .hold),
            Keyframe(frame: 30, value: AnimPair(a: 2, b: 0), interpolationOut: .hold)]) } == [0..<30])
        // Two halves together cover the shot below them.
        var left = Fixtures.clip(id: "left", start: 20, duration: 20), right = Fixtures.clip(id: "right", start: 20, duration: 20)
        left.transform.width = 0.5; left.transform.centerX = 0.25
        right.transform.width = 0.5; right.transform.centerX = 0.75
        #expect(visible([Fixtures.videoTrack(clips: [left]), Fixtures.videoTrack(clips: [right]), Fixtures.videoTrack(clips: [first])])
            .usedSource(in: 0..<60)["shot-a"] == [0..<20, 40..<60])
    }

    @Test func theUsedSourceEndsWhereTheCompositionStopsReading() throws {
        // 25 frames at 1.5 are 37.5 source frames; the composition reads 37.
        let clip = Fixtures.clip(id: "a", start: 0, duration: 25, speed: 1.5)
        #expect(clip.renderedSourceFrames == 37)
        let used = try #require(visible([Fixtures.videoTrack(clips: [clip])]).usedSource(in: 0..<25)["shot-a"]?.first)
        #expect(TakeReview.frames(used, frameSeconds: 1) == 0..<37)
    }

    @Test func onlyReplacedFootageReleasesATakeFromTheFilm() {
        func placement(_ shot: String, clip: String, sha256: String) -> ProductionPlanAssemblyProofV1.Placement {
            .init(shotID: shot, trackID: "video", clipID: clip,
                output: .init(id: shot, role: "core.render-output", path: "renders/\(shot).mov", sha256: sha256),
                sourceKind: .video, startTicks: 0, durationTicks: 60, takeID: "take-\(shot)")
        }
        let placements = [placement("shot-a", clip: "a", sha256: "one"), placement("shot-b", clip: "b", sha256: "two")]
        func expected(_ tracks: [Track]) -> [String] {
            var timeline = Timeline()
            timeline.tracks = tracks
            return ProductionLostResult.expected(placements, timeline: timeline, sourceSHA256: { $0.mediaRef }).map(\.shotID)
        }
        #expect(expected([Fixtures.videoTrack(clips: [first, second])]) == ["shot-a", "shot-b"])
        #expect(expected([Fixtures.videoTrack(clips: [first])]) == ["shot-a", "shot-b"])
        var hidden = Fixtures.videoTrack(clips: [second])
        hidden.hidden = true
        #expect(expected([Fixtures.videoTrack(clips: [first]), hidden]) == ["shot-a", "shot-b"])
        let upscaled = Fixtures.clip(id: "b", mediaRef: "two-upscaled", start: 60, duration: 60)
        #expect(expected([Fixtures.videoTrack(clips: [first, upscaled])]) == ["shot-a"])
    }

    @Test func aRequiredActionTrimmedAwayInTheEditIsNamed() throws {
        let result = TakeReview.RequirementResult(requirement: .init(kind: .acceptance, id: "glass",
            requirement: "The glass is set down.", severity: "error"), verdict: .seen, observation: "The hand lets go.",
            startSeconds: 1, endSeconds: 2)
        let review = TakeReview(schema: "take-review/v1", takeID: "take", outputSHA256: String(repeating: "0", count: 64),
            durationValue: 4, durationTimescale: 1, reviewer: "native-user", requirements: [result], findings: [],
            reviewedAt: "2026-12-21T12:00:00Z")
        func problem(_ clips: [Clip]) -> String? {
            let used = visible([Fixtures.videoTrack(clips: clips)], shots: ["a": "shot-a", "rest": "shot-a"]).usedSource(in: 0..<120)
            let seconds = (used["shot-a"] ?? []).map { ($0.lowerBound / 30)..<($0.upperBound / 30) }
            return TakeReview.rangeProblem(review: review, usedSeconds: seconds, frameSeconds: 1.0 / 30)
        }
        // The action runs over the source frames 30 to 59.
        #expect(problem([Fixtures.clip(id: "a", start: 0, duration: 60)]) == nil)
        #expect(problem([Fixtures.clip(id: "a", start: 0, duration: 59)])?.contains("The glass is set down.") == true)
        #expect(problem([Fixtures.clip(id: "a", start: 0, duration: 45), Fixtures.clip(id: "rest", start: 45, duration: 30, trimStart: 45)]) == nil)
        #expect(problem([Fixtures.clip(id: "a", start: 0, duration: 45), Fixtures.clip(id: "rest", start: 45, duration: 30, trimStart: 50)]) != nil)
        #expect(problem([Fixtures.clip(id: "a", start: 0, duration: 30, speed: 2)]) == nil)
        #expect(problem([Fixtures.clip(id: "a", start: 0, duration: 25, speed: 2)]) != nil)
    }

    // MARK: Decision

    private func plan(kind: SceneBoundaryV1.Kind = .cut, exception: String? = nil, from outgoing: String = "shot-a",
                      scenes: [[String]] = [["shot-a", "shot-b"]]) -> SceneContinuityPlanV1 {
        .init(projectID: "film", planRevision: 1, planSHA256: String(repeating: "0", count: 64),
            scenes: scenes.enumerated().map { index, shots in
                .init(sceneID: "scene-\(index)", groundPlan: "A pale room.", timeAndLight: "Midday.", shots: shots.map {
                    .init(shotID: $0, framingSize: .wide, cameraPosition: "At the door.", background: "The wall.")
                })
            },
            boundaries: [.init(outgoingShotID: outgoing, incomingShotID: "shot-b", kind: kind, changesCameraAngle: true,
                handover: "The shape keeps moving.", directedException: exception)])
    }

    private func row(similarity: Double = 0.6, incomingLuma: Double = 100, verdict: ProductionCutChecksV1.Verdict = .clear,
                     intended: Bool = false, observation: String = "The new angle shows the next step.") -> ProductionCutChecksV1.Cut {
        .init(cut: .init(outgoingClipID: "a", incomingClipID: "b", outgoingShotID: "shot-a", incomingShotID: "shot-b",
                cutFrame: 60, outgoingFrame: 59, incomingFrame: 60),
            measurement: .init(similarity: similarity, outgoing: .init(luma: 100, red: 100, blue: 100),
                incoming: .init(luma: incomingLuma, red: 100, blue: 100)),
            verdict: verdict, lightChangeIntended: intended, observation: observation)
    }

    @Test func aCleanMeasurementNeverClearsACut() {
        #expect(row().blockers(plan: nil).isEmpty)
        #expect(row(verdict: .open).blockers(plan: nil) == [.undecided])
        #expect(row(observation: " ").blockers(plan: nil).isEmpty)
        #expect(!row(verdict: .reject, observation: " ").isDecided(plan: nil))
        #expect(row(verdict: .reject).blockers(plan: nil) == [.rejected])
        let unmeasured = ProductionCutChecksV1.Cut(cut: row().cut, measurement: nil, verdict: .clear, observation: "Looks right.")
        #expect(unmeasured.blockers(plan: nil) == [.unmeasured] && !unmeasured.canBeCleared(plan: nil))
    }

    @Test func onlyOpenCutsWithoutANoticeCanBeClearedTogether() {
        #expect(row(verdict: .open, observation: "").isUnremarkable)
        #expect(!row(verdict: .reject).isUnremarkable)
        #expect(!row(similarity: 0.98, verdict: .open).isUnremarkable)
        #expect(!row(incomingLuma: 116, verdict: .open).isUnremarkable)
        // A planned light change and an allowed repeat still show their notice, so neither is cleared unseen.
        let planned = row(incomingLuma: 116, verdict: .open), allowed = row(similarity: 0.98, verdict: .open)
        #expect(ProductionCutChecksView.notices(planned, plan: plan(kind: .ellipsis)).map(\.needsAttention) == [false])
        #expect(ProductionCutChecksView.notices(allowed, plan: plan(kind: .continuation)).map(\.needsAttention) == [false])
        #expect(!planned.isUnremarkable && !allowed.isUnremarkable)
        let unmeasured = ProductionCutChecksV1.Cut(cut: row().cut, measurement: nil)
        #expect(!unmeasured.isUnremarkable)
    }

    @Test func aNearDuplicateNeedsTheDirectorsExceptionForThisPair() {
        #expect(row(similarity: 0.9799).blockers(plan: plan()).isEmpty)
        let duplicate = row(similarity: 0.98)
        #expect(duplicate.blockers(plan: nil) == [.nearDuplicate] && duplicate.blockers(plan: plan()) == [.nearDuplicate])
        #expect(duplicate.blockers(plan: plan(exception: "Jump cut on the beat.", from: "shot-x")) == [.nearDuplicate])
        #expect(duplicate.blockers(plan: plan(exception: "Jump cut on the beat.")).isEmpty)
        #expect(duplicate.blockers(plan: plan(kind: .continuation)).isEmpty)
        #expect(ProductionCutChecksView.notices(duplicate, plan: plan()).map(\.needsAttention) == [true])
        #expect(ProductionCutChecksView.notices(duplicate, plan: plan(exception: "Jump cut on the beat.")).map(\.needsAttention) == [false])
    }

    @Test func aPlannedBoundaryNeverAllowsACutInsideOneShot() {
        let inside = ProductionCutChecksV1.Cut(cut: .init(outgoingClipID: "b", incomingClipID: "rest", outgoingShotID: "shot-b",
                incomingShotID: "shot-b", cutFrame: 90, outgoingFrame: 89, incomingFrame: 90),
            measurement: row(similarity: 0.99, incomingLuma: 130).measurement, verdict: .clear, observation: "The picture jumps.")
        let planned = [plan(kind: .ellipsis, exception: "Jump cut on the beat.", from: "shot-b"), plan(kind: .continuation, from: "shot-b")]
        #expect(planned.allSatisfy { inside.blockers(plan: $0) == [.nearDuplicate, .lightJump] })
    }

    @Test func aLightJumpNeedsAPlannedChangeOrAStatedReason() {
        #expect(row(incomingLuma: 115).blockers(plan: plan()).isEmpty)
        #expect(row(incomingLuma: 116).blockers(plan: plan()) == [.lightJump])
        #expect(row(incomingLuma: 116, intended: true).blockers(plan: plan()).isEmpty)
        #expect(row(incomingLuma: 116, intended: true, observation: "").blockers(plan: plan()) == [.undecided])
        #expect(row(incomingLuma: 116).blockers(plan: plan(kind: .ellipsis)).isEmpty)
        #expect(row(incomingLuma: 116).blockers(plan: plan(scenes: [["shot-a"], ["shot-b"]])).isEmpty)
    }

    @Test func aRejectedCutIsNotClearedByRepeatingItsNote() throws {
        func checks(_ row: ProductionCutChecksV1.Cut) -> ProductionCutChecksV1 {
            let reference = CanonicalArtifactReferenceV1(id: "reel", role: "test", path: "film.mp4", sha256: String(repeating: "0", count: 64))
            return .init(projectID: "film", inputFingerprint: String(repeating: "1", count: 64), reel: reference, edl: reference,
                cuts: [row], mirrors: [], reviewedAt: "2026-12-21T12:00:00Z")
        }
        let rejected = checks(row(verdict: .reject, observation: "The hand is empty after the cut."))
        #expect(throws: GateBlocked.self) {
            try checks(row(observation: "The hand is empty after the cut.")).requireRetainedRejections(from: rejected)
        }
        #expect(throws: GateBlocked.self) { try checks(row(observation: "")).requireRetainedRejections(from: rejected) }
        try checks(row(observation: "The hand holds the cup in the first frame after the cut.")).requireRetainedRejections(from: rejected)
    }

    @Test func aLostRequiredResultKeepsTheReviewIncomplete() throws {
        func reference(_ path: String) -> CanonicalArtifactReferenceV1 {
            .init(id: "film", role: "test", path: path, sha256: String(repeating: "0", count: 64))
        }
        let fingerprint = String(repeating: "1", count: 64), film = reference("film.mp4"), edl = reference("edl.json")
        let review = ProductionSequenceReviewV2(projectID: "film", assembly: film, projection: film, inputFingerprint: fingerprint,
            timeline: film, edl: edl, reel: film, reelByteCount: 1, durationFrames: 120, cutFrames: [60], inputs: [],
            adjacentPairCompleted: true, wholePlaybackCompleted: true, findings: [], reviewedAt: "2026-12-21T12:00:00Z")
        let checks = ProductionCutChecksV1(projectID: "film", inputFingerprint: fingerprint, reel: film, edl: edl, cuts: [row()],
            mirrors: [], reviewedAt: review.reviewedAt)
        var scope = ProductionCutScope(cuts: [row().cut])
        try checks.validate(review: review, scope: scope, requireClear: true)
        scope.lostResults = [.init(shotID: "shot-b", shotNumber: 2, problem: "“The glass is set down.” is cut off.")]
        try checks.validate(review: review, scope: scope, requireClear: false)
        let refusal = #expect(throws: GateBlocked.self) { try checks.validate(review: review, scope: scope, requireClear: true) }
        #expect(refusal?.message.contains("Shot 2: “The glass is set down.” is cut off.") == true)
    }

    // MARK: Rendered film

    @Test func aFilmWithCutChecksIsCompleteOnlyWhenEveryCutIsClear() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession, knowledge: .v3_8_2)
        defer { context.document.close() }
        let editor = context.editor
        func requireCurrent() throws {
            _ = try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: context.dataRoot, timeline: editor.timeline,
                resolver: editor.mediaResolver.snapshot())
        }
        func save(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot, _ cuts: [ProductionCutChecksV1.Cut]) async throws {
            try await PipelineProductionSequenceReviewStore.save(snapshot: snapshot, adjacentPairCompleted: true,
                wholePlaybackCompleted: true, findings: [], cuts: cuts, mirrors: snapshot.mirrors, editor: editor)
        }
        func decided(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot, _ verdict: ProductionCutChecksV1.Verdict,
                     lightChangeIntended: Bool = false) -> [ProductionCutChecksV1.Cut] {
            snapshot.cuts.map {
                .init(cut: $0.cut, measurement: $0.measurement, verdict: verdict, lightChangeIntended: lightChangeIntended,
                    observation: "The circle starts again at the left.")
            }
        }

        let film = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        let cut = try #require(film.cuts.first)
        #expect(film.cuts.count == 1 && cut.verdict == .open)
        #expect([cut.cut.outgoingShotID, cut.cut.incomingShotID] == film.shotIDs.map(Optional.some))
        #expect(cut.cut.outgoingFrame == 119 && cut.cut.incomingFrame == 120)
        #expect(cut.measurement?.isNearDuplicate == false && cut.measurement?.isLightJump == false)
        // The older confirmation of all boundaries no longer completes the review.
        await #expect(throws: (any Error).self) { try await save(film, []) }
        await #expect(throws: (any Error).self) { try await save(film, film.cuts) }
        try await save(film, decided(film, .clear))
        try requireCurrent()
        let stored = try #require(try await PipelineProductionSequenceReviewStore.loadCurrent(editor: editor))
        #expect(stored.0.cuts == decided(film, .clear) && stored.0.reel == film.reel)

        // What the reviewer wrote survives a failed rebuild and leaving the review, until another film replaces it.
        let draft = ProductionSequenceReviewView.Draft()
        func appear(revision: Int) -> Bool {
            draft.appear(home: film.home, workingCopyKey: film.key, generation: nil, revision: revision)
        }
        func isKept() -> Bool {
            draft.observation == "The light flickers." && draft.addingFinding && draft.cuts.map(\.observation) == ["The arm drops."]
        }
        #expect(appear(revision: 1))
        draft.load(stored.0, review: stored.1)
        #expect(!appear(revision: 1) && draft.end == film.durationFrames)
        draft.observation = "The light flickers."
        draft.addingFinding = true
        draft.cuts[0].observation = "The arm drops."
        draft.stale = true
        #expect(appear(revision: 1) && draft.stale && isKept())
        draft.load(stored.0, review: stored.1)
        #expect(!draft.stale && isKept())
        #expect(appear(revision: 2) && draft.stale && isKept())
        draft.rebuild(film, recorded: stored.1)
        #expect(!draft.stale && isKept() && draft.cuts.map(\.verdict) == [.open])

        let original = editor.timeline
        let track = try #require(original.tracks.firstIndex { $0.clips.contains { $0.id == cut.cut.incomingClipID } })
        let clip = try #require(original.tracks[track].clips.firstIndex { $0.id == cut.cut.incomingClipID })

        // The incoming shot now opens on the source frame the outgoing shot ends with.
        editor.timeline.tracks[track].clips[clip].trimStartFrame = 119
        editor.timeline.tracks[track].clips[clip].trimEndFrame = 1
        #expect(throws: (any Error).self) { try requireCurrent() }
        let repeated = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        #expect(repeated.cuts.first?.measurement?.isNearDuplicate == true && repeated.cuts.first?.verdict == .open)
        draft.rebuild(repeated, recorded: nil)
        #expect(draft.observation.isEmpty && !draft.addingFinding && draft.cuts == repeated.cuts)
        #expect(draft.appear(home: film.home, workingCopyKey: "another project", generation: nil, revision: 2) && draft.snapshot == nil)
        await #expect(throws: GateBlocked.self) { try await save(repeated, decided(repeated, .clear)) }
        try await save(repeated, decided(repeated, .reject))
        #expect(throws: GateBlocked.self) { try requireCurrent() }

        editor.timeline = original
        editor.timeline.tracks[track].clips[clip].opacity = 0.5
        let darker = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        #expect(darker.cuts.first?.measurement?.isLightJump == true)
        await #expect(throws: GateBlocked.self) { try await save(darker, decided(darker, .clear)) }
        try await save(darker, decided(darker, .clear, lightChangeIntended: true))
        try requireCurrent()
    }

    @Test func aFilmReviewHoldsOnlyWithItsOwnCutChecksAndExport() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession, knowledge: .v3_8_2)
        defer { context.document.close() }
        let editor = context.editor, root = context.dataRoot
        func requireCurrent() throws {
            _ = try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: root, timeline: editor.timeline,
                resolver: editor.mediaResolver.snapshot())
        }
        func save(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot, _ verdict: ProductionCutChecksV1.Verdict, _ note: String) async throws {
            try await PipelineProductionSequenceReviewStore.save(snapshot: snapshot, adjacentPairCompleted: true,
                wholePlaybackCompleted: true, findings: [], cuts: snapshot.cuts.map {
                    .init(cut: $0.cut, measurement: $0.measurement, verdict: verdict, observation: note)
                }, mirrors: snapshot.mirrors, editor: editor)
        }
        let archive = root.appendingPathComponent("reviews/sequence/cuts/archive")
        func records() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: archive.path)) }

        let film = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        try await save(film, .reject, "The circle jumps back.")
        let rejected = try #require(try records().first)
        #expect(throws: GateBlocked.self) { try requireCurrent() }
        try await save(film, .clear, "The jump back starts the second pass.")
        let cleared = try #require(try records().subtracting([rejected]).first)
        try requireCurrent()

        // The older record of the same film cannot take the place of the bound one.
        try Data(contentsOf: archive.appendingPathComponent(rejected)).write(to: archive.appendingPathComponent(cleared))
        #expect(throws: GateBlocked.self) { try requireCurrent() }
        await #expect(throws: GateBlocked.self) { _ = try await PipelineProductionSequenceReviewStore.loadCurrent(editor: editor) }

        // Building the film again works without the damaged record and keeps the rejection that can still be read.
        let rebuilt = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        let recorded = try await PipelineProductionSequenceReviewStore.loadCurrent(editor: editor,
            matchingInputFingerprint: rebuilt.input.fingerprint, includingCutChecks: false)
        #expect(recorded?.1.inputFingerprint == film.input.fingerprint)
        #expect(rebuilt.cuts.map(\.verdict) == [.reject] && rebuilt.cuts.first?.observation == "The circle jumps back.")
        await #expect(throws: GateBlocked.self) { try await save(rebuilt, .clear, "The circle jumps back.") }
        try await save(rebuilt, .clear, "The jump back starts the second pass.")
        try requireCurrent()

        // A rejection survives the loss of its cut check file and an older head that is put back.
        let headURL = root.appendingPathComponent(try PipelineProductionSequenceReviewStore.inputHeadPath(film.input.fingerprint))
        let currentURL = root.appendingPathComponent(ProductionSequenceReviewV2.relativePath)
        let clearedHead = try Data(contentsOf: headURL), clearedReview = try Data(contentsOf: currentURL)
        let before = try records()
        try await save(rebuilt, .reject, "The circle flickers.")
        #expect(throws: GateBlocked.self) { try requireCurrent() }
        for name in try records().subtracting(before) { try Data("damaged".utf8).write(to: archive.appendingPathComponent(name)) }
        #expect(try await PipelineProductionSequenceReviewStore.capture(editor: editor).cuts.map(\.observation) == ["The circle flickers."])
        try clearedHead.write(to: headURL)
        try clearedReview.write(to: currentURL)
        #expect(throws: GateBlocked.self) { try requireCurrent() }
        let restored = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        #expect(restored.cuts.map(\.verdict) == [.reject])
        await #expect(throws: GateBlocked.self) { try await save(restored, .clear, "The circle flickers.") }
        try await save(restored, .clear, "The flicker is the light passing by.")
        try requireCurrent()

        // An export is final only under the review it was made with.
        let timeline = editor.timeline, resolver = editor.mediaResolver.snapshot(), id = UUID().uuidString
        let captured = try await ProductionExportBinding.capture(timeline: timeline, resolver: resolver)
        let binding = try #require(captured)
        let timelineSHA256 = try ExportArtwork.timelineHash(timeline)
        func attempt(_ requirements: [DeliveryRequirementV1]) -> DeliveryAttemptV1 {
            .init(id: id, spec: .init(id: "master", targetKind: .master, container: "mp4", videoCodec: "avc1", width: 1280, height: 720,
                fpsNumerator: 30, fpsDenominator: 1, colorSpace: "rec709-sdr", hdr: false, audioLayout: "present",
                requirements: requirements), finishedTimelineSHA256: timelineSHA256, status: .succeeded,
                createdAt: "2026-12-21T12:00:00Z", completedAt: "2026-12-21T12:01:00Z")
        }
        let expectation = try PipelineAssemblyStore.canonical(ProductionDeliveryRangeExpectation(snapshot: binding, attempt: attempt([]),
            review: PipelineProductionSequenceReviewStore.artifactReference(dataRoot: root)))
        let selection = try PipelineAssemblyStore.canonical(DeliverySelectionV1(masterAttemptID: id, derivativeAttemptIDs: [:],
            selectedAt: "2026-12-21T12:01:00Z"))
        for (path, bytes) in [(ProductionDeliveryRangeExpectation.path(attemptID: id), expectation), (PipelineDeliveryStore.selectionPath, selection)] {
            _ = try ProjectLocalFile.ensureDirectory((path as NSString).deletingLastPathComponent, dataRoot: root)
            try bytes.write(to: root.appendingPathComponent(path))
        }
        let delivered = attempt([.init(id: "core.production-output-range", state: .enforced, required: true, value: FileDigest.sha256(of: expectation))])
        #expect(PipelineDeliveryStore.isFinal(delivered, timeline: timeline, resolver: resolver, dataRoot: root))
        try await save(rebuilt, .clear, "The second pass starts at the left on purpose.")
        try requireCurrent()
        #expect(!PipelineDeliveryStore.isFinal(delivered, timeline: timeline, resolver: resolver, dataRoot: root))
    }

    @Test func aProjectOnOlderKnowledgeKeepsItsReview() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession, knowledge: .v3_6_0)
        defer { context.document.close() }
        let film = try await PipelineProductionSequenceReviewStore.capture(editor: context.editor)
        #expect(film.input.cutScope == nil && film.cuts.isEmpty && film.mirrors.isEmpty)
        try await PipelineProductionSequenceReviewStore.save(snapshot: film, adjacentPairCompleted: true,
            wholePlaybackCompleted: true, findings: [], editor: context.editor)
        _ = try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: context.dataRoot, timeline: context.editor.timeline,
            resolver: context.editor.mediaResolver.snapshot())
        #expect(!FileManager.default.fileExists(atPath: context.dataRoot.appendingPathComponent("reviews/sequence/cuts").path))
        let head = context.dataRoot.appendingPathComponent(try PipelineProductionSequenceReviewStore.inputHeadPath(film.input.fingerprint))
        #expect(!String(decoding: try Data(contentsOf: head), as: UTF8.self).contains("cutChecks"))
    }
}
