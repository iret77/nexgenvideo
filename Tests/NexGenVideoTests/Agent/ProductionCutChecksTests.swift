import CoreGraphics
import Foundation
import NexGenEngine
import Testing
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

    private func scope(_ tracks: [Track], range: Range<Int> = 0..<120, shots: [String: String] = ["a": "shot-a", "b": "shot-b"],
                       generated: Set<String> = []) -> ProductionCutScope {
        var timeline = Timeline()
        timeline.tracks = tracks
        return ProductionCutScope(timeline: timeline, range: range, shotID: { shots[$0.id] }, generatedShotIDs: generated, plan: nil)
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
        #expect(row(verdict: .open, observation: "").isUnremarkable(plan: plan()))
        #expect(!row(verdict: .reject).isUnremarkable(plan: plan()))
        #expect(!row(similarity: 0.98, verdict: .open).isUnremarkable(plan: plan()))
        #expect(!row(incomingLuma: 116, verdict: .open).isUnremarkable(plan: plan()))
        #expect(row(incomingLuma: 116, verdict: .open).isUnremarkable(plan: plan(kind: .ellipsis)))
        let unmeasured = ProductionCutChecksV1.Cut(cut: row().cut, measurement: nil)
        #expect(!unmeasured.isUnremarkable(plan: plan()))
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

    // MARK: Rendered film

    @Test func aFilmWithCutChecksIsCompleteOnlyWhenEveryCutIsClear() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { context.document.close() }
        let editor = context.editor
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: context.dataRoot, revision: .v3_8_2)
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
        let stored = try ProductionCutChecksV1.require(fingerprint: film.input.fingerprint, dataRoot: context.dataRoot)
        #expect(stored.cuts == decided(film, .clear) && stored.reel == film.reel)
        let original = editor.timeline
        let track = try #require(original.tracks.firstIndex { $0.clips.contains { $0.id == cut.cut.incomingClipID } })
        let clip = try #require(original.tracks[track].clips.firstIndex { $0.id == cut.cut.incomingClipID })

        // The incoming shot now opens on the source frame the outgoing shot ends with.
        editor.timeline.tracks[track].clips[clip].trimStartFrame = 119
        editor.timeline.tracks[track].clips[clip].trimEndFrame = 1
        #expect(throws: (any Error).self) { try requireCurrent() }
        let repeated = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
        #expect(repeated.cuts.first?.measurement?.isNearDuplicate == true && repeated.cuts.first?.verdict == .open)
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

    @Test func aProjectOnOlderKnowledgeKeepsItsReview() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeImportedAssembly(presentation: .editorSession)
        defer { context.document.close() }
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: context.dataRoot, revision: .v3_6_0)
        let film = try await PipelineProductionSequenceReviewStore.capture(editor: context.editor)
        #expect(film.input.cutScope == nil && film.cuts.isEmpty && film.mirrors.isEmpty)
        try await PipelineProductionSequenceReviewStore.save(snapshot: film, adjacentPairCompleted: true,
            wholePlaybackCompleted: true, findings: [], editor: context.editor)
        _ = try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: context.dataRoot, timeline: context.editor.timeline,
            resolver: context.editor.mediaResolver.snapshot())
        #expect(!FileManager.default.fileExists(atPath: context.dataRoot.appendingPathComponent("reviews/sequence/cuts").path))
    }
}
