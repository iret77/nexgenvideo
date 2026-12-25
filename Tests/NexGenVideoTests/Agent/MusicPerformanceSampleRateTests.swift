import AVFoundation
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// A performance phrase works for normal songs: the analysis always measures at 22,050 Hz, the song keeps its own rate.
@Suite("Performance phrases in the song's own sample rate")
struct MusicPerformanceSampleRateTests {
    typealias Writer = PipelineMusicvideoProductionWriterV2
    static let analysisRate = Int(analysisSampleRate)
    static let fps = 24.0
    static let seconds = 12.0

    static func draft(start: Int64, end: Int64, rate: Int, timelineStart: Double) -> MusicPerformanceSegmentDraftV1 {
        .init(id: "phrase", shotIDs: ["shot"], sourceStartSample: start, sourceEndSample: end, sampleRate: rate,
              timelineStartSeconds: timelineStart, purpose: .timingOnly, performerIDs: [], audibleVoiceIDs: [], mouthOwnership: [],
              routeInputRoleID: CoreReferenceSemanticJobIDV1.audioTiming, phraseBoundaryEvidence: "Measured phrase.")
    }

    @Test func theAnalysisRateIsNoNormalSongRate() {
        #expect(Self.analysisRate == 22_050)
    }

    /// Frame 25 at 24 fps starts at 1.041666… s, which is no whole sample at 22,050 Hz; the phrase ends at the song end.
    @Test(arguments: [44_100, 48_000])
    func aPhraseCountedAtTheAnalysisRateBecomesSampleExactInTheSongRate(fileRate: Int) throws {
        let frames = Int64(Self.seconds * Double(fileRate))
        let timelineStart = 25 / Self.fps
        let agentStart = Int64((timelineStart * Double(Self.analysisRate)).rounded())
        #expect(timelineStart * Double(Self.analysisRate) != (timelineStart * Double(Self.analysisRate)).rounded())
        let agentEnd = Int64(Self.seconds * Double(Self.analysisRate))
        let native = try Writer.native(Self.draft(start: agentStart, end: agentEnd, rate: Self.analysisRate, timelineStart: timelineStart),
                                       analysisRate: Self.analysisRate, fileRate: fileRate, fileFrames: frames)
        #expect(native.sampleRate == fileRate)
        #expect(native.sourceStartSample == Int64((timelineStart * Double(fileRate)).rounded()))
        #expect(native.sourceEndSample == frames)
        #expect(abs(Double(native.sourceStartSample) / Double(fileRate) - timelineStart) <= 0.5 / Double(fileRate))
        #expect(native.timelineStartSeconds == timelineStart)
    }

    @Test(arguments: [44_100, 48_000])
    func aPhraseCountedAtTheSongRateStaysUnchanged(fileRate: Int) throws {
        let frames = Int64(Self.seconds * Double(fileRate))
        let given = Self.draft(start: Int64(fileRate), end: frames, rate: fileRate, timelineStart: 1)
        #expect(try Writer.native(given, analysisRate: Self.analysisRate, fileRate: fileRate, fileFrames: frames) == given)
    }

    @Test func anEndRoundedPastTheSongByOneAgentSampleIsClampedAndFurtherIsRefused() throws {
        let frames = Int64(Self.seconds * 48_000)
        let end = Int64(Self.seconds * Double(Self.analysisRate))
        let clamped = try Writer.native(Self.draft(start: 0, end: end + 1, rate: Self.analysisRate, timelineStart: 0),
                                        analysisRate: Self.analysisRate, fileRate: 48_000, fileFrames: frames)
        #expect(clamped.sourceEndSample == frames)
        do {
            _ = try Writer.native(Self.draft(start: 0, end: end + 2, rate: Self.analysisRate, timelineStart: 0),
                                  analysisRate: Self.analysisRate, fileRate: 48_000, fileFrames: frames)
            Issue.record("A phrase two agent samples past the song end was accepted.")
        } catch {
            #expect(error.localizedDescription.contains("48000 Hz"))
            #expect(error.localizedDescription.contains("12.000 s"))
        }
        #expect(throws: (any Error).self) {
            try Writer.native(Self.draft(start: 0, end: frames + 1, rate: 48_000, timelineStart: 0),
                              analysisRate: Self.analysisRate, fileRate: 48_000, fileFrames: frames)
        }
    }

    @Test func otherRatesAndStartsAwayFromTheTimelineAreRefused() throws {
        let frames = Int64(Self.seconds * 44_100)
        do {
            _ = try Writer.native(Self.draft(start: 0, end: 16_000, rate: 16_000, timelineStart: 0),
                                  analysisRate: Self.analysisRate, fileRate: 44_100, fileFrames: frames)
            Issue.record("A phrase at a third sample rate was accepted.")
        } catch {
            #expect(error.localizedDescription.contains("44100 Hz"))
            #expect(error.localizedDescription.contains("22050 Hz"))
        }
        #expect(throws: (any Error).self) {
            try Writer.native(Self.draft(start: 22_050, end: 44_100, rate: Self.analysisRate, timelineStart: 0.5),
                              analysisRate: Self.analysisRate, fileRate: 44_100, fileFrames: frames)
        }
    }

    /// The exported WAV and the receipt rate are the song's own; the samples are exactly the converted range.
    @Test(arguments: [44_100, 48_000])
    func theExportedPhraseIsSampleExactInTheSongRate(fileRate: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Phrase rate \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = directory.appendingPathComponent("song.wav")
        try Self.writeRamp(to: song, rate: fileRate, seconds: Self.seconds)
        let format = try Writer.songFormat(song)
        #expect(format.rate == fileRate && format.frames == Int64(Self.seconds * Double(fileRate)))
        let timelineStart = 25 / Self.fps
        let native = try Writer.native(Self.draft(start: Int64((timelineStart * Double(Self.analysisRate)).rounded()),
            end: Int64(Self.seconds * Double(Self.analysisRate)), rate: Self.analysisRate, timelineStart: timelineStart),
            analysisRate: Self.analysisRate, fileRate: format.rate, fileFrames: format.frames)
        let exported = try Writer.export(audioURL: song, draft: native)
        #expect(exported.samples == native.sourceEndSample - native.sourceStartSample)
        #expect(exported.sourceFrames == format.frames)
        let output = directory.appendingPathComponent("segment.wav")
        try exported.bytes.write(to: output)
        let file = try AVAudioFile(forReading: output, commonFormat: .pcmFormatInt16, interleaved: true)
        #expect(file.processingFormat.sampleRate == Double(fileRate))
        #expect(file.length == exported.samples)
        let first = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1))
        try file.read(into: first, frameCount: 1)
        #expect(first.int16ChannelData?[0][0] == Int16(native.sourceStartSample % 32_000))
        // The old contract: an unconverted phrase at the analysis rate is refused with the song's real rate and length.
        do {
            _ = try Writer.export(audioURL: song, draft: Self.draft(start: 0, end: 22_050, rate: Self.analysisRate, timelineStart: 0))
            Issue.record("The exporter read a phrase at the analysis rate from a \(fileRate) Hz song.")
        } catch {
            #expect(error.localizedDescription.contains("\(fileRate) Hz"))
        }
    }

    /// Every sample holds its own index modulo 32,000, so an offset by one sample is visible.
    static func writeRamp(to url: URL, rate: Int, seconds: Double) throws {
        let frames = AVAudioFrameCount(Double(rate) * seconds)
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.int16ChannelData?[0])
        for index in 0..<Int(frames) { samples[index] = Int16(index % 32_000) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
    }
}
