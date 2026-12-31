import Foundation
import AVFoundation
import CoreGraphics
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Saved clip and range publication")
struct MediaSaveTransactionTests {
    @Test(arguments: ["project", "delete", "source"])
    func changedDestinationOrSourceDoesNotPublish(reason: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SavedMedia-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = directory.appendingPathComponent("Original.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let editor = EditorViewModel(); editor.projectURL = package
        defer { editor.releaseWorkingCopy() }
        let source = directory.appendingPathComponent("Original.mp4")
        let bytes = Data("source bytes before rendering".utf8)
        try bytes.write(to: source)
        let asset = MediaAsset(url: source, type: .video, name: "Original", duration: 4)
        editor.importMediaAsset(asset)
        let clip = Fixtures.clip(mediaRef: asset.id, start: 0, duration: 60)
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [clip])])
        let before = editor.timeline
        let other = directory.appendingPathComponent("Other.ngv")
        try Fixtures.prepareProjectPackage(at: other)
        let rendered = directory.appendingPathComponent("Rendered.mp4")
        let pendingTask = editor.saveAsMedia(source: before, name: "Saved range", type: .video) { captured, resolver in
            #expect(captured == before)
            let frozen = try #require(resolver.resolveURL(for: asset.id))
            #expect(try (frozen != source && Data(contentsOf: frozen) == bytes))
            try Data("rendered bytes".utf8).write(to: rendered)
            switch reason {
            case "project": editor.projectURL = other
            case "delete":
                let ids = Set(editor.mediaAssets.filter { $0.id != asset.id }.map(\.id))
                editor.deleteMediaAssets(ids: ids)
            default: try Data("different source bytes".utf8).write(to: source)
            }
            return rendered
        }
        let task = try #require(pendingTask)
        let placeholder = try #require(editor.mediaAssets.first { $0.id != asset.id })
        await task.value
        #expect(!FileManager.default.fileExists(atPath: placeholder.url.path))
        #expect(!FileManager.default.fileExists(atPath: rendered.path))
        #expect(editor.timeline == before)
        if reason == "source" {
            guard case .failed = placeholder.generationStatus else {
                Issue.record("Source mutation must fail the saved-media job")
                return
            }
        } else {
            #expect(placeholder.generationStatus == .rendering)
            if reason == "delete" { #expect(!editor.mediaAssets.contains { $0 === placeholder }) }
        }
    }

    @Test(arguments: [(15, 60), (40, 55)])
    func rangeIgnoresOfflineSourcesOutsideSelectionAndPreservesBlackEnd(start: Int, end: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SavedRange-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = directory.appendingPathComponent("Range.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let editor = EditorViewModel(); editor.projectURL = package
        defer { editor.releaseWorkingCopy() }
        let video = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 2)], fps: 30, size: 64)
        defer { try? FileManager.default.removeItem(at: video) }
        let asset = MediaAsset(url: video, type: .video, name: "Picture", duration: 2)
        editor.importMediaAsset(asset)
        editor.timeline = Fixtures.timeline(fps: 30, tracks: [Fixtures.videoTrack(clips: [
            Fixtures.clip(id: "picture", mediaRef: asset.id, start: 0, duration: 30),
            Fixtures.clip(id: "offline", mediaRef: "missing", start: 90, duration: 30)
        ])])
        editor.timeline.width = 64; editor.timeline.height = 64
        let before = editor.timeline
        editor.selectedTimelineRange = TimelineRangeSelection(startFrame: start, endFrame: end)
        let task = try #require(editor.saveTimelineRangeAsMedia())
        let saved = try #require(editor.mediaAssets.first { $0.id != asset.id })
        await task.value
        #expect(saved.generationStatus == .none)
        #expect(editor.timeline == before)
        let output = AVURLAsset(url: saved.url)
        let duration = try await output.load(.duration)
        #expect(Int((duration.seconds * 30).rounded()) == end - start)
        let generator = AVAssetImageGenerator(asset: output)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = try await generator.image(at: CMTime(value: Int64(end - start - 1), timescale: 30)).image
        var pixel = [UInt8](repeating: 255, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(last, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        #expect(pixel[0] < 8 && pixel[1] < 8 && pixel[2] < 8)
    }

    /// A retimed clip saves at the project's frame rate, upright and at its real length.
    @Test(arguments: [(2.0, false), (2.0, true), (0.5, false)])
    func retimedClipKeepsTheProjectFrameRate(speed: Double, turned: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SavedClip-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = directory.appendingPathComponent("Clip.ngv")
        try Fixtures.prepareProjectPackage(at: package)
        let editor = EditorViewModel(); editor.projectURL = package
        defer { editor.releaseWorkingCopy() }
        let turn = turned ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0) : .identity
        let video = try await FixtureVideo.write(scenes: [.init(rgb: (255, 0, 0), seconds: 1), .init(rgb: (0, 0, 255), seconds: 2)],
            fps: 30, size: 64, transform: turn)
        defer { try? FileManager.default.removeItem(at: video) }
        let asset = MediaAsset(url: video, type: .video, name: "Picture", duration: 3)
        editor.importMediaAsset(asset)
        var clip = Fixtures.clip(id: "picture", mediaRef: asset.id, start: 0, duration: 30)
        clip.trimStartFrame = 30; clip.speed = speed
        editor.timeline = Fixtures.timeline(fps: 30, tracks: [Fixtures.videoTrack(clips: [clip])])
        let task = try #require(editor.saveClipAsMedia(clipId: clip.id))
        let saved = try #require(editor.mediaAssets.first { $0.id != asset.id })
        await task.value
        #expect(saved.generationStatus == .none)
        let output = AVURLAsset(url: saved.url)
        let tracks = try await output.loadTracks(withMediaType: .video)
        let duration = try await output.load(.duration)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: output)
        let samples = AVAssetReaderTrackOutput(track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(samples)
        #expect(reader.startReading())
        var frames = 0, blue = 0
        while let sample = samples.copyNextSampleBuffer() {
            let pixels = try #require(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let row = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
                .advanced(by: CVPixelBufferGetHeight(pixels) / 2 * CVPixelBufferGetBytesPerRow(pixels) + CVPixelBufferGetWidth(pixels) / 2 * 4)
            frames += 1
            if row[0] > 180, row[2] < 60 { blue += 1 }
        }
        #expect(reader.status == .completed)
        #expect(frames == 30)
        #expect(blue == frames)
        #expect(abs(duration.seconds - 1) < 0.02)
    }
}
