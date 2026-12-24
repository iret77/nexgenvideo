import AVFoundation
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// An export keeps the timeline's sound to its exact end: a song alone or beside a second audio layer, for a song that
/// ends with its clip on a frame and for one that ends between frames.
@Suite("Export audio end", .serialized)
@MainActor
struct ExportAudioEndTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let fps: Int
        let songSamples: Int
        let effectLayer: Bool
        var testDescription: String { "\(fps) fps, \(songSamples) song samples, layer \(effectLayer)" }
    }

    nonisolated static let sampleRate = 48_000
    /// 12 s, and 50 samples short of 12 s so the song ends inside the clip's last frame and off any 1/600 s tick.
    nonisolated static let cases: [Case] = [24, 30].flatMap { fps in
        [576_000, 575_950].flatMap { samples in [false, true].map { Case(fps: fps, songSamples: samples, effectLayer: $0) } }
    }

    @Test(arguments: cases)
    func theExportedSoundEndsWhereTheTimelineSoundEnds(_ value: Case) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-end-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = directory.appendingPathComponent("song.wav"), effect = directory.appendingPathComponent("effect.wav")
        try Self.writeTone(to: song, samples: value.songSamples, frequency: 220)
        try Self.writeTone(to: effect, samples: 2 * Self.sampleRate, frequency: 997)
        let renderSize = CGSize(width: 320, height: 180)
        let black = try await ImageVideoGenerator.blackVideo(size: renderSize)
        var manifest = MediaManifest()
        manifest.entries = [
            MediaManifestEntry(id: "song", name: "song", type: .audio, source: .external(absolutePath: song.path),
                duration: Double(value.songSamples) / Double(Self.sampleRate)),
            MediaManifestEntry(id: "effect", name: "effect", type: .audio, source: .external(absolutePath: effect.path), duration: 2),
            MediaManifestEntry(id: "black", name: "black", type: .video, source: .external(absolutePath: black.path), duration: 5),
        ]
        let resolver = MediaResolver(manifest: { manifest }, projectURL: { nil })
        // The song's clip lasts 12 s on the timeline; the effect sits at film zero with half a second trimmed.
        let frames = 12 * value.fps
        var tracks = [Fixtures.videoTrack(clips: [Fixtures.clip(id: "picture", mediaRef: "black", start: 0, duration: value.fps)]),
                      Fixtures.audioTrack(clips: [Fixtures.clip(id: "song-clip", mediaRef: "song", mediaType: .audio, start: 0, duration: frames)])]
        if value.effectLayer {
            tracks.append(Fixtures.audioTrack(clips: [Fixtures.clip(id: "effect-clip", mediaRef: "effect", mediaType: .audio,
                start: 0, duration: value.fps, trimStart: value.fps / 2, volume: 0.5)]))
        }
        var timeline = Fixtures.timeline(fps: value.fps, tracks: tracks)
        timeline.width = Int(renderSize.width)
        timeline.height = Int(renderSize.height)
        let songEnd = CMTime(value: CMTimeValue(value.songSamples), timescale: CMTimeScale(Self.sampleRate))
        let clipEnd = CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(value.fps))
        let expected = CMTimeMinimum(songEnd, clipEnd)

        let built = try await CompositionBuilder.build(timeline: timeline, resolveURL: { resolver.resolveURL(for: $0) }, renderSize: renderSize)
        var composed: [[String: Any]] = []
        for track in built.composition.tracks(withMediaType: .audio) {
            let range = track.timeRange
            composed.append(["end": Self.time(range.end), "naturalTimeScale": track.naturalTimeScale,
                             "segments": track.segments.map { Self.time($0.timeMapping.target.end) }])
        }
        let output = directory.appendingPathComponent("film.mp4")
        let exporter = ExportService()
        await exporter.export(timeline: timeline, resolver: resolver, format: .h264, resolution: .r720p, outputURL: output)
        #expect(exporter.error == nil, "\(exporter.error ?? "")")
        let film = AVURLAsset(url: output)
        var exported: [[String: Any]] = []
        var ends: [CMTime] = []
        for track in try await film.loadTracks(withMediaType: .audio) {
            let range = try await track.load(.timeRange)
            ends.append(range.end)
            exported.append(["start": Self.time(range.start), "end": Self.time(range.end),
                             "naturalTimeScale": try await track.load(.naturalTimeScale)])
        }
        let measured: [String: Any] = ["case": value.testDescription, "expectedEnd": Self.time(expected),
            "compositionDuration": Self.time(built.composition.duration), "compositionNaturalTimeScale": built.composition.naturalTimeScale,
            "compositionAudio": composed, "exportedDuration": Self.time(try await film.load(.duration)), "exportedAudio": exported]
        let line = try JSONSerialization.data(withJSONObject: measured, options: [.sortedKeys])
        print("[export-audio-end] " + String(decoding: line, as: UTF8.self))
        let end = try #require(ends.max(by: { CMTimeCompare($0, $1) < 0 }))
        #expect(PipelineDeliveryStore.exactDurationMatches(actual: end, expected: expected),
                "The exported sound ends at \(Self.time(end)) instead of \(Self.time(expected)).")
    }

    private static func time(_ value: CMTime) -> String { "\(value.value)/\(value.timescale) (\(value.seconds) s)" }

    private static func writeTone(to url: URL, samples: Int, frequency: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples)),
              let data = buffer.floatChannelData?[0] else { throw GateBlocked("The tone could not be allocated.") }
        buffer.frameLength = AVAudioFrameCount(samples)
        for index in 0..<samples { data[index] = Float(0.2 * sin(2 * .pi * frequency * Double(index) / Double(sampleRate))) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }
}
