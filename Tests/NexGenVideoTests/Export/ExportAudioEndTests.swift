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

    struct SongRange: CustomTestStringConvertible, Sendable {
        let rate: Int
        /// Film frames a second; at 48 fps a 44.1 or 88.2 kHz song's frames fall between its samples.
        let fps: Int
        var testDescription: String { "\(rate) Hz at \(fps) fps" }
    }

    nonisolated static let ranges: [SongRange] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000].flatMap { rate in
        [30, 48].map { SongRange(rate: rate, fps: $0) }
    }

    /// A song range prepared for the cut has the range's length and keeps its sound in place, whatever the song's rate.
    @Test(arguments: ranges)
    func aPreparedSongRangeKeepsItsLengthAndPlace(_ value: SongRange) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-range-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = try Self.pulses(directory.appendingPathComponent("song.wav"), rate: value.rate, seconds: 4, at: 2, amplitudes: [0.5])
        // The clock the cut uses: every film frame and every sample of the song on a whole tick. From frame 31 for 77 frames.
        var (a, b) = (value.rate, value.fps)
        while b != 0 { (a, b) = (b, a % b) }
        let ticks = value.rate / a * value.fps
        let start = CMTime(value: CMTimeValue(31 * ticks / value.fps), timescale: CMTimeScale(ticks))
        let duration = CMTime(value: CMTimeValue(77 * ticks / value.fps), timescale: CMTimeScale(ticks))
        let output = directory.appendingPathComponent("range.m4a")
        let measured = try await PipelineProductionInputMedia.exportRange(source: song, range: CMTimeRange(start: start, duration: duration),
            modality: .audio, to: output)
        let sample = CMTime(value: 1, timescale: CMTimeScale(min(value.rate, ExportAudioRates.maximumRate)))
        #expect(CMTimeCompare(CMTimeAbsoluteValue(CMTimeSubtract(measured, duration)), sample) <= 0)
        let file = try AVAudioFile(forReading: output)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData?[0])
        let peak = (0..<Int(buffer.frameLength)).max { abs(samples[$0]) < abs(samples[$1]) } ?? -1
        let expected = (2 - start.seconds) * file.processingFormat.sampleRate
        #expect(abs(Double(peak) - expected) <= 2, "the pulse is at sample \(peak) instead of \(expected)")
    }

    /// 88.2 kHz on a clock of half samples: 176,401 ticks are 48,000.27 written samples and 176,402 are 48,000.54.
    @Test(arguments: [(176_401, 48_000), (176_402, 48_001)])
    func theWrittenLengthIsRoundedOnceFromTheRange(ticks: Int64, written: Int64) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-round-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = try Self.tone(directory.appendingPathComponent("song.wav"), rate: 88_200, samples: 2 * 88_200, frequency: 220)
        let copy = directory.appendingPathComponent("range.caf")
        let range = CMTimeRange(start: CMTime(value: 1, timescale: 176_400), duration: CMTime(value: ticks, timescale: 176_400))
        #expect(try await ExportAudioRates.writableCopy(of: song, range: range, into: copy))
        #expect(try AVAudioFile(forReading: copy).length == written)
    }

    /// Saving a range as media keeps its sound to the range's end when song and effect have different rates.
    @Test func aRenderedTimelineRangeKeepsItsSoundToTheEnd() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = try Self.tone(directory.appendingPathComponent("song.wav"), rate: 44_100, samples: 4 * 44_100, frequency: 220)
        let effect = try Self.tone(directory.appendingPathComponent("effect.wav"), rate: 48_000, samples: 2 * 48_000, frequency: 997)
        let black = try await ImageVideoGenerator.blackVideo(size: CGSize(width: 320, height: 180))
        var manifest = MediaManifest()
        manifest.entries = [MediaManifestEntry(id: "song", name: "song", type: .audio, source: .external(absolutePath: song.path), duration: 4),
                            MediaManifestEntry(id: "effect", name: "effect", type: .audio, source: .external(absolutePath: effect.path), duration: 2),
                            MediaManifestEntry(id: "black", name: "black", type: .video, source: .external(absolutePath: black.path), duration: 5)]
        var timeline = Fixtures.timeline(fps: 30, tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "picture", mediaRef: "black", start: 0, duration: 120)]),
            Fixtures.audioTrack(clips: [Fixtures.clip(id: "song-clip", mediaRef: "song", mediaType: .audio, start: 0, duration: 120)]),
            Fixtures.audioTrack(clips: [Fixtures.clip(id: "effect-clip", mediaRef: "effect", mediaType: .audio, start: 30, duration: 30)])])
        timeline.width = 320
        timeline.height = 180
        let resolver = MediaResolver(manifest: { manifest }, projectURL: { nil })
        let output = try await TimelineRenderer.render(timeline: timeline, resolver: resolver, startFrame: 30, frameCount: 90)
        defer { try? FileManager.default.removeItem(at: output) }
        let track = try #require(try await AVURLAsset(url: output).loadTracks(withMediaType: .audio).first)
        let end = try await track.load(.timeRange).end, expected = CMTime(value: 3, timescale: 1)
        #expect(PipelineDeliveryStore.exactDurationMatches(actual: end, expected: expected), "The sound ends at \(end.value)/\(end.timescale).")
    }

    struct Placement: CustomTestStringConvertible, Sendable {
        enum Kind: String, Sendable { case wav, stereoM4A, movStartingAtOneSecond, surround, trimmed, speed }
        let kind: Kind
        var testDescription: String { kind.rawValue }
    }

    nonisolated static let placements: [Placement] = ([.wav, .stereoM4A, .movStartingAtOneSecond, .surround, .trimmed, .speed]
        as [Placement.Kind]).map { Placement(kind: $0) }

    /// A pulse at a known source time comes out of the 48 kHz copy at the same film time within one sample, on its own
    /// channel, with its level; the copy keeps the source's channel count.
    @Test(arguments: placements)
    func aSourcePulseKeepsItsFilmTimeChannelAndLevel(_ value: Placement) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-place-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let rate = 44_100, fps = 30
        // Pulse centres on 1/300 s, a whole sample at 44.1 and 48 kHz; per channel amplitude, zero for a silent channel.
        let pulseTime = 2.0
        var amplitudes: [Float] = [0.5]
        var trimStart = 30, duration = 60, speed = 1.0
        var soundStart = 0.0
        let source: URL
        // The file and time to read the source's own decoded pulse level from.
        var reference: (url: URL, time: Double)? = nil
        switch value.kind {
        case .wav:
            source = try Self.pulses(directory.appendingPathComponent("wav.wav"), rate: rate, seconds: 4, at: pulseTime, amplitudes: amplitudes)
        case .stereoM4A:
            amplitudes = [0.5, 0.25]
            let wav = try Self.pulses(directory.appendingPathComponent("stereo.wav"), rate: rate, seconds: 4, at: pulseTime, amplitudes: amplitudes)
            source = directory.appendingPathComponent("stereo.m4a")
            _ = try await PipelineProductionInputMedia.exportRange(source: wav, range: CMTimeRange(start: .zero, duration: CMTime(value: 4, timescale: 1)),
                modality: .audio, to: source)
        case .movStartingAtOneSecond:
            // The sound starts at 1 s of the movie; the clip uses 1 s to 2 s, so the copy begins before the sound.
            soundStart = 1
            let wav = try Self.pulses(directory.appendingPathComponent("late.wav"), rate: rate, seconds: 2, at: 0.5, amplitudes: amplitudes)
            source = try await Self.movie(directory.appendingPathComponent("late.mov"), sound: wav, startingAt: 1)
            reference = (wav, 0.5)
            duration = 30
        case .surround:
            amplitudes = [0, 0, 0.5, 0, 0, 0]
            source = try Self.pulses(directory.appendingPathComponent("surround.wav"), rate: rate, seconds: 4, at: pulseTime, amplitudes: amplitudes)
        case .trimmed:
            trimStart = 45
            source = try Self.pulses(directory.appendingPathComponent("trimmed.wav"), rate: rate, seconds: 4, at: pulseTime, amplitudes: amplitudes)
        case .speed:
            speed = 2
            duration = 30
            source = try Self.pulses(directory.appendingPathComponent("speed.wav"), rate: rate, seconds: 4, at: pulseTime, amplitudes: amplitudes)
        }
        let absolutePulse = soundStart + (value.kind == .movStartingAtOneSecond ? 0.5 : pulseTime)
        let effect = try Self.tone(directory.appendingPathComponent("effect48.wav"), rate: 48_000, samples: 2 * 48_000, frequency: 997)
        let urls = ["source": source, "effect": effect]
        let resolve: @Sendable (String) -> URL? = { urls[$0] }
        var clip = Fixtures.clip(id: "source-clip", mediaRef: "source", mediaType: .audio, start: 0, duration: duration, trimStart: trimStart)
        clip.speed = speed
        let timeline = Fixtures.timeline(fps: fps, tracks: [Fixtures.audioTrack(clips: [clip]),
            Fixtures.audioTrack(clips: [Fixtures.clip(id: "effect-clip", mediaRef: "effect", mediaType: .audio, start: 0, duration: 30)])])
        let prepared = try await ExportAudioRates.uniform(timeline, resolveURL: resolve)
        defer { prepared.remove() }
        let converted = try #require(prepared.timeline.tracks[0].clips.first)
        let copy = try AVAudioFile(forReading: try #require(prepared.copies[converted.mediaRef]))
        #expect(copy.fileFormat.sampleRate == 48_000)
        #expect(copy.fileFormat.channelCount == AVAudioChannelCount(amplitudes.count))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: copy.processingFormat, frameCapacity: AVAudioFrameCount(copy.length)))
        try copy.read(into: buffer)
        // The copy starts `trimStart - trim'` frames into the source; the clip's film time of the pulse follows from it.
        let copyStart = Double(trimStart - converted.trimStartFrame) / Double(fps)
        let expected = Int(((absolutePulse - copyStart) * 48_000).rounded())
        let level = try Self.peak(of: reference?.url ?? source, at: reference?.time ?? absolutePulse, channels: amplitudes.count)
        for (channel, amplitude) in amplitudes.enumerated() {
            let samples = try #require(buffer.floatChannelData?[channel])
            let frames = Int(buffer.frameLength)
            let index = (0..<frames).max { abs(samples[$0]) < abs(samples[$1]) } ?? -1
            if amplitude == 0 {
                #expect(abs(samples[index]) < 0.001, "channel \(channel) gained sound")
                continue
            }
            #expect(abs(index - expected) <= 1, "channel \(channel): the pulse is at sample \(index) instead of \(expected)")
            #expect(abs(abs(samples[index]) - level[channel]) <= 0.01 * level[channel],
                    "channel \(channel): the pulse level \(samples[index]) differs from \(level[channel])")
        }
    }

    /// A Gaussian pulse of 0.5 ms around `at` on each channel with a nonzero amplitude.
    private static func pulses(_ url: URL, rate: Int, seconds: Int, at time: Double, amplitudes: [Float]) throws -> URL {
        let layout: AVAudioChannelLayout = amplitudes.count == 6
            ? try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
            : try #require(AVAudioChannelLayout(layoutTag: amplitudes.count == 2 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_Mono))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), interleaved: false, channelLayout: layout)
        let frames = rate * seconds
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let centre = time * Double(rate), sigma = 0.0005 * Double(rate)
        for (channel, amplitude) in amplitudes.enumerated() {
            let data = try #require(buffer.floatChannelData?[channel])
            for index in 0..<frames {
                let x = (Double(index) - centre) / sigma
                data[index] = amplitude * Float(exp(-0.5 * x * x))
            }
        }
        try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false).write(from: buffer)
        return url
    }

    /// The source's own decoded peak around the pulse, per channel.
    private static func peak(of url: URL, at time: Double, channels: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let centre = Int((time * file.processingFormat.sampleRate).rounded())
        return (0..<channels).map { channel in
            guard let data = buffer.floatChannelData?[channel] else { return 0 }
            let range = max(0, centre - 200)..<min(Int(buffer.frameLength), centre + 200)
            return range.map { abs(data[$0]) }.max() ?? 0
        }
    }

    /// A movie whose only track is `sound`, starting at `startingAt` seconds.
    private static func movie(_ url: URL, sound: URL, startingAt start: Double) async throws -> URL {
        let composition = AVMutableComposition()
        let asset = AVURLAsset(url: sound)
        let source = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let range = try await source.load(.timeRange)
        let track = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try track.insertTimeRange(range, of: source, at: CMTime(seconds: start, preferredTimescale: 600))
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: url, as: .mov)
        return url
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
