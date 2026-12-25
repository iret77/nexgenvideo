import AVFoundation
import Foundation

/// The sources of an export's sound at one sample rate. AVAssetExportSession resamples when it mixes sources of
/// different rates and loses a source's last samples on the way; the movie's 1/600 s clock then ends the film's sound a
/// tick early. So before the composition is built, every source in the mix whose rate differs from the export's rate is
/// replaced, for this export only, by a copy of the range its clip uses at that rate. The copies are inputs of the
/// composition only: review, delivery and hash checks keep reading the original files, and the preview never sees them.
enum ExportAudioRates {
    /// The highest rate the export writes without resampling.
    nonisolated static let maximumRate = 48_000

    struct Prepared: @unchecked Sendable {
        /// The render timeline whose converted clips name their copies.
        let timeline: Timeline
        /// Copy media reference → converted range file.
        let copies: [String: URL]
        /// Copy media reference → original media reference.
        let originals: [String: String]
        let directory: URL?

        func resolveURL(_ original: @escaping @Sendable (String) -> URL?) -> @Sendable (String) -> URL? {
            let copies = copies
            return { reference in copies[reference] ?? original(reference) }
        }

        /// Offline or unprocessable references named as the timeline names them.
        func restoring(_ references: Set<String>) -> Set<String> {
            Set(references.map { originals[$0] ?? $0 })
        }

        func remove() {
            if let directory { try? FileManager.default.removeItem(at: directory) }
        }
    }

    struct ConversionError: LocalizedError {
        let file: String
        let reason: String
        var errorDescription: String? { "The export could not bring the sound of \(file) to the film's sample rate: \(reason)" }
    }

    private struct Source {
        let clip: Clip
        let trackIndex: Int
        let clipIndex: Int
        let url: URL
        let rate: Int
        let channels: AVAudioChannelCount
        let samples: Int64
    }

    /// The timeline unchanged when every source in the mix already has the export's rate; otherwise converted copies.
    nonisolated static func uniform(_ timeline: Timeline, resolveURL: @escaping @Sendable (String) -> URL?) async throws -> Prepared {
        var sources: [Source] = []
        for (trackIndex, track) in timeline.tracks.enumerated() where track.type == .audio && !track.muted {
            for (clipIndex, clip) in track.clips.enumerated() where clip.mediaType != .text && clip.durationFrames > 0 {
                guard let url = resolveURL(clip.mediaRef) else { continue }
                let asset = AVURLAsset(url: url)
                guard let audio = try? await asset.loadTracks(withMediaType: .audio).first,
                      let format = try? await audio.load(.formatDescriptions).first,
                      let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                      description.mSampleRate.isFinite, description.mSampleRate > 0, description.mSampleRate.rounded() == description.mSampleRate,
                      let range = try? await audio.load(.timeRange) else { continue }
                let rate = Int(description.mSampleRate)
                let samples = Int64((range.end.seconds * Double(rate)).rounded())
                sources.append(Source(clip: clip, trackIndex: trackIndex, clipIndex: clipIndex, url: url, rate: rate,
                    channels: AVAudioChannelCount(max(1, description.mChannelsPerFrame)), samples: samples))
            }
        }
        guard let highest = sources.map(\.rate).max() else { return Prepared(timeline: timeline, copies: [:], originals: [:], directory: nil) }
        let target = min(maximumRate, highest)
        let converting = sources.filter { $0.rate != target }
        guard !converting.isEmpty else { return Prepared(timeline: timeline, copies: [:], originals: [:], directory: nil) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("export-audio-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var result = timeline
            var copies: [String: URL] = [:], originals: [String: String] = [:]
            for source in converting {
                try Task.checkCancellation()
                let fps = timeline.fps
                let clip = source.clip
                let sourceFrames = clip.speed == 1.0 ? clip.durationFrames : max(1, Int(Double(clip.durationFrames) * clip.speed))
                // The copy starts on a frame whose time is a whole sample at both rates, at least a tenth of a second before
                // the clip's first sample, so the clip keeps its exact source position from a whole-frame trim.
                let step = lcm(fps / gcd(fps, source.rate), fps / gcd(fps, target))
                let lead = max(0, clip.trimStartFrame - max(1, fps / 10))
                let startFrame = lead / step * step
                let startSample = Int64(startFrame) * Int64(source.rate) / Int64(fps)
                let usedEnd = Int64(((Double(clip.trimStartFrame + sourceFrames) / Double(fps)) * Double(source.rate)).rounded(.up))
                let endSample = min(source.samples, usedEnd + Int64(source.rate / 10))
                guard endSample > startSample else { continue }
                let reference = clip.mediaRef + "#export-audio-" + clip.id
                let copy = directory.appendingPathComponent(UUID().uuidString + ".caf")
                try await convert(source.url, from: startSample, to: endSample, rate: source.rate, channels: source.channels,
                    target: target, into: copy)
                var converted = clip
                converted.mediaRef = reference
                converted.trimStartFrame = clip.trimStartFrame - startFrame
                result.tracks[source.trackIndex].clips[source.clipIndex] = converted
                copies[reference] = copy
                originals[reference] = clip.mediaRef
            }
            return Prepared(timeline: result, copies: copies, originals: originals, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Decodes `[from, to)` of the source's sound at its own rate and writes it at `target`, sample-aligned at both ends.
    private nonisolated static func convert(_ url: URL, from start: Int64, to end: Int64, rate: Int, channels: AVAudioChannelCount,
                                            target: Int, into copy: URL) async throws {
        let name = url.lastPathComponent
        func failure(_ reason: String) -> ConversionError { ConversionError(file: name, reason: reason) }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: channels, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(target), channels: channels, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { throw failure("its sound cannot be decoded") }
        let count = AVAudioFrameCount(end - start)
        guard let whole = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: count) else { throw failure("the range is too long") }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(value: start, timescale: CMTimeScale(rate)),
                                       duration: CMTime(value: end - start, timescale: CMTimeScale(rate)))
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: Int(channels)])
        guard reader.canAdd(trackOutput) else { throw failure("its sound cannot be read") }
        reader.add(trackOutput)
        guard reader.startReading() else { throw failure(reader.error?.localizedDescription ?? "reading did not start") }
        while let buffer = trackOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(buffer))
            let room = count - whole.frameLength
            guard frames > 0, room > 0, let chunk = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames) else { continue }
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(frames),
                    into: chunk.mutableAudioBufferList) == noErr else { throw failure("a decoded block cannot be copied") }
            chunk.frameLength = frames
            let taken = min(frames, room)
            for channel in 0..<Int(channels) {
                guard let from = chunk.floatChannelData?[channel], let to = whole.floatChannelData?[channel] else { continue }
                (to + Int(whole.frameLength)).update(from: from, count: Int(taken))
            }
            whole.frameLength += taken
        }
        if reader.status == .failed { throw failure(reader.error?.localizedDescription ?? "reading failed") }
        guard whole.frameLength == count else {
            throw failure("its decoded sound has \(whole.frameLength) of \(count) samples in the used range")
        }
        let expected = AVAudioFrameCount((Double(count) * Double(target) / Double(rate)).rounded())
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: expected + 4096) else { throw failure("the range is too long") }
        nonisolated(unsafe) var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            if supplied { inputStatus.pointee = .endOfStream; return nil }
            supplied = true; inputStatus.pointee = .haveData; return whole
        }
        if status == .error || error != nil { throw failure(error?.localizedDescription ?? "the rate conversion failed") }
        guard converted.frameLength >= expected else {
            throw failure("the converted sound has \(converted.frameLength) of \(expected) samples")
        }
        converted.frameLength = expected
        let file = try AVAudioFile(forWriting: copy, settings: output.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: converted)
    }

    private nonisolated static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? abs(a) : gcd(b, a % b) }
    private nonisolated static func lcm(_ a: Int, _ b: Int) -> Int { a / gcd(a, b) * b }
}
