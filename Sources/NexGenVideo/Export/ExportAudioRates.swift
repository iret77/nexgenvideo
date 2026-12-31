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
    /// Frames per converted block, so a long clip never needs its whole range in memory.
    nonisolated static let blockFrames: AVAudioFrameCount = 16_384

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
        let end: CMTime
    }

    /// The timeline unchanged when every source in the mix already has the export's rate; otherwise converted copies.
    nonisolated static func uniform(_ timeline: Timeline, resolveURL: @escaping @Sendable (String) -> URL?,
                                    isCancelled: @escaping @Sendable () -> Bool = { false }) async throws -> Prepared {
        let unchanged = Prepared(timeline: timeline, copies: [:], originals: [:], directory: nil)
        // Without a frame rate CompositionBuilder refuses the timeline itself.
        guard timeline.fps > 0 else { return unchanged }
        var sources: [Source] = []
        for (trackIndex, track) in timeline.tracks.enumerated() where track.type == .audio && !track.muted {
            for (clipIndex, clip) in track.clips.enumerated() where clip.mediaType != .text && clip.durationFrames > 0 {
                guard let url = resolveURL(clip.mediaRef) else { continue }
                let asset = AVURLAsset(url: url)
                // A source without sound is the composition's to report; a sound whose rate cannot be read fails here.
                guard let audio = try? await asset.loadTracks(withMediaType: .audio).first else { continue }
                guard let format = try? await audio.load(.formatDescriptions).first,
                      let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                      description.mSampleRate.isFinite, description.mSampleRate >= 1, description.mSampleRate.rounded() == description.mSampleRate,
                      let range = try? await audio.load(.timeRange), range.end.isNumeric else {
                    throw ConversionError(file: url.lastPathComponent, reason: "its sound format cannot be read")
                }
                sources.append(Source(clip: clip, trackIndex: trackIndex, clipIndex: clipIndex, url: url,
                    rate: Int(description.mSampleRate), end: range.end))
            }
        }
        guard let highest = sources.map(\.rate).max() else { return unchanged }
        let target = min(maximumRate, highest)
        let converting = sources.filter { $0.rate != target }
        guard !converting.isEmpty else { return unchanged }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("export-audio-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var result = timeline
            var copies: [String: URL] = [:], originals: [String: String] = [:]
            for source in converting {
                try checkCancellation(isCancelled)
                let fps = Int64(timeline.fps), rate = Int64(source.rate)
                let clip = source.clip
                let sourceFrames = clip.speed == 1.0 ? clip.durationFrames : max(1, Int(Double(clip.durationFrames) * clip.speed))
                // The copy starts on a frame whose time is a whole sample at both rates, at least a tenth of a second before
                // the clip's first sample, so the clip keeps its exact source position from a whole-frame trim.
                let step = lcm(fps / gcd(fps, rate), fps / gcd(fps, Int64(target)))
                let lead = max(0, Int64(clip.trimStartFrame) - max(1, fps / 10))
                let startFrame = lead / step * step
                let startSample = startFrame * rate / fps
                // Through a tenth of a second after the clip's last sample, or the end of the source's sound.
                let usedEnd = (Int64(clip.trimStartFrame + sourceFrames) * rate + fps - 1) / fps + rate / 10
                let soundEnd = Int64((source.end.seconds * Double(rate)).rounded(.up))
                let endSample = min(usedEnd, soundEnd)
                guard endSample > startSample else { continue }
                let reference = clip.mediaRef + "#export-audio-" + clip.id
                let copy = directory.appendingPathComponent(UUID().uuidString + ".caf")
                try await convert(source.url, from: startSample, to: endSample, rate: source.rate, target: target, into: copy,
                    isCancelled: isCancelled)
                var converted = clip
                converted.mediaRef = reference
                converted.trimStartFrame = clip.trimStartFrame - Int(startFrame)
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

    /// The sound of `range` in a file of its own at `maximumRate` when `url` has one sound above that rate, otherwise false.
    /// Apple's M4A export writes no higher rate and drops the last samples of a source it has to resample; from this copy it
    /// keeps the range's exact length.
    nonisolated static func writableCopy(of url: URL, range: CMTimeRange, into copy: URL) async throws -> Bool {
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        guard tracks.count == 1, let format = try await tracks[0].load(.formatDescriptions).first,
              let rate = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate,
              rate.isFinite, rate.rounded() == rate, rate > Double(maximumRate) else { return false }
        let clock = CMTimeScale(rate)
        // Each limit is rounded once: a rounded duration on a rounded start could read past the range and change its length.
        let start = CMTimeConvertScale(range.start, timescale: clock, method: .roundHalfAwayFromZero).value
        let end = CMTimeConvertScale(range.end, timescale: clock, method: .roundHalfAwayFromZero).value
        let frames = CMTimeConvertScale(range.duration, timescale: CMTimeScale(maximumRate), method: .roundHalfAwayFromZero).value
        guard end > start, frames > 0 else { return false }
        try await convert(url, from: start, to: end, rate: Int(rate), target: maximumRate, frames: frames, into: copy, isCancelled: { false })
        return true
    }

    private nonisolated static func checkCancellation(_ isCancelled: @Sendable () -> Bool) throws {
        if isCancelled() { throw CancellationError() }
        try Task.checkCancellation()
    }

    /// The sound of `[from, to)` at the source's own rate, each decoded block placed by its presentation time and every
    /// part without decoded sound (before the sound starts, in gaps, after it ends) silent, written at `target` in blocks.
    /// `frames` is the written length; without it, the nearest to the source's part.
    private nonisolated static func convert(_ url: URL, from start: Int64, to end: Int64, rate: Int, target: Int, frames: Int64? = nil, into copy: URL,
                                            isCancelled: @escaping @Sendable () -> Bool) async throws {
        let name = url.lastPathComponent
        func failure(_ reason: String) -> ConversionError { ConversionError(file: name, reason: reason) }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw failure("its sound cannot be decoded") }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(value: start, timescale: CMTimeScale(rate)),
                                       duration: CMTime(value: end - start, timescale: CMTimeScale(rate)))
        // Float samples at the source's own rate, channels and layout.
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true, AVLinearPCMIsBigEndianKey: false])
        guard reader.canAdd(trackOutput) else { throw failure("its sound cannot be read") }
        reader.add(trackOutput)
        guard reader.startReading() else { throw failure(reader.error?.localizedDescription ?? "reading did not start") }
        let feed = Feed(reader: reader, output: trackOutput, rate: rate, start: start, count: end - start, isCancelled: isCancelled)
        let input = try feed.format(failure)
        guard let layout = input.channelLayout ?? discreteLayout(input.channelCount) else { throw failure("its channel layout cannot be kept") }
        let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(target), interleaved: false, channelLayout: layout)
        guard let converter = AVAudioConverter(from: input, to: output) else { throw failure("its sound cannot be converted") }
        let file = try AVAudioFile(forWriting: copy, settings: output.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        // The nearest whole sample, so the copy is never more than half a sample off its range.
        let expected = frames ?? ((end - start) * Int64(target) + Int64(rate) / 2) / Int64(rate)
        var written: Int64 = 0
        while written < expected {
            try checkCancellation(isCancelled)
            guard let block = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: blockFrames) else { throw failure("no block could be allocated") }
            var conversionError: NSError?
            let status = converter.convert(to: block, error: &conversionError) { _, inputStatus in feed.next(inputStatus) }
            if let feedError = feed.error { throw failure(feedError) }
            if feed.cancelled { throw CancellationError() }
            if status == .error || conversionError != nil { throw failure(conversionError?.localizedDescription ?? "the rate conversion failed") }
            if block.frameLength == 0 {
                // The converter has flushed everything; the rounding of its last sample is filled with silence.
                guard let silence = silent(output, frames: AVAudioFrameCount(min(Int64(blockFrames), expected - written))) else {
                    throw failure("no block could be allocated")
                }
                try file.write(from: silence)
                written += Int64(silence.frameLength)
                continue
            }
            block.frameLength = AVAudioFrameCount(min(Int64(block.frameLength), expected - written))
            try file.write(from: block)
            written += Int64(block.frameLength)
        }
    }

    /// Pulls decoded blocks for the converter, in source order and placed by presentation time.
    private final class Feed: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let rate: Int
        let start: Int64
        let count: Int64
        let isCancelled: @Sendable () -> Bool
        /// Samples handed to the converter, relative to `start`.
        private var cursor: Int64 = 0
        private var pending: CMSampleBuffer?
        private var finished = false
        private var inputFormat: AVAudioFormat?
        private(set) var error: String?
        private(set) var cancelled = false

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, rate: Int, start: Int64, count: Int64,
             isCancelled: @escaping @Sendable () -> Bool) {
            self.reader = reader; self.output = output; self.rate = rate; self.start = start; self.count = count
            self.isCancelled = isCancelled
        }

        /// The decoded format, read from the first block; a source with no decoded block is read as silent mono.
        func format(_ failure: (String) -> ConversionError) throws -> AVAudioFormat {
            pending = output.copyNextSampleBuffer()
            if reader.status == .failed { throw failure(reader.error?.localizedDescription ?? "reading failed") }
            if let pending, let description = CMSampleBufferGetFormatDescription(pending) {
                guard let format = AVAudioFormat(cmAudioFormatDescription: description) as AVAudioFormat?,
                      format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
                      format.sampleRate == Double(rate) else { throw failure("its decoded sound has another format") }
                inputFormat = format
                return format
            }
            guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false) else {
                throw failure("its sound cannot be decoded")
            }
            inputFormat = mono
            return mono
        }

        func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            if isCancelled() || Task.isCancelled { cancelled = true; status.pointee = .endOfStream; return nil }
            guard let format = inputFormat, cursor < count else { status.pointee = .endOfStream; return nil }
            while true {
                let buffer: CMSampleBuffer?
                if let pending { buffer = pending; self.pending = nil } else if finished { buffer = nil } else {
                    buffer = output.copyNextSampleBuffer()
                    if buffer == nil {
                        finished = true
                        if reader.status == .failed { error = reader.error?.localizedDescription ?? "reading failed"; status.pointee = .endOfStream; return nil }
                    }
                }
                guard let buffer else {
                    // After the last decoded block: silence up to the copy's end.
                    return silence(min(count - cursor, Int64(ExportAudioRates.blockFrames)), format: format, status: status)
                }
                let frames = Int64(CMSampleBufferGetNumSamples(buffer))
                let time = CMSampleBufferGetPresentationTimeStamp(buffer)
                let position = time.isNumeric ? Int64((time.seconds * Double(rate)).rounded()) - start : cursor
                if position > cursor {
                    // A part without decoded sound before this block plays as silence.
                    pending = buffer
                    return silence(min(position - cursor, count - cursor, Int64(ExportAudioRates.blockFrames)), format: format, status: status)
                }
                // Samples before the cursor were already handed over; samples past the copy's end are not needed.
                let skip = cursor - position
                let take = min(frames - skip, count - cursor)
                guard take > 0 else { if cursor >= count { status.pointee = .endOfStream; return nil }; continue }
                guard let whole = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                      let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(take)) else {
                    error = "no block could be allocated"; status.pointee = .endOfStream; return nil
                }
                // The length first: it sizes the buffer list the copy checks its space against.
                whole.frameLength = AVAudioFrameCount(frames)
                let copied = CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(frames),
                    into: whole.mutableAudioBufferList)
                guard copied == noErr else {
                    error = "a decoded block cannot be copied (OSStatus \(copied))"; status.pointee = .endOfStream; return nil
                }
                for channel in 0..<Int(format.channelCount) {
                    guard let from = whole.floatChannelData?[channel], let to = part.floatChannelData?[channel] else { continue }
                    to.update(from: from + Int(skip), count: Int(take))
                }
                part.frameLength = AVAudioFrameCount(take)
                cursor += take
                status.pointee = .haveData
                return part
            }
        }

        private func silence(_ frames: Int64, format: AVAudioFormat,
                             status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            guard frames > 0, let buffer = ExportAudioRates.silent(format, frames: AVAudioFrameCount(frames)) else {
                status.pointee = .endOfStream; return nil
            }
            cursor += frames
            status.pointee = .haveData
            return buffer
        }
    }

    nonisolated static func silent(_ format: AVAudioFormat, frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) { buffer.floatChannelData?[channel].update(repeating: 0, count: Int(frames)) }
        return buffer
    }

    /// A layout for a source that declares none: its channels in order.
    private nonisolated static func discreteLayout(_ channels: AVAudioChannelCount) -> AVAudioChannelLayout? {
        switch channels {
        case 1: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Mono)
        case 2: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Stereo)
        default: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))
        }
    }

    private nonisolated static func gcd(_ a: Int64, _ b: Int64) -> Int64 { b == 0 ? abs(a) : gcd(b, a % b) }
    private nonisolated static func lcm(_ a: Int64, _ b: Int64) -> Int64 { a / gcd(a, b) * b }
}
