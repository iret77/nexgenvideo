import AppKit
import AVFoundation
import NexGenEngine
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Takes read as numbered tiles in film order")
struct TakeTilePresentationTests {
    private func recording(_ id: String, _ shot: String, draft: Bool = false, at time: String) -> TakeTilePresentation.Recording {
        .init(id: id, shotID: shot, draft: draft, recordedAt: time)
    }

    @Test func takesAndDraftsCountSeparatelyInRecordingOrder() {
        let titles = TakeTilePresentation.titles([
            recording("later", "a", at: "2026-01-02T10:00:00Z"), recording("draft", "a", draft: true, at: "2026-01-01T09:00:00Z"),
            recording("first", "a", at: "2026-01-01T10:00:00Z"), recording("same-second", "a", at: "2026-01-02T10:00:00Z"),
            recording("other-shot", "b", at: "2026-01-03T10:00:00Z")])
        #expect(titles == ["first": "Take 1", "later": "Take 2", "same-second": "Take 3", "draft": "Draft 1", "other-shot": "Take 1"])
    }

    @Test func shotsFollowTheFilmAndUnplannedShotsComeLast() {
        let numbers = ["z": 1, "a": 2]
        let groups = TakeTilePresentation.shotGroups([
            recording("a1", "a", at: "2026-01-01T10:00:00Z"), recording("old-2", "old2", at: "2026-01-09T10:00:00Z"),
            recording("z1", "z", at: "2026-01-01T10:00:00Z"), recording("z2", "z", at: "2026-01-05T10:00:00Z"),
            recording("old-10", "old10", at: "2026-01-08T10:00:00Z")],
            recording: { $0 }, shotNumber: { numbers[$0.shotID] }, unplannedTitle: { _ in "Previous plan shot" })
        #expect(groups.map(\.title) == ["Shot 1", "Shot 2", "Previous plan shot", "Previous plan shot (2)"])
        #expect(groups.map { $0.items.map(\.id) } == [["z2", "z1"], ["a1"], ["old-2"], ["old-10"]])
    }

    @Test func aListOfTakesKeepsTheOrderAndTheShotNamesOfTheTiles() {
        let same = "2026-01-02T10:00:00Z"
        let listed = TakeTilePresentation.listed(TakeTilePresentation.shotGroups([
            recording("old-a", "olda", at: same), recording("one", "a", at: same), recording("two", "a", at: same), recording("old-b", "oldb", at: same)],
            recording: { $0 }, shotNumber: { $0.shotID == "a" ? 1 : nil }, unplannedTitle: { _ in "Previous plan shot" }))
        #expect(listed.map(\.item.id) == ["two", "one", "old-a", "old-b"])
        #expect(listed.map(\.shot) == ["Shot 1", "Shot 1", "Previous plan shot", "Previous plan shot (2)"])
    }

    @Test func aSelectionOfAnotherTakeIsNotReadAsThisTakesRange() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let chosen = take(id: "chosen", shot: "a", at: "2026-01-01T10:00:00Z")
        #expect(try TakeTilePresentation.selectedRange(of: chosen, dataRoot: home) == nil)
        let reference = CanonicalArtifactReferenceV1(id: "r", role: "r", path: "r", sha256: "r")
        let selection = PipelineProductionRenderWriter.Selection(schema: "production-take-selection/v1", projectKey: "p", shotID: "a",
            takeID: "chosen", record: reference, review: reference, durationValue: 4, durationTimescale: 1, lastFrame: nil, nativeRange: nil)
        let url = home.appendingPathComponent(PipelineProductionRenderWriter.selectionPath("a"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PlanningWriterIO.json(selection).write(to: url)
        #expect(try TakeTilePresentation.selectedRange(of: chosen, dataRoot: home) == nil)
        #expect(throws: (any Error).self) {
            try TakeTilePresentation.selectedRange(of: take(id: "other", shot: "a", at: "2026-01-01T10:00:00Z"), dataRoot: home)
        }
    }

    @Test func theRangeSelectedForTheFilmIsReadFromItsRecordedReview() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func write(_ bytes: Data, to path: String) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
        }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try ProductionPlanningAcceptanceFixture.pin(.v3_6_0, dataRoot: home)
        var input = GenerationInput(prompt: "A quiet courtyard.", model: "fixture-model", duration: 4, aspectRatio: "16:9")
        input.promptShotId = "a"
        input.promptShotFingerprint = String(repeating: "a", count: 64)
        let output = RenderPublishedArtifactV1(path: "renders/a.mp4", sha256: String(repeating: "b", count: 64))
        var manifest = RenderManifest(project: "fixture", phase: "final")
        record(&manifest, shotId: "a", output: output.path, costEur: 1, phase: "final")
        let proof = RenderShotProvenanceProofV1(project: "fixture", phase: "final", shotID: "a", renderEntry: try #require(manifest.entries["a"]),
            renderProofEntry: .init(shotId: "a", output: output.path, outputSha256: output.sha256,
                providerPrompt: input.prompt, generationModel: input.model),
            routingProofEntry: nil, frames: nil, lastFrame: nil, outputs: [output])
        let proofBytes = try JSONEncoder().encode(proof)
        let provenance = RenderPublishedArtifactV1(path: "renders/proof.json", sha256: FileDigest.sha256(of: proofBytes))
        try write(proofBytes, to: provenance.path)
        let recorded = try PipelineRenderTakeStore.prepare(completed: .init(eventID: "event", generationInput: input), provenance: provenance,
            shotProof: proof, manifest: manifest, shotID: "a", dataRoot: home)
        for file in recorded.files { try write(file.data, to: file.path) }
        let chosen = try PipelineRenderTakeStore.take(id: #require(recorded.takeID), dataRoot: home)
        for start in [24, 48] {
            let range = ReviewedTakeRange.Range(startFrame: start, endFrame: start + 24, fps: 24)
            let review = ReviewedTakeRange(schema: "reviewed-take-range/v1", takeID: chosen.id, source: chosen.output, range: range,
                sourceDurationValue: 4, sourceDurationTimescale: 1, reviewer: "native-user",
                findings: TakeReview.Pass.allCases.map {
                    .init(pass: $0, verdict: .conforms, observation: "Checked in the fixture.", startSeconds: 0, endSeconds: 0.5)
                }, reviewedAt: "2026-01-01T10:00:00Z")
            let bytes = try JSONEncoder().encode(review)
            let id = FileDigest.sha256(of: bytes)
            try write(bytes, to: ReviewedTakeRange.path(id: id))
            let reference = CanonicalArtifactReferenceV1(id: id, role: "fixture", path: ReviewedTakeRange.path(id: id), sha256: id)
            let selection = PipelineProductionRenderWriter.Selection(schema: "production-take-selection/v1", projectKey: "fixture",
                shotID: chosen.shotID, takeID: chosen.id, record: reference, review: reference,
                durationValue: 4, durationTimescale: 1, lastFrame: nil, nativeRange: reference)
            try write(PlanningWriterIO.json(selection), to: PipelineProductionRenderWriter.selectionPath(chosen.shotID))
            #expect(try TakeTilePresentation.selectedRange(of: chosen, dataRoot: home) == range)
            let still = TakeTilePresentation.still(of: chosen.output, range: range, home: home)
            #expect(still.start.seconds == Double(start) / 24)
        }
    }

    @Test func equalTimesKeepTheLaterRecordedTakeFirst() {
        let groups = TakeTilePresentation.shotGroups(["first", "second", "third"].map { recording($0, "x", at: "2026-03-01T12:00:00Z") },
            recording: { $0 }, shotNumber: { _ in 1 }, unplannedTitle: { $0 })
        #expect(groups.map { $0.items.map(\.id) } == [["third", "second", "first"]])
    }

    private func take(id: String, shot: String, at time: String) -> PipelineRenderTakeV1 {
        .init(schema: "render-take/v1", id: id, project: "Fixture", phase: "final", shotID: shot, plannedGenerationID: "g",
            promptRevisionID: "p", generationEventID: "e", generationInput: .init(prompt: "", model: "fixture-model", duration: 4, aspectRatio: "16:9"),
            provenance: .init(path: "renders/proof.json", sha256: "p"), output: .init(path: "renders/\(id).mp4", sha256: id), recordedAt: time)
    }
}

@Suite("A take's still is the recorded video at the exact time", .serialized)
@MainActor
struct VideoStillTests {
    @Test func theStillFollowsTheRangeAndReportsTheWholeLength() async throws {
        let url = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 2), .init(rgb: (0, 0, 255), seconds: 2)], fps: 10, size: 160)
        defer { try? FileManager.default.removeItem(at: url) }
        let output = RenderPublishedArtifactV1(path: url.lastPathComponent, sha256: try FileDigest.sha256(of: url))
        let home = url.deletingLastPathComponent()
        let whole = try await VideoStill.load(TakeTilePresentation.still(of: output, range: nil, home: home))
        #expect(try dominant(whole.image) == "red")
        #expect(abs(whole.seconds - 4) < 0.05)
        // The last red frame and the first blue one: an inexact seek shows the wrong picture on one side.
        let before = try await VideoStill.load(TakeTilePresentation.still(of: output, range: .init(startFrame: 19, endFrame: 30, fps: 10), home: home))
        #expect(try dominant(before.image) == "red")
        let ranged = try await VideoStill.load(TakeTilePresentation.still(of: output, range: .init(startFrame: 20, endFrame: 30, fps: 10), home: home))
        #expect(try dominant(ranged.image) == "blue")
        await #expect(throws: (any Error).self) {
            _ = try await VideoStill.load(TakeTilePresentation.still(of: output, range: .init(startFrame: 50, endFrame: 60, fps: 10), home: home))
        }
    }

    @Test func aRangePastTheLastPictureIsRefusedAlsoWhenTheSoundRunsLonger() async throws {
        let picture = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 2)], fps: 10, size: 160)
        let sound = AVFoundationAudioDecoderTests.tempURL("wav"), film = AVFoundationAudioDecoderTests.tempURL("mov")
        defer { for file in [picture, sound, film] { try? FileManager.default.removeItem(at: file) } }
        try AVFoundationAudioDecoderTests.writeTone(to: sound, seconds: 4, sr: 48_000, channels: 1)
        let composition = AVMutableComposition()
        for (url, type) in [(picture, AVMediaType.video), (sound, .audio)] {
            let asset = AVURLAsset(url: url)
            let source = try #require(try await asset.loadTracks(withMediaType: type).first)
            let track = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
        }
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: film, as: .mov)
        func request(end: Int64) throws -> VideoStill.Request {
            .init(dataRoot: film.deletingLastPathComponent(), path: film.lastPathComponent, sha256: try FileDigest.sha256(of: film),
                startValue: 10, startTimescale: 10, endValue: end)
        }
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(request(end: 30)) }
        #expect(try await VideoStill.load(request(end: 20)).seconds > 3.9)
        // Now the picture comes from the cache.
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(request(end: 30)) }
        let output = RenderPublishedArtifactV1(path: film.lastPathComponent, sha256: try FileDigest.sha256(of: film))
        func tile(end: Int) -> VideoStill.Request {
            TakeTilePresentation.still(of: output, range: .init(startFrame: 10, endFrame: end, fps: 10), home: film.deletingLastPathComponent())
        }
        #expect(try await VideoStill.load(tile(end: 20)).seconds > 3.9)
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(tile(end: 30)) }
    }

    @Test func aCachedStillIsNotShownForChangedOrUnreadableBytes() async throws {
        let url = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 1)], fps: 10, size: 160)
        let replacement = try await FixtureVideo.write(scenes: [.init(rgb: (0, 0, 255), seconds: 1)], fps: 10, size: 160)
        defer { for file in [url, replacement] { try? FileManager.default.removeItem(at: file) } }
        let home = url.deletingLastPathComponent()
        func request() throws -> VideoStill.Request {
            .init(dataRoot: home, path: url.lastPathComponent, sha256: try FileDigest.sha256(of: url))
        }
        let original = try request()
        #expect(try dominant(await VideoStill.load(original).image) == "red")
        #expect(try await VideoStill.load(original).decodeSeconds == 0)
        try Data(contentsOf: replacement).write(to: url)
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(original) }
        #expect(try dominant(await VideoStill.load(request()).image) == "blue")
        try Data("not a video".utf8).write(to: url)
        let unreadable = try request()
        await #expect(throws: (any Error).self) { _ = try await VideoStill.load(unreadable) }
    }

    @Test func aTileReleasesItsPictureOutOfViewAndTakesItFromTheCacheAgain() async throws {
        let url = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 1)], fps: 10, size: 160)
        defer { try? FileManager.default.removeItem(at: url) }
        let request = VideoStill.Request(dataRoot: url.deletingLastPathComponent(), path: url.lastPathComponent, sha256: try FileDigest.sha256(of: url))
        let value = try await VideoStill.load(request)
        var tile = VideoStillTile.Held()
        tile.show(true)
        tile.finish(request, value)
        #expect(tile.loaded?.request == request)
        tile.show(false)
        #expect(tile.loaded == nil)
        #expect(!tile.visible)
        // A picture that arrives late is not kept.
        tile.finish(request, value)
        #expect(tile.loaded == nil)
        tile.show(true)
        #expect(tile.visible)
        #expect(try await VideoStill.load(request).decodeSeconds == 0)
        tile.finish(request, nil)
        #expect(tile.failed == request)
        tile.finish(request, value)
        #expect(tile.failed == nil)
        #expect(tile.loaded != nil)
    }

    private func dominant(_ image: CGImage) throws -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        try #require(drawn)
        return bytes[0] > 150 && bytes[2] < 100 ? "red" : bytes[2] > 150 && bytes[0] < 100 ? "blue" : "other"
    }
}

@Suite("Film tile geometry", .serialized)
@MainActor
struct FilmTileLayoutTests {
    private func height(title: String, time: String? = "12:34 · 12.5 s", picture: FilmTileView.Picture = .missing, scale: Double, width: CGFloat) -> CGFloat {
        let host = NSHostingView(rootView: FilmTileView(title: title, time: time, picture: picture)
            .environment(\.interfaceScale, scale).frame(width: width))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test func aTileStaysOneLineHighForLongNamesAndPortraitPictures() throws {
        let context = try #require(CGContext(data: nil, width: 540, height: 960, bitsPerComponent: 8, bytesPerRow: 540 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let portrait = try #require(context.makeImage())
        for scale in [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale] {
            let width = AppTheme.MediaPanel.thumbnailLarge * scale
            let short = height(title: "Take 1", scale: scale, width: width)
            #expect(short > width / 2)
            #expect(abs(height(title: String(repeating: "Previous plan shot ", count: 8), scale: scale, width: width) - short) <= AppTheme.BorderWidth.thin)
            #expect(abs(height(title: "Take 1", picture: .image(portrait), scale: scale, width: width) - short) <= AppTheme.BorderWidth.thin)
        }
    }

    @Test func aTakeNumberAndItsLengthFitWholeSideBySideInTheNarrowestColumn() throws {
        for scale in [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale] {
            let host = NSHostingView(rootView: FilmTileLine(title: "Take 12", time: try #require(FilmTileView.duration(12.5)))
                .environment(\.interfaceScale, scale))
            host.layoutSubtreeIfNeeded()
            let needed = host.fittingSize.width
            #expect(needed > 0)
            #expect(needed <= AppTheme.MediaPanel.thumbnailLarge * scale, "The tile's line needs \(needed) pt.")
        }
    }

    @Test func columnsFillTheWidthWithoutOverflowForOneAndFiftyTiles() {
        for width in [CGFloat(180), 420, 700, 960] {
            for minimum in [CGFloat(150), 225] {
                let one = FilmTileGridLayout.frames(width: width, minimum: minimum, spacing: 12, heights: [100])
                let fifty = FilmTileGridLayout.frames(width: width, minimum: minimum, spacing: 12, heights: Array(repeating: 100, count: 49) + [140])
                #expect(fifty.count == 50)
                #expect(one[0] == fifty[0], "The column width depends on the number of tiles.")
                #expect(fifty.allSatisfy { $0.minX >= 0 && $0.maxX <= width + 0.01 })
                #expect((fifty.map(\.maxX).max() ?? 0) >= width - 0.01)
                #expect(fifty.allSatisfy { $0.width >= min(minimum, width) - 0.01 })
                for (index, frame) in fifty.enumerated() {
                    #expect(!fifty[(index + 1)...].contains { $0.intersects(frame) })
                }
            }
        }
    }

    @Test func aFixedColumnCountHoldsAtEveryWidth() {
        for width in [CGFloat(180), 333, 700] {
            let frames = FilmTileGridLayout.frames(width: width, minimum: 88, spacing: 12, columns: 3, heights: Array(repeating: 50, count: 7))
            #expect(frames.map(\.minY) == [0, 0, 0, 62, 62, 62, 124])
            #expect(abs((frames.map(\.maxX).max() ?? 0) - width) < 0.01)
        }
    }

    @Test func aPictureGridBuildsTheRowsBelowTheVisiblePart() async throws {
        var built: Set<Int> = []
        let host = NSHostingView(rootView: ScrollView {
            PictureGrid(columns: 2) {
                ForEach(0..<40, id: \.self) { index in
                    AppTheme.Background.clearColor.frame(height: 100).onAppear { built.insert(index) }
                }
            }
        }.frame(width: 300, height: 200))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<100 where built.count < 40 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(built.count == 40)
    }

    @Test func lengthsReadShort() {
        #expect(FilmTileView.duration(4) == "4 s")
        #expect(FilmTileView.duration(3.96) == "4 s")
        #expect(FilmTileView.duration(3.5) == "3.5 s")
        #expect(FilmTileView.duration(1.0 / 25) == "0.04 s")
        #expect(FilmTileView.duration(.nan) == nil)
    }
}
