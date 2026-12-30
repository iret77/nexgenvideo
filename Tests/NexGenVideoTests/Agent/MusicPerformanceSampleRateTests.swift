import AVFoundation
import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

/// A performance phrase works for normal songs: the analysis always measures at 22,050 Hz, the song keeps its own rate.
/// Every check uses `MusicPerformanceRangeV1`, the rule the stored-plan validator applies.
@Suite("Performance phrases in the song's own sample rate")
struct MusicPerformanceSampleRateTests {
    typealias Writer = PipelineMusicvideoProductionWriterV2
    typealias Range = MusicPerformanceRangeV1
    static let analysisRate = Int(analysisSampleRate)
    static let ticksPerSecond: Int64 = 600
    static let filmSeconds = 240

    static func draft(start: Int64, end: Int64, rate: Int, timelineStart: Double) -> MusicPerformanceSegmentDraftV1 {
        .init(id: "phrase", shotIDs: ["shot"], sourceStartSample: start, sourceEndSample: end, sampleRate: rate,
              timelineStartSeconds: timelineStart, purpose: .timingOnly, performerIDs: [], audibleVoiceIDs: [], mouthOwnership: [],
              routeInputRoleID: CoreReferenceInputSlotIDV1.audioTiming, phraseBoundaryEvidence: "Measured phrase.")
    }

    static func film(frame: Int64, frames: Int64, fps: Int64) -> Writer.FilmInterval {
        .init(startTicks: frame * ticksPerSecond / fps, endTicks: (frame + frames) * ticksPerSecond / fps, ticksPerSecond: ticksPerSecond)
    }

    /// What an agent writes for a frame: seconds from the frame number, samples rounded at its rate.
    static func agentSample(frame: Int64, fps: Int64, rate: Int) -> Int64 {
        Int64((Double(frame) / Double(fps) * Double(rate)).rounded())
    }

    @Test func theAnalysisRateIsNoNormalSongRate() {
        #expect(Self.analysisRate == 22_050)
    }

    /// Every one-second phrase of a 240 s film, each starting on its own frame, from both rates an agent may use.
    @Test(arguments: [Int64(24), 25, 30])
    func everyFramePhraseIsAcceptedAndValidInTheSongRate(fps: Int64) throws {
        var refused: [String] = []
        var checked = 0
        for fileRate in [44_100, 48_000] {
            let fileFrames = Int64(Self.filmSeconds * fileRate)
            for agentRate in [Self.analysisRate, fileRate] {
                for frame in Int64(0)..<(Int64(Self.filmSeconds) - 1) * fps {
                    let film = Self.film(frame: frame, frames: fps, fps: fps)
                    let given = Self.draft(start: Self.agentSample(frame: frame, fps: fps, rate: agentRate),
                                           end: Self.agentSample(frame: frame + fps, fps: fps, rate: agentRate),
                                           rate: agentRate, timelineStart: Double(frame) / Double(fps))
                    checked += 1
                    do {
                        let native = try Writer.native(given, analysisRate: Self.analysisRate, fileRate: fileRate,
                                                       fileFrames: fileFrames, film: film)
                        guard native.sampleRate == fileRate, native.sourceEndSample <= fileFrames,
                              Range.within(sample: native.sourceStartSample, rate: fileRate, ticks: film.startTicks,
                                           ticksPerSecond: film.ticksPerSecond),
                              Range.namesStart(native.timelineStartSeconds, ticks: film.startTicks, ticksPerSecond: film.ticksPerSecond),
                              Range.covers(endSample: native.sourceEndSample, rate: fileRate, ticks: film.endTicks,
                                           ticksPerSecond: film.ticksPerSecond) else {
                            refused.append("invalid \(fps) fps \(fileRate) Hz agent \(agentRate) frame \(frame)")
                            continue
                        }
                    } catch {
                        refused.append("refused \(fps) fps \(fileRate) Hz agent \(agentRate) frame \(frame): \(error.localizedDescription)")
                    }
                }
            }
        }
        #expect(checked == 4 * (Self.filmSeconds - 1) * Int(fps))
        #expect(refused.isEmpty, "\(refused.count) of \(checked) phrases: \(refused.prefix(5).joined(separator: "; "))")
    }

    /// A 24 fps frame on half a 44,100 Hz sample: 1,837.5 samples per frame.
    @Test func anOddFrameOnHalfASampleTakesItsStartFromTheFilm() throws {
        let film = Self.film(frame: 25, frames: 24, fps: 24)
        #expect(Double(25) / 24 * 44_100 == 45_937.5)
        let native = try Writer.native(Self.draft(start: Self.agentSample(frame: 25, fps: 24, rate: Self.analysisRate),
            end: Self.agentSample(frame: 49, fps: 24, rate: Self.analysisRate), rate: Self.analysisRate, timelineStart: 25.0 / 24),
            analysisRate: Self.analysisRate, fileRate: 44_100, fileFrames: 44_100 * 240, film: film)
        #expect(native.sourceStartSample == Range.nearest(ticks: film.startTicks, rate: 44_100, ticksPerSecond: film.ticksPerSecond))
        #expect(native.sourceEndSample == Range.nearest(ticks: film.endTicks, rate: 44_100, ticksPerSecond: film.ticksPerSecond))
        #expect(Range.within(sample: 45_937, rate: 44_100, ticks: film.startTicks, ticksPerSecond: film.ticksPerSecond))
        #expect(Range.within(sample: 45_938, rate: 44_100, ticks: film.startTicks, ticksPerSecond: film.ticksPerSecond))
        #expect(!Range.within(sample: 45_939, rate: 44_100, ticks: film.startTicks, ticksPerSecond: film.ticksPerSecond))
    }

    /// Past the file end only by one sample of the agent's rate, then clamped.
    @Test(arguments: [44_100, 48_000])
    func aPhraseToTheSongEndIsClampedOnlyWithinOneAgentSample(fileRate: Int) throws {
        let fileFrames = Int64(12 * fileRate)
        let film = Self.film(frame: 0, frames: 12 * 24, fps: 24)
        let end = Int64(12 * Self.analysisRate)
        for extra in Int64(0)...3 {
            let given = Self.draft(start: 0, end: end + extra, rate: Self.analysisRate, timelineStart: 0)
            if extra <= 1 {
                let native = try Writer.native(given, analysisRate: Self.analysisRate, fileRate: fileRate, fileFrames: fileFrames, film: film)
                #expect(native.sourceEndSample == fileFrames)
            } else {
                do {
                    _ = try Writer.native(given, analysisRate: Self.analysisRate, fileRate: fileRate, fileFrames: fileFrames, film: film)
                    Issue.record("A phrase \(extra) agent samples past the song end was accepted.")
                } catch {
                    #expect(error.localizedDescription.contains("\(fileRate) Hz"))
                    #expect(error.localizedDescription.contains("12.000 s"))
                }
            }
        }
    }

    /// The analysis states 12.067 s for a 579,200-sample song at 48 kHz; an end derived from it counts as the song end.
    @Test func anEndUpToTheAnalysisDurationCountsAsTheSongEnd() throws {
        let fileFrames: Int64 = 579_200
        let film = Self.film(frame: 0, frames: 12 * 24, fps: 24)
        let given = Self.draft(start: 0, end: Int64((12.067 * Double(Self.analysisRate)).rounded()), rate: Self.analysisRate, timelineStart: 0)
        let native = try Writer.native(given, analysisRate: Self.analysisRate, analysisDuration: 12.067, fileRate: 48_000,
                                       fileFrames: fileFrames, film: film)
        #expect(native.sourceEndSample == fileFrames)
        #expect(throws: (any Error).self) {
            try Writer.native(given, analysisRate: Self.analysisRate, fileRate: 48_000, fileFrames: fileFrames, film: film)
        }
        // 576,001 samples: 264,602 at 22,050 Hz lies more than one agent sample past the end and stays refused.
        #expect(throws: (any Error).self) {
            try Writer.native(Self.draft(start: 0, end: 264_602, rate: Self.analysisRate, timelineStart: 0), analysisRate: Self.analysisRate,
                              analysisDuration: 12.000, fileRate: 48_000, fileFrames: 576_001, film: film)
        }
    }

    /// The typed seconds are only a label; the stored phrase names the film start.
    @Test func theStoredPhraseNamesItsFilmStart() throws {
        let film = Self.film(frame: 49, frames: 24, fps: 24)
        let native = try Writer.native(Self.draft(start: Self.agentSample(frame: 49, fps: 24, rate: Self.analysisRate),
            end: Self.agentSample(frame: 73, fps: 24, rate: Self.analysisRate), rate: Self.analysisRate, timelineStart: 2.041667),
            analysisRate: Self.analysisRate, fileRate: 48_000, fileFrames: 48_000 * 12, film: film)
        #expect(native.timelineStartSeconds == film.seconds(film.startTicks))
        #expect(native.sourceStartSample == 98_000)
    }

    @Test func otherRatesStartsAwayFromTheFilmAndShortEndsAreRefusedWithTheSong() throws {
        let film = Self.film(frame: 24, frames: 24, fps: 24)
        func refusal(_ draft: MusicPerformanceSegmentDraftV1) -> String? {
            do { _ = try Writer.native(draft, analysisRate: Self.analysisRate, fileRate: 44_100, fileFrames: 44_100 * 12, film: film); return nil }
            catch { return error.localizedDescription }
        }
        let otherRate = try #require(refusal(Self.draft(start: 16_000, end: 32_000, rate: 16_000, timelineStart: 1)))
        #expect(otherRate.contains("44100 Hz") && otherRate.contains("22050 Hz") && otherRate.contains("12.000 s"))
        let early = try #require(refusal(Self.draft(start: 22_048, end: 44_100, rate: Self.analysisRate, timelineStart: 1)))
        #expect(early.contains("1.000000 s") && early.contains("44100 Hz"))
        let elsewhere = try #require(refusal(Self.draft(start: 22_050, end: 44_100, rate: Self.analysisRate, timelineStart: 1.01)))
        #expect(elsewhere.contains("1.000000 s"))
        let short = try #require(refusal(Self.draft(start: 22_050, end: 44_098, rate: Self.analysisRate, timelineStart: 1)))
        #expect(short.contains("2.000000 s"))
        #expect(refusal(Self.draft(start: 44_100, end: 88_200, rate: 44_100, timelineStart: 1)) == nil)
    }

    /// The exported WAV and the receipt rate are the song's own; the samples are exactly the converted range.
    @Test(arguments: [44_100, 48_000])
    func theExportedPhraseIsSampleExactInTheSongRate(fileRate: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Phrase rate \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let song = directory.appendingPathComponent("song.wav")
        try Self.writeRamp(to: song, rate: fileRate, seconds: 12)
        let format = try Writer.songFormat(song)
        #expect(format.rate == fileRate && format.frames == Int64(12 * fileRate))
        let film = Self.film(frame: 25, frames: 12 * 24 - 25, fps: 24)
        let native = try Writer.native(Self.draft(start: Self.agentSample(frame: 25, fps: 24, rate: Self.analysisRate),
            end: Int64(12 * Self.analysisRate), rate: Self.analysisRate, timelineStart: 25.0 / 24),
            analysisRate: Self.analysisRate, fileRate: format.rate, fileFrames: format.frames, film: film)
        let exported = try Writer.export(audioURL: song, draft: native)
        #expect(native.sourceEndSample == format.frames)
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
        // An unconverted phrase at the analysis rate is still refused by the exporter, naming the song's rate.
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

@Suite("Stored song plans")
struct StoredSongPlanTests {
    @Test("a stored plan whose mouth moves without a sung word is refused, except for shots with a paid take recorded under it")
    func anUnsungMouthInAStoredPlanIsRefused() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ngv-song-plan-\(UUID())")
        let root = home.appendingPathComponent("pipeline")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func store(_ bytes: Data, _ path: String) throws -> CanonicalArtifactReferenceV1 {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            return .init(id: path, role: "test", path: path, sha256: FileDigest.sha256(of: bytes))
        }
        let track = CanonicalArtifactReferenceV1(id: "track", role: "audio", path: "audio/song.wav", sha256: String(repeating: "0", count: 64))
        let analysis = try store(Data(#"{"schema":"analysis/v3","project":"song","song_path":"audio/song.wav","sample_rate":48000,"duration_s":6,"sections":[{"index":0,"start":0,"end":6}],"alignment":[{"words":[{"start":4,"end":5,"text":"stay"}]}]}"#.utf8), "analysis.json")
        let timing = try store(JSONEncoder().encode(StoryboardTimingV1(header: .init(projectID: "song", revision: 1, origin: .userRevision, inputs: []),
            timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic, rangeDurationTicks: 144,
            audio: .init(source: track, durationTicks: 144),
            shots: ["shot", "next"].enumerated().map { index, id in
                .init(id: id, primaryStepID: id, startTicks: Int64(index) * 72, durationTicks: 72,
                    framing: .init(scale: "wide", composition: "centred", cameraView: "eye level"), moments: [])
            })), "timing.json")
        func check(mouth start: Double, _ end: Double, shots: [String] = ["shot"], ordered: String? = nil, revision: Int = 3) throws {
            let draft = MusicPerformanceSegmentDraftV1(id: "phrase", shotIDs: shots, sourceStartSample: 0, sourceEndSample: 288_000,
                sampleRate: 48_000, timelineStartSeconds: 0, purpose: .performedSong, performerIDs: ["singer"], audibleVoiceIDs: ["lead"],
                mouthOwnership: [.init(performerID: "singer", voiceID: "lead", timelineStartSeconds: start, timelineEndSeconds: end)],
                routeInputRoleID: "audio", phraseBoundaryEvidence: "Measured phrase.")
            let segment = MaterializedMusicPerformanceSegmentV1(draft: draft, sourceTrackPath: track.path, sourceTrackSHA256: track.sha256,
                segmentPath: "segment.wav", segmentSHA256: track.sha256, segmentByteCount: 1, exportedSampleCount: 1)
            try PipelineMusicvideoProductionWriterV2.requireSungMouths(plan: .init(
                header: .init(projectID: "song", revision: revision, origin: .userRevision, inputs: []), track: track, analysis: analysis,
                treatment: analysis, storyboardTiming: timing, performanceSegments: [segment], performanceReceipts: [],
                finalMix: .init(originalSongTimelineStartSeconds: 0, originalSongOccurrences: 1, providerSongAudioMuted: true, approvedAdditionalLayerIDs: []),
                visualArc: .init(concept: "Song", motifs: [], sections: []), coverage: []), shotID: ordered, dataRoot: root)
        }
        try check(mouth: 4, 5, shots: ["shot", "next"])
        #expect(throws: PipelineMusicvideoProductionWriterV2.UnsungMouth.self) { try check(mouth: 0.5, 1) }

        func reference(_ path: String) -> CanonicalArtifactReferenceV1 { .init(id: path, role: "test", path: path, sha256: track.sha256) }
        let record = PipelineProductionRenderWriter.Record(schema: "production-render-record/v1", projectKey: "song", shotID: "shot", takeID: "take",
            projection: reference(ProductionPlanProjectionV1.versionPath(3)), generation: reference("generation"),
            submission: reference("submission"), output: reference("output"), durationValue: 1, durationTimescale: 1)
        _ = try store(JSONEncoder().encode(record), PipelineProductionRenderWriter.recordPath("take"))
        try check(mouth: 0.5, 1)
        #expect(throws: PipelineMusicvideoProductionWriterV2.UnsungMouth.self) { try check(mouth: 0.5, 1, revision: 4) }
        // The take of one shot frees no other shot of the plan.
        #expect(throws: PipelineMusicvideoProductionWriterV2.UnsungMouth.self) { try check(mouth: 0.5, 1, shots: ["next"]) }
        #expect(throws: PipelineMusicvideoProductionWriterV2.UnsungMouth.self) { try check(mouth: 0.5, 1, shots: ["shot", "next"]) }
        #expect(throws: PipelineMusicvideoProductionWriterV2.UnsungMouth.self) { try check(mouth: 0.5, 1, shots: ["shot", "next"], ordered: "next") }
        try check(mouth: 0.5, 1, shots: ["shot", "next"], ordered: "shot")
        try check(mouth: 0.5, 1, shots: ["next"], ordered: "shot")
    }
}
