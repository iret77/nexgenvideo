import AVFoundation
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// Measures where a 12 s film's sound ends when its song and an effect layer have different sample rates, and what
/// each candidate export path keeps. Prints one line per variant.
@Suite("Export audio rate measurement", .serialized)
@MainActor
struct ExportAudioRateMeasurement {
    @Test func measureMixedRates() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-rate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func tone(_ name: String, rate: Double, seconds: Double, frequency: Double) throws -> URL {
            let url = directory.appendingPathComponent(name)
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let frames = AVAudioFrameCount(rate * seconds)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            let data = try #require(buffer.floatChannelData?[0])
            for index in 0..<Int(frames) { data[index] = Float(0.2 * sin(2 * .pi * frequency * Double(index) / rate)) }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            return url
        }
        // The cut uses the song range the input media preparation exports as M4A.
        func prepared(_ source: URL, _ name: String) async throws -> URL {
            let staged = directory.appendingPathComponent(name)
            _ = try await PipelineProductionInputMedia.exportRange(source: source,
                range: CMTimeRange(start: .zero, duration: CMTime(value: 12, timescale: 1)), modality: .audio, to: staged)
            return staged
        }
        func resampled(_ source: URL, rate: Double, _ name: String) throws -> URL {
            let input = try AVAudioFile(forReading: source)
            let target = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: input.processingFormat.channelCount))
            let converter = try #require(AVAudioConverter(from: input.processingFormat, to: target))
            let whole = try #require(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length)))
            try input.read(into: whole)
            let capacity = AVAudioFrameCount((Double(input.length) * rate / input.processingFormat.sampleRate).rounded(.up)) + 1024
            let out = try #require(AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity))
            nonisolated(unsafe) var supplied = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if supplied { status.pointee = .endOfStream; return nil }
                supplied = true; status.pointee = .haveData; return whole
            }
            if let error { throw error }
            let url = directory.appendingPathComponent(name)
            try AVAudioFile(forWriting: url, settings: target.settings).write(from: out)
            return url
        }
        let song44 = try await prepared(try tone("song44.wav", rate: 44_100, seconds: 12, frequency: 220), "song44.m4a")
        let song48 = try await prepared(try tone("song48.wav", rate: 48_000, seconds: 12, frequency: 220), "song48.m4a")
        let effect48 = try tone("effect48.wav", rate: 48_000, seconds: 2, frequency: 997)
        let effect44 = try tone("effect44.wav", rate: 44_100, seconds: 2, frequency: 997)
        let effect48to44 = try resampled(effect48, rate: 44_100, "effect48to44.wav")
        let song44to48 = try resampled(song44, rate: 48_000, "song44to48.wav")
        let renderSize = CGSize(width: 320, height: 180)
        let black = try await ImageVideoGenerator.blackVideo(size: renderSize)
        func timeline(song: URL, effect: URL?) -> (Timeline, MediaResolver) {
            var manifest = MediaManifest()
            manifest.entries = [MediaManifestEntry(id: "song", name: "song", type: .audio, source: .external(absolutePath: song.path), duration: 12),
                                MediaManifestEntry(id: "black", name: "black", type: .video, source: .external(absolutePath: black.path), duration: 5)]
            var tracks = [Fixtures.videoTrack(clips: [Fixtures.clip(id: "picture", mediaRef: "black", start: 0, duration: 30)]),
                          Fixtures.audioTrack(clips: [Fixtures.clip(id: "song-clip", mediaRef: "song", mediaType: .audio, start: 0, duration: 360)])]
            if let effect {
                manifest.entries.append(MediaManifestEntry(id: "effect", name: "effect", type: .audio, source: .external(absolutePath: effect.path), duration: 2))
                tracks.append(Fixtures.audioTrack(clips: [Fixtures.clip(id: "effect-clip", mediaRef: "effect", mediaType: .audio,
                    start: 0, duration: 30, trimStart: 15, volume: 0.5)]))
            }
            var value = Fixtures.timeline(fps: 30, tracks: tracks)
            value.width = Int(renderSize.width); value.height = Int(renderSize.height)
            return (value, MediaResolver(manifest: { manifest }, projectURL: { nil }))
        }
        func measure(_ url: URL) async throws -> [String: Any] {
            let asset = AVURLAsset(url: url)
            var rows: [[String: Any]] = []
            for track in try await asset.loadTracks(withMediaType: .audio) {
                let range = try await track.load(.timeRange)
                let format = try await track.load(.formatDescriptions).first
                let rate = format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 0
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
                reader.add(output)
                reader.startReading()
                var samples = 0
                while let buffer = output.copyNextSampleBuffer() { samples += CMSampleBufferGetNumSamples(buffer) }
                rows.append(["end": "\(range.end.value)/\(range.end.timescale)", "endSeconds": range.end.seconds,
                             "sampleRate": rate, "decodedSamples": samples, "missingSamples": Int(rate * 12) - samples])
            }
            return ["audio": rows, "duration": try await asset.load(.duration).seconds]
        }
        func export(_ label: String, song: URL, effect: URL?) async throws {
            let (value, resolver) = timeline(song: song, effect: effect)
            let output = directory.appendingPathComponent(label + ".mp4")
            let exporter = ExportService()
            await exporter.export(timeline: value, resolver: resolver, format: .h264, resolution: .r720p, outputURL: output)
            var row = try await measure(output)
            row["variant"] = label; row["error"] = exporter.error ?? ""
            print("[export-audio-rate] " + String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self))
        }
        // Candidate (ii): the composition's mix read as one 48 kHz stream and written with AVAssetWriter.
        func writerMix(_ label: String, song: URL, effect: URL?, movieTimeScale: CMTimeScale?) async throws {
            let (value, resolver) = timeline(song: song, effect: effect)
            let built = try await CompositionBuilder.build(timeline: value, resolveURL: { resolver.resolveURL(for: $0) }, renderSize: renderSize)
            let reader = try AVAssetReader(asset: built.composition)
            let output = AVAssetReaderAudioMixOutput(audioTracks: built.composition.tracks(withMediaType: .audio), audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            output.audioMix = built.audioMix
            reader.add(output)
            let url = directory.appendingPathComponent(label + ".mp4")
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            if let movieTimeScale { writer.movieTimeScale = movieTimeScale }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVEncoderBitRateKey: 192_000])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            reader.startReading(); writer.startWriting(); writer.startSession(atSourceTime: .zero)
            while let buffer = output.copyNextSampleBuffer() {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                _ = input.append(buffer)
            }
            input.markAsFinished()
            await writer.finishWriting()
            var row = try await measure(url)
            row["variant"] = label; row["error"] = writer.error?.localizedDescription ?? ""
            print("[export-audio-rate] " + String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self))
        }
        try await export("A song44 alone", song: song44, effect: nil)
        try await export("B song44 + effect48", song: song44, effect: effect48)
        try await export("C song48 + effect44", song: song48, effect: effect44)
        try await export("D song44 + effect44", song: song44, effect: effect44)
        try await export("B-i effect brought to 44.1", song: song44, effect: effect48to44)
        try await export("B-i song brought to 48", song: song44to48, effect: effect48)
        try await writerMix("B-ii writer mix 48k movie 48000", song: song44, effect: effect48, movieTimeScale: 48_000)
        try await writerMix("B-ii writer mix 48k movie default", song: song44, effect: effect48, movieTimeScale: nil)
        try await writerMix("A-ii writer mix 48k movie 48000", song: song44, effect: nil, movieTimeScale: 48_000)
    }
}
