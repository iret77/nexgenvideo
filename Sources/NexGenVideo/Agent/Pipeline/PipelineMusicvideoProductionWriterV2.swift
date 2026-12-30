import AVFoundation
import Foundation
import NexGenEngine

@MainActor
enum PipelineMusicvideoProductionWriterV2 {
    struct Prepared: Sendable {
        let revision: Int
        let projectID: String
        let proposedPlan: MusicvideoProductionPlanDraftV1
        let track: CanonicalArtifactReferenceV1
        let analysis: CanonicalArtifactReferenceV1
        let treatment: CanonicalArtifactReferenceV1
        let timing: CanonicalArtifactReferenceV1
        let inputs: [CanonicalArtifactReferenceV1]
        let segments: [MaterializedMusicPerformanceSegmentV1]
        let receipts: [CanonicalArtifactReferenceV1]
        let files: [(path: String, bytes: Data)]
        fileprivate init(revision: Int, projectID: String, proposedPlan: MusicvideoProductionPlanDraftV1,
                         track: CanonicalArtifactReferenceV1, analysis: CanonicalArtifactReferenceV1,
                         treatment: CanonicalArtifactReferenceV1, timing: CanonicalArtifactReferenceV1,
                         inputs: [CanonicalArtifactReferenceV1], segments: [MaterializedMusicPerformanceSegmentV1],
                         receipts: [CanonicalArtifactReferenceV1], files: [(path: String, bytes: Data)]) {
            self.revision = revision; self.projectID = projectID; self.proposedPlan = proposedPlan
            self.track = track; self.analysis = analysis; self.treatment = treatment; self.timing = timing
            self.inputs = inputs; self.segments = segments; self.receipts = receipts; self.files = files
        }
    }

    static func prepare(proposal: PipelineProductionPlanWriter.Proposal, revision: Int,
                        access: PipelinePlanningWriteAccess) async throws -> Prepared? {
        guard access.workflow.packID == "musicvideo" else {
            guard proposal.musicvideoPlan == nil else { throw GateBlocked("Song performance planning belongs to the Music Video workflow.") }
            return nil
        }
        guard access.phase == "shotlist", let proposed = proposal.musicvideoPlan else {
            throw GateBlocked("The Music Video Shot List needs its song performance, visual arc and coverage plan.")
        }
        try access.revalidate()
        let registry = PackCatalog.registry(activePack: access.workflow.packID)
        let gate = try PhaseContractRuntime.gateRequirement(workflow: access.workflow, phase: "analysis", registry: registry)
        guard let artifacts = registry.phaseArtifactProviders["analysis"],
              let lineage = try PhaseContractRuntime.lineageProvider(workflow: access.workflow, phase: "analysis", registry: registry) else {
            throw GateBlocked("The verified Music Video analysis contract is unavailable. Reopen the project.")
        }
        let root = access.dataRoot
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            try gate(root)
            try PipelineLineageStore.requireCurrent(phase: "analysis", snapshot: lineage(root), dataRoot: root)
            let board = try PlanningWriterIO.storyboard(dataRoot: root)
            guard let track = board.timing.audio?.source, board.timing.audio?.offsetTicks == 0,
                  let analysisURL = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: root) else {
                throw GateBlocked("Use the approved original song and its verified analysis for performance planning.")
            }
            let analysis = try PlanningWriterIO.reference(FrameInventory.relativePath(of: analysisURL, to: root),
                id: "music-analysis", role: "musicvideo.analysis", dataRoot: root)
            let causality = try TreatmentCausalityStoreV2.requireCurrent(dataRoot: root)
            let treatment = causality.treatmentReference
            guard let timing = board.references.first(where: { $0.path == StoryboardTimingV1.versionPath(board.timing.header.revision) }) else {
                throw GateBlocked("The canonical Storyboard timing reference is missing.")
            }
            var inputs = try artifacts(root).map { path in
                try PlanningWriterIO.reference(path, id: "music-analysis-input-" + FileDigest.sha256(of: Data(path.utf8)),
                    role: "musicvideo.analysis-evidence", dataRoot: root)
            } + [track, analysis, treatment, timing] + causality.header.inputs
                + [try PlanningWriterIO.reference(TreatmentCausalityV2.versionPath(causality.header.revision),
                    id: "music-treatment-causality", role: "musicvideo.treatment-causality", dataRoot: root)]
            let audioURL = try ProjectLocalFile.requireHash(track.sha256, at: track.path, dataRoot: root)
            let song = try songFormat(audioURL)
            let measured = try measuredClock(analysis, dataRoot: root)
            var segments: [MaterializedMusicPerformanceSegmentV1] = []
            var receipts: [CanonicalArtifactReferenceV1] = []
            var files: [(path: String, bytes: Data)] = []
            try MusicvideoProductionValidatorV1.validate(proposed)
            for original in proposed.performanceSegments {
                try Task.checkCancellation()
                let draft = try native(normalized(original, analysis: analysis), analysisRate: measured.rate,
                                       analysisDuration: measured.duration, fileRate: song.rate, fileFrames: song.frames,
                                       film: film(of: original, timing: board.timing))
                if let mouth = try MusicvideoProductionExtensionStoreV2.unsungMouths(draft, analysis: analysis, timing: board.timing,
                                                                                    dataRoot: root).first {
                    throw GateBlocked(String(format: "No sung word was measured from %.2f to %.2f s of the song while the shots of phrase %@ are on screen. Set mouth_ownership to words sung in these shots, or bind the phrase to the shots in which they are sung.",
                        mouth.timelineStartSeconds, mouth.timelineEndSeconds, draft.id))
                }
                let exported = try export(audioURL: audioURL, draft: draft)
                let directory = ShotPlanningPromotionV1.planningDirectory(revision: revision) + "/performance-audio/"
                    + FileDigest.sha256(of: Data(draft.id.utf8))
                let outputPath = directory + "/segment.wav"
                let output = PlanningWriterIO.reference(outputPath, id: "music-audio-" + draft.id,
                    role: "musicvideo.performance-audio", bytes: exported.bytes)
                let receipt = MusicPerformanceAudioReceiptV2(projectID: board.timing.header.projectID, revision: revision,
                    segmentID: draft.id, source: track, output: output, startSample: draft.sourceStartSample,
                    endSample: draft.sourceEndSample, sourceFrameCount: exported.sourceFrames, exportedSampleCount: exported.samples,
                    sampleRate: draft.sampleRate, channels: exported.channels, byteCount: Int64(exported.bytes.count),
                    recordedAt: ISO8601DateFormatter().string(from: Date()))
                let receiptPath = directory + "/receipt.v2.json"
                let receiptBytes = try PlanningWriterIO.json(receipt)
                let receiptRef = PlanningWriterIO.reference(receiptPath, id: "music-audio-receipt-" + draft.id,
                    role: "host.music-performance-audio", bytes: receiptBytes)
                files += [(outputPath, exported.bytes), (receiptPath, receiptBytes)]
                receipts.append(receiptRef)
                segments.append(.init(draft: draft, sourceTrackPath: track.path, sourceTrackSHA256: track.sha256,
                    segmentPath: outputPath, segmentSHA256: output.sha256, segmentByteCount: Int64(exported.bytes.count), exportedSampleCount: exported.samples))
                inputs += [output, receiptRef]
            }
            _ = try MusicvideoProductionExtensionStoreV2.sections(analysis: analysis, timing: board.timing, dataRoot: root)
            for reference in inputs where !files.contains(where: { $0.path == reference.path }) {
                _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: root)
            }
            try gate(root)
            try Task.checkCancellation()
            return Prepared(revision: revision, projectID: board.timing.header.projectID, proposedPlan: proposed,
                track: track, analysis: analysis, treatment: treatment, timing: timing,
                inputs: inputs, segments: segments, receipts: receipts, files: files)
        }
        let prepared = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        try access.revalidate()
        return prepared
    }

    /// A plan stored before the writer checked its sung words is checked before it is approved or paid for: every phrase, or
    /// those of the ordered shot. Shots with a recorded take pass, because a new plan would no longer accept that take.
    nonisolated static func requireSungMouths(projection: ProductionPlanProjectionV1, shotID: String? = nil, dataRoot: URL) throws {
        guard let plan = try PipelineMusicvideoPromptContextV2.current(projection: projection, dataRoot: dataRoot) else { return }
        try requireSungMouths(plan: plan, shotID: shotID, dataRoot: dataRoot)
    }

    nonisolated static func requireSungMouths(plan: MusicvideoProductionExtensionV2, shotID: String? = nil, dataRoot: URL) throws {
        let timing = try JSONDecoder().decode(StoryboardTimingV1.self, from: Data(contentsOf:
            ProjectLocalFile.requireHash(plan.storyboardTiming.sha256, at: plan.storyboardTiming.path, dataRoot: dataRoot)))
        for segment in plan.performanceSegments {
            let shots = segment.draft.shotIDs.filter { shotID == nil || $0 == shotID }
            guard !shots.isEmpty, let mouth = try MusicvideoProductionExtensionStoreV2.unsungMouths(segment.draft, analysis: plan.analysis, timing: timing,
                                                                                   dataRoot: dataRoot).first else { continue }
            let recorded = try PipelineProductionRenderWriter.shotsWithRecordedTakes(planRevision: plan.header.revision, dataRoot: dataRoot)
            if recorded.isSuperset(of: shots) { continue }
            throw UnsungMouth(start: mouth.timelineStartSeconds, end: mouth.timelineEndSeconds)
        }
    }

    struct UnsungMouth: LocalizedError {
        let start: Double
        let end: Double

        var errorDescription: String? {
            String(format: "The Shot List shows a singing mouth from %.2f to %.2f s of the song, but no word is sung there while its shots are on screen. Revise this phrase in the Shot List.",
                start, end)
        }
    }

    nonisolated private static func normalized(_ draft: MusicPerformanceSegmentDraftV1,
                                              analysis: CanonicalArtifactReferenceV1) throws -> MusicPerformanceSegmentDraftV1 {
        guard draft.lyricsAlignmentPath == nil || (draft.lyricsAlignmentPath == analysis.path && draft.lyricsAlignmentSHA256 == analysis.sha256) else {
            throw GateBlocked("Performance lyrics alignment must use the current independently verified song analysis.")
        }
        return .init(id: draft.id, shotIDs: draft.shotIDs, sourceStartSample: draft.sourceStartSample,
            sourceEndSample: draft.sourceEndSample, sampleRate: draft.sampleRate, timelineStartSeconds: draft.timelineStartSeconds,
            purpose: draft.purpose, performerIDs: draft.performerIDs, audibleVoiceIDs: draft.audibleVoiceIDs,
            mouthOwnership: draft.mouthOwnership,
            lyricsAlignmentPath: draft.purpose == .performedSong ? analysis.path : draft.lyricsAlignmentPath,
            lyricsAlignmentSHA256: draft.purpose == .performedSong ? analysis.sha256 : draft.lyricsAlignmentSHA256,
            routeInputRoleID: draft.routeInputRoleID, phraseBoundaryEvidence: draft.phraseBoundaryEvidence)
    }

    nonisolated static func songFormat(_ audioURL: URL) throws -> (rate: Int, frames: Int64) {
        let audio = try AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatInt16, interleaved: true)
        let rate = audio.processingFormat.sampleRate
        guard rate > 0, rate == rate.rounded(), rate <= 192_000, audio.length > 0 else {
            throw GateBlocked("The approved song has no readable sample rate or length.")
        }
        return (Int(rate), audio.length)
    }

    /// The analysis rate the pack tells the agent to read, and the song duration it states (rounded to milliseconds).
    nonisolated static func measuredClock(_ analysis: CanonicalArtifactReferenceV1, dataRoot: URL) throws -> (rate: Int, duration: Double?) {
        let url = try ProjectLocalFile.requireHash(analysis.sha256, at: analysis.path, dataRoot: dataRoot)
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let rate = object["sample_rate"] as? Int, rate > 0 else {
            throw GateBlocked("The verified song analysis has no sample rate.")
        }
        let duration = (object["duration_s"] as? NSNumber)?.doubleValue
        return (rate, duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }

    nonisolated static func describe(rate: Int, frames: Int64) -> String {
        String(format: "The song is %d Hz and %.3f s long (%lld samples).", rate, Double(frames) / Double(rate), frames)
    }

    /// The exact film interval of a phrase's bound shots.
    struct FilmInterval: Sendable, Equatable {
        let startTicks: Int64
        let endTicks: Int64
        let ticksPerSecond: Int64
        func seconds(_ ticks: Int64) -> Double { Double(ticks) / Double(ticksPerSecond) }
    }

    nonisolated static func film(of draft: MusicPerformanceSegmentDraftV1, timing: StoryboardTimingV1) throws -> FilmInterval {
        let shots = Dictionary(timing.shots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let bound = try draft.shotIDs.map { id -> StoryboardTimingV1.PlannedShot in
            guard let shot = shots[id] else { throw GateBlocked("The performance phrase names the unknown shot \(id).") }
            return shot
        }
        guard let start = bound.map(\.startTicks).min(), let end = try bound.map({ try $0.endTicks() }).max(), end > start else {
            throw GateBlocked("Bind the performance phrase to at least one planned shot.")
        }
        return .init(startTicks: start, endTicks: end, ticksPerSecond: timing.timebase.ticksPerSecond)
    }

    /// The phrase in the song file's own samples. The agent may count samples at the analysis rate, which the pack
    /// tells it to read, or at the file's rate. A start or end within half an agent sample of its film tick takes the
    /// native sample from that tick; a later end is converted and may pass the file end only by the rounding of one
    /// agent sample, clamped to the file end.
    nonisolated static func native(_ draft: MusicPerformanceSegmentDraftV1, analysisRate: Int, analysisDuration: Double? = nil,
                                   fileRate: Int, fileFrames: Int64, film: FilmInterval) throws -> MusicPerformanceSegmentDraftV1 {
        typealias Range = MusicPerformanceRangeV1
        let song = describe(rate: fileRate, frames: fileFrames)
        let tps = film.ticksPerSecond
        guard draft.sampleRate == fileRate || draft.sampleRate == analysisRate else {
            throw GateBlocked("Count the phrase samples at the analysis rate (\(analysisRate) Hz) or the song's own rate. " + song)
        }
        guard draft.sourceStartSample >= 0, draft.sourceEndSample > draft.sourceStartSample else {
            throw GateBlocked("Select a phrase with a positive sample range inside the approved song. " + song)
        }
        let expectedStart = String(format: "%.6f s", film.seconds(film.startTicks))
        guard Range.namesStart(draft.timelineStartSeconds, ticks: film.startTicks, ticksPerSecond: tps),
              Range.within(sample: draft.sourceStartSample, rate: draft.sampleRate, ticks: film.startTicks, ticksPerSecond: tps) else {
            throw GateBlocked("Start the phrase where its first shot starts, at " + expectedStart + ". " + song)
        }
        let agentRate = Int64(draft.sampleRate), rate = Int64(fileRate)
        let start: Int64, end: Int64
        if draft.sampleRate == fileRate {
            start = draft.sourceStartSample
            end = draft.sourceEndSample
        } else {
            guard let filmStart = Range.nearest(ticks: film.startTicks, rate: fileRate, ticksPerSecond: tps) else {
                throw GateBlocked("Start the phrase where its first shot starts, at " + expectedStart + ". " + song)
            }
            start = filmStart
            if Range.within(sample: draft.sourceEndSample, rate: draft.sampleRate, ticks: film.endTicks, ticksPerSecond: tps),
               let filmEnd = Range.nearest(ticks: film.endTicks, rate: fileRate, ticksPerSecond: tps) {
                end = filmEnd
            } else {
                end = (2 * draft.sourceEndSample * rate + agentRate) / (2 * agentRate)
            }
        }
        // The song end: one sample of the agent's rate past the file end, or up to the analysis's own rounded duration.
        let pastFileEnd = draft.sourceEndSample * rate <= fileFrames * agentRate + rate
        let withinStatedDuration = analysisDuration.map {
            draft.sourceEndSample <= Int64(($0 * Double(draft.sampleRate)).rounded(.up))
        } ?? false
        let clamped = min(end, fileFrames)
        guard end <= fileFrames || pastFileEnd || withinStatedDuration else {
            throw GateBlocked(String(format: "End the phrase inside the song; its last shot ends at %.6f s. ", film.seconds(film.endTicks)) + song)
        }
        guard clamped > start, Range.covers(endSample: clamped, rate: fileRate, ticks: film.endTicks, ticksPerSecond: tps) else {
            throw GateBlocked(String(format: "End the phrase no earlier than its last shot, at %.6f s, and inside the song. ",
                                     film.seconds(film.endTicks)) + song)
        }
        // The stored phrase names its film start exactly; the typed seconds were only its label.
        return .init(id: draft.id, shotIDs: draft.shotIDs, sourceStartSample: start, sourceEndSample: clamped,
            sampleRate: fileRate, timelineStartSeconds: film.seconds(film.startTicks), purpose: draft.purpose,
            performerIDs: draft.performerIDs, audibleVoiceIDs: draft.audibleVoiceIDs, mouthOwnership: draft.mouthOwnership,
            lyricsAlignmentPath: draft.lyricsAlignmentPath, lyricsAlignmentSHA256: draft.lyricsAlignmentSHA256,
            routeInputRoleID: draft.routeInputRoleID, phraseBoundaryEvidence: draft.phraseBoundaryEvidence)
    }

    nonisolated static func export(audioURL: URL, draft: MusicPerformanceSegmentDraftV1) throws -> (bytes: Data, sourceFrames: Int64, samples: Int64, channels: Int) {
        let audio = try AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatInt16, interleaved: true)
        let format = audio.processingFormat
        guard format.sampleRate == Double(draft.sampleRate), format.channelCount > 0, format.channelCount <= 2,
              draft.sourceStartSample >= 0, draft.sourceEndSample > draft.sourceStartSample,
              draft.sourceEndSample <= audio.length else {
            throw GateBlocked("Select a real sample range inside the approved song. "
                + describe(rate: Int(format.sampleRate), frames: audio.length))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("music-performance-" + UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let count = draft.sourceEndSample - draft.sourceStartSample
        audio.framePosition = draft.sourceStartSample
        var remaining = count
        do {
            let output = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false], commonFormat: .pcmFormatInt16, interleaved: true)
            while remaining > 0 {
                try Task.checkCancellation()
                let frames = AVAudioFrameCount(min(remaining, 65_536))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw GateBlocked("The song samples could not be read.") }
                try audio.read(into: buffer, frameCount: frames)
                guard buffer.frameLength > 0, Int64(buffer.frameLength) <= remaining else { throw GateBlocked("The song segment ended before its declared sample range.") }
                try output.write(from: buffer)
                remaining -= Int64(buffer.frameLength)
            }
        }
        let bytes = try Data(contentsOf: url)
        return (bytes, audio.length, count, Int(format.channelCount))
    }
}
