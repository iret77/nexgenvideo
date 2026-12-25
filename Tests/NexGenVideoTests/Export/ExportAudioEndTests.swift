import AVFoundation
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// An export keeps the film's sound to its exact end when its song and an effect layer have different sample rates:
/// the song prepared as the cut prepares it, 12 s long or ending between film frames and AAC frames (7198/600 s).
@Suite("Export audio end", .serialized)
@MainActor
struct ExportAudioEndTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let fps: Int
        let songRate: Int
        let effectRate: Int?
        let wholeSeconds: Bool
        /// 12 s, or 7198/600 s: on the movie's 1/600 s clock, but on no film frame at 24 or 30 fps and no AAC frame.
        var songSamples: Int { wholeSeconds ? 12 * songRate : 7198 * songRate / 600 }
        var testDescription: String {
            "\(fps) fps, song \(songRate) Hz \(wholeSeconds ? "12 s" : "7198/600 s"), " + (effectRate.map { "effect \($0) Hz" } ?? "no effect")
        }
    }

    nonisolated static let cases: [Case] = [24, 30].flatMap { fps in
        [true, false].flatMap { wholeSeconds in
            [(44_100, nil), (44_100, 48_000), (48_000, 44_100), (44_100, 44_100), (44_100, 96_000), (96_000, nil)]
                .map { Case(fps: fps, songRate: $0.0, effectRate: $0.1, wholeSeconds: wholeSeconds) }
        }
    }

    @Test(arguments: cases)
    func theExportedSoundEndsWhereTheSongEnds(_ value: Case) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-end-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let raw = try Self.tone(directory.appendingPathComponent("song.wav"), rate: value.songRate, samples: value.songSamples, frequency: 220)
        let songEnd = CMTime(value: CMTimeValue(value.songSamples), timescale: CMTimeScale(value.songRate))
        // The cut plays the song range the input media preparation exported.
        let song = directory.appendingPathComponent("song.m4a")
        _ = try await PipelineProductionInputMedia.exportRange(source: raw, range: CMTimeRange(start: .zero, duration: songEnd),
            modality: .audio, to: song)
        let renderSize = CGSize(width: 320, height: 180)
        let black = try await ImageVideoGenerator.blackVideo(size: renderSize)
        var manifest = MediaManifest()
        manifest.entries = [MediaManifestEntry(id: "song", name: "song", type: .audio, source: .external(absolutePath: song.path), duration: songEnd.seconds),
                            MediaManifestEntry(id: "black", name: "black", type: .video, source: .external(absolutePath: black.path), duration: 5)]
        var tracks = [Fixtures.videoTrack(clips: [Fixtures.clip(id: "picture", mediaRef: "black", start: 0, duration: value.fps)]),
                      Fixtures.audioTrack(clips: [Fixtures.clip(id: "song-clip", mediaRef: "song", mediaType: .audio, start: 0, duration: 12 * value.fps)])]
        if let rate = value.effectRate {
            let effect = try Self.tone(directory.appendingPathComponent("effect.wav"), rate: rate, samples: 2 * rate, frequency: 997)
            manifest.entries.append(MediaManifestEntry(id: "effect", name: "effect", type: .audio, source: .external(absolutePath: effect.path), duration: 2))
            tracks.append(Fixtures.audioTrack(clips: [Fixtures.clip(id: "effect-clip", mediaRef: "effect", mediaType: .audio,
                start: 0, duration: value.fps, trimStart: value.fps / 2, volume: 0.5)]))
        }
        let resolver = MediaResolver(manifest: { manifest }, projectURL: { nil })
        var timeline = Fixtures.timeline(fps: value.fps, tracks: tracks)
        timeline.width = Int(renderSize.width)
        timeline.height = Int(renderSize.height)
        let output = directory.appendingPathComponent("film.mp4")
        let exporter = ExportService()
        await exporter.export(timeline: timeline, resolver: resolver, format: .h264, resolution: .r720p, outputURL: output)
        #expect(exporter.error == nil, "\(exporter.error ?? "")")
        let film = AVURLAsset(url: output)
        var ends: [CMTime] = []
        for track in try await film.loadTracks(withMediaType: .audio) { ends.append(try await track.load(.timeRange).end) }
        let end = try #require(ends.max(by: { CMTimeCompare($0, $1) < 0 }))
        #expect(PipelineDeliveryStore.exactDurationMatches(actual: end, expected: songEnd),
                "The exported sound ends at \(end.value)/\(end.timescale) instead of \(songEnd.value)/\(songEnd.timescale).")
    }

    /// Only sources off the export's rate are copied, only over their used range, and the copies go with the export.
    @Test func onlyTheSourcesOffTheExportRateAreCopiedForTheExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-rates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song44 = try Self.tone(directory.appendingPathComponent("song44.wav"), rate: 44_100, samples: 12 * 44_100, frequency: 220)
        let effect44 = try Self.tone(directory.appendingPathComponent("effect44.wav"), rate: 44_100, samples: 2 * 44_100, frequency: 997)
        let effect48 = try Self.tone(directory.appendingPathComponent("effect48.wav"), rate: 48_000, samples: 2 * 48_000, frequency: 997)
        let song96 = try Self.tone(directory.appendingPathComponent("song96.wav"), rate: 96_000, samples: 12 * 96_000, frequency: 220)
        func timeline(_ song: String, _ effect: String?) -> Timeline {
            var tracks = [Fixtures.audioTrack(clips: [Fixtures.clip(id: "song-clip", mediaRef: song, mediaType: .audio, start: 0, duration: 360,
                trimStart: 90)])]
            if let effect {
                tracks.append(Fixtures.audioTrack(clips: [Fixtures.clip(id: "effect-clip", mediaRef: effect, mediaType: .audio, start: 0, duration: 30, trimStart: 15)]))
            }
            return Fixtures.timeline(fps: 30, tracks: tracks)
        }
        let urls = ["song44": song44, "effect44": effect44, "effect48": effect48, "song96": song96]
        let resolve: @Sendable (String) -> URL? = { urls[$0] }
        let same = try await ExportAudioRates.uniform(timeline("song44", "effect44"), resolveURL: resolve)
        #expect(same.copies.isEmpty && same.directory == nil)
        let mixed = try await ExportAudioRates.uniform(timeline("song44", "effect48"), resolveURL: resolve)
        let songClip = try #require(mixed.timeline.tracks[0].clips.first)
        #expect(mixed.copies.count == 1 && mixed.originals[songClip.mediaRef] == "song44")
        #expect(mixed.timeline.tracks[1].clips.first?.mediaRef == "effect48")
        let copy = try #require(mixed.copies[songClip.mediaRef])
        let file = try AVAudioFile(forReading: copy)
        // The copy starts a tenth of a second before the clip's first sample and keeps the clip on its exact source time.
        #expect(file.fileFormat.sampleRate == 48_000)
        #expect(songClip.trimStartFrame == 3)
        // From frame 87 (2.9 s) to the song's end at 12 s, at 48 kHz.
        #expect(file.length == 12 * 48_000 - 87 * 1_600)
        let copies = try #require(mixed.directory)
        #expect(FileManager.default.fileExists(atPath: copies.path))
        mixed.remove()
        #expect(!FileManager.default.fileExists(atPath: copies.path))
        let high = try await ExportAudioRates.uniform(timeline("song96", nil), resolveURL: resolve)
        let highCopy = try #require(high.copies.values.first)
        #expect(try AVAudioFile(forReading: highCopy).fileFormat.sampleRate == Double(ExportAudioRates.maximumRate))
        high.remove()
    }

    private static func tone(_ url: URL, rate: Int, samples: Int, frequency: Double) throws -> URL {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples)))
        buffer.frameLength = AVAudioFrameCount(samples)
        let data = try #require(buffer.floatChannelData?[0])
        for index in 0..<samples { data[index] = Float(0.2 * sin(2 * .pi * frequency * Double(index) / Double(rate))) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }
}
