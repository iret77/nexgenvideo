import AVFoundation
import Foundation
import Testing
@testable import NexGenVideo

/// A single `AVAudioFile.read` returned 239,616 of 240,000 frames of such a file, so the frame count here is not a multiple of 1024.
@Suite("Audio files are read to their last sample")
struct AudioFileReadToEndTests {
    private static let frames = 240_000

    /// A rising ramp, different per channel, so every lost, repeated or swapped sample changes a value.
    private static func value(_ index: Int, _ channel: Int) -> Float {
        Float(index + 1) / Float(frames) * (channel == 0 ? 0.5 : -0.25)
    }

    private static func ramp(rate: Double, channels: AVAudioChannelCount) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("read-to-end-\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<Int(channels) {
            let data = try #require(buffer.floatChannelData?[channel])
            for index in 0..<frames { data[index] = value(index, channel) }
        }
        try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false).write(from: buffer)
        return url
    }

    /// Index of the first sample that differs from the ramp, or nil.
    private static func mismatch(_ samples: [Float], channel: Int, from start: Int = 0) -> Int? {
        samples.indices.first { abs(samples[$0] - value($0 + start, channel)) > 0.0001 }
    }

    @Test(arguments: [false, true])
    func joinsBlocksWithoutLosingFrames(interleaved: Bool) throws {
        let url = try Self.ramp(rate: 48_000, channels: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: interleaved)
        let start = 100
        file.framePosition = AVAudioFramePosition(start)
        let buffer = try file.readToEnd(blockSize: 1_000)
        try #require(Int(buffer.frameLength) == Self.frames - start)
        let data = try #require(buffer.floatChannelData)
        for channel in 0..<2 {
            let samples = (0..<Int(buffer.frameLength)).map { interleaved ? data[0][$0 * 2 + channel] : data[channel][$0] }
            #expect(Self.mismatch(samples, channel: channel, from: start) == nil)
        }
    }

    @Test func stemSeparationReadsTheWholeSong() throws {
        let url = try Self.ramp(rate: 44_100, channels: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let song = try DemucsStemSeparator.loadStereo44k(url)
        try #require(song.left.count == Self.frames && song.right.count == Self.frames, "\(song.left.count)")
        #expect(Self.mismatch(song.left, channel: 0) == nil && Self.mismatch(song.right, channel: 1) == nil)
    }

    @Test func beatDetectionReadsTheWholeSong() throws {
        let url = try Self.ramp(rate: 22_050, channels: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let song = try BeatThisDetector.loadMono22k(url)
        try #require(song.count == Self.frames, "\(song.count)")
        #expect(Self.mismatch(song, channel: 0) == nil)
    }

    @Test func transcriptionReadsTheWholeRecording() throws {
        let url = try Self.ramp(rate: 16_000, channels: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let speech = try WhisperCppTranscriber.loadPCM16kMono(url)
        try #require(speech.count == Self.frames, "\(speech.count)")
        #expect(Self.mismatch(speech, channel: 0) == nil)
    }

    /// Three times the required rate: the resampled length must cover the whole source.
    @Test func transcriptionResamplesTheWholeRecording() throws {
        let url = try Self.ramp(rate: 48_000, channels: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let speech = try WhisperCppTranscriber.loadPCM16kMono(url)
        #expect(abs(speech.count - Self.frames / 3) <= 1, "\(speech.count)")
    }
}
