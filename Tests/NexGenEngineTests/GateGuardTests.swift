import CryptoKit
import Foundation
import Testing
@testable import NexGenEngine
@testable import MusicvideoPlugin

/// Deterministic hard-gate enforcement: the port of the predecessor's require-chain that physically
/// stops the agent from advancing a phase whose real artifact (measured beats/downbeats) is missing.
@Suite("Hard gates")
struct GateGuardTests {
    @Test("analysis gate binds recognized lyrics on both platform structure paths", arguments: [true, false])
    func recognizedLyricsGate(systemHierarchy: Bool) throws {
        let root = try tempRoot()
        let url = try writeConsolidatedAnalysis(root, detectorBoundaries: [[16, 48], [16.4, 48.4]],
            includeSystemHierarchy: systemHierarchy)
        let source = root.appendingPathComponent("inputs/vocals.wav")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("vocals".utf8).write(to: source)
        let transcript = try RecognizedLyrics.transcript([
            TranscribedWord(text: "Morning", start: 1, end: 2, confidence: 0.8),
        ], sourcePath: "inputs/vocals.wav", duration: 64)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["recognized_lyrics"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(transcript))
        var diagnostics = try #require(object["stage_diagnostics"] as? [[String: Any]])
        diagnostics.append(["stage": "lyrics_recognition", "status": "succeeded"])
        object["stage_diagnostics"] = diagnostics
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let previous = try AnalysisMeasurementProofStore.load(dataRoot: root)
        try AnalysisMeasurementProofStore.save(AnalysisMeasurementProof(project: previous.project,
            songSHA256: previous.songSHA256, lyricsAlignment: nil,
            recognizedLyrics: .init(sourcePath: "inputs/vocals.wav",
                sourceSHA256: try FileDigest.sha256(of: source),
                transcriptSHA256: try AnalysisMeasurementProofStore.recognitionFingerprint(object))), dataRoot: root)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        let paths = try MusicvideoProductionLineageV2.artifactPaths(phase: "analysis", dataRoot: root)
        #expect(paths.contains("inputs/vocals.wav"))
        let snapshot = try MusicvideoProductionLineageV2.snapshot(phase: "analysis", dataRoot: root)
        try Data("changed vocals".utf8).write(to: source)
        let changed = try MusicvideoProductionLineageV2.snapshot(phase: "analysis", dataRoot: root)
        #expect(changed.artifactFingerprint != snapshot.artifactFingerprint)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    private struct ExecutionPlanPublication: Codable {
        let schema: String
        let contextSHA256: String
        let planSHA256: String

        private enum CodingKeys: String, CodingKey {
            case schema
            case contextSHA256 = "context_sha256"
            case planSHA256 = "plan_sha256"
        }
    }

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("audio"), withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: root.appendingPathComponent("audio").appendingPathComponent("song.wav"))
        try YAMLArtifactStore(dataRoot: root).save(
            ProjectMeta(project: "demo", mode: .beat),
            to: PipelineLayout.projectFile
        )
        return root
    }

    private func writeAnalysis(_ root: URL, beats: [Double], downbeats: [Double], duration: Double,
                              sectionLabels: [[String: String]] = []) throws {
        let dir = root.appendingPathComponent("analysis")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let song = root.appendingPathComponent("audio/song.wav")
        let songHash = SHA256.hash(data: try Data(contentsOf: song))
            .map { String(format: "%02x", $0) }
            .joined()
        let persistedBeats = beats.isEmpty
            ? []
            : Array(Set(beats + downbeats)).sorted()
        var obj: [String: Any] = [
            "schema": analysisSchemaVersion,
            "project": "demo",
            "song_path": "audio/song.wav",
            "song_sha256": songHash,
            "beats": persistedBeats,
            "downbeats": downbeats,
            "bpm": 120,
            "duration_s": duration,
            "sections": [
                [
                    "index": 0,
                    "start": 0,
                    "end": duration,
                    "cluster": 0,
                    "source": "measured_system_hierarchy",
                ],
            ],
            "structure_candidates": [
                ["source": "librosa", "sections": [["index": 0, "start": 0, "end": duration, "cluster": 0]]],
                ["source": "essentia", "sections": [["index": 0, "start": 0, "end": duration, "cluster": 0]]],
            ],
            "structure_resolution": [
                "version": "adaptive-structure/v5",
                "status": "resolved",
                "method": "music_understanding_hierarchy",
                "detector_sources": ["apple_music_understanding"],
                "minimum_section_bars": 0,
                "candidate_boundary_count": 0,
                "consensus_boundary_count": 0,
                "alignment_marker_count": 0,
                "resolved_alignment_marker_count": 0,
                "accepted_boundary_count": 0,
                "discarded_boundary_count": 0,
                "boundary_evidence": [[
                    "time": 0,
                    "kind": "system_hierarchy",
                    "detector_sources": ["apple_music_understanding"],
                ]],
                "hierarchy": [
                    "source": "apple_music_understanding",
                    "sections": [["start": 0, "end": duration]],
                    "segments": [["start": 0, "end": duration]],
                    "phrases": [["start": 0, "end": duration]],
                ],
                "detail": "Measured system hierarchy.",
            ],
            "downbeat_source": "music-understanding",
            "pipeline_stages": ["structure", "music_understanding"],
            "stage_diagnostics": [[
                "stage": "music_understanding",
                "status": "succeeded",
                "detail": "Measured system hierarchy.",
            ]],
        ]
        if !sectionLabels.isEmpty {
            obj["tempo_multiplier"] = 1
            obj["interpretation"] = [
                "section_labels": sectionLabels,
                "anomalies": [],
                "overall_character": "Measured steady pulse with a compact arc.",
            ]
        }
        try JSONSerialization.data(withJSONObject: obj).write(to: dir.appendingPathComponent("song.json"))
        try AnalysisMeasurementProofStore.save(
            AnalysisMeasurementProof(
                project: "demo",
                songSHA256: songHash,
                lyricsAlignment: nil
            ),
            dataRoot: root
        )
    }

    private func writeConsolidatedAnalysis(
        _ root: URL,
        detectorBoundaries: [[Double]],
        alignmentReport: LyricsAlignment.Result? = nil,
        includeSystemHierarchy: Bool = true,
        downbeats: [Double]? = nil,
        duration: Double = 64.0
    ) throws -> URL {
        let sources = ["librosa", "essentia"]
        let measuredDownbeats = downbeats
            ?? stride(from: 0.0, through: duration, by: 2.0).map { $0 }
        func sections(_ boundaries: [Double], source: String) -> [AudioSection] {
            let times = ([0.0] + boundaries + [duration]).sorted()
            return zip(times, times.dropFirst()).enumerated().map { item in
                AudioSection(
                    index: item.offset,
                    start: item.element.0,
                    end: item.element.1,
                    cluster: item.offset,
                    source: source
                )
            }
        }
        let raw = AudioAnalysis(
            sampleRate: 44_100,
            durationS: duration,
            bpm: 120,
            beats: stride(from: 0.0, through: duration, by: 0.5).map { $0 },
            downbeats: measuredDownbeats,
            downbeatSource: includeSystemHierarchy ? "music-understanding" : "beat-transformer",
            sections: sections(detectorBoundaries[0], source: sources[0]),
            energyCurve: [],
            tempoCurve: [],
            sectionsEssentia: detectorBoundaries.count > 1
                ? sections(detectorBoundaries[1], source: sources[1])
                : []
        )
        let song = root.appendingPathComponent("audio/song.wav")
        let songHash = SHA256.hash(data: try Data(contentsOf: song))
            .map { String(format: "%02x", $0) }
            .joined()
        let systemRanges = [(0.0, 20.0), (20.0, 40.0), (40.0, duration)]
        let system = includeSystemHierarchy
            ? MusicUnderstandingMeasurement(
                beats: stride(from: 0.0, through: duration, by: 0.5).map { $0 },
                bars: stride(from: 0.0, through: duration, by: 2.0).map { $0 },
                bpm: 120,
                sections: systemRanges.map { MeasuredMusicRange(start: $0.0, end: $0.1) },
                segments: systemRanges.map { MeasuredMusicRange(start: $0.0, end: $0.1) },
                phrases: stride(from: 0.0, to: duration, by: 4.0).map {
                    MeasuredMusicRange(start: $0, end: min($0 + 4, duration))
                }
            )
            : nil
        let canonical = try MusicvideoAnalysisRunner.toCanonicalDetailed(
            raw,
            project: "demo",
            songPath: "audio/song.wav",
            lyricsAlignment: alignmentReport?.lines ?? [],
            alignmentReport: alignmentReport,
            pipelineStages: includeSystemHierarchy ? ["music_understanding"] : [],
            songSha256: songHash,
            musicUnderstanding: system
        )
        var diagnostics = includeSystemHierarchy
            ? [
                MusicvideoAnalysisRunner.StageDiagnostic(
                    stage: "music_understanding",
                    status: .succeeded,
                    detail: "Measured system hierarchy."
                ),
            ]
            : [
                MusicvideoAnalysisRunner.StageDiagnostic(
                    stage: "native_dsp",
                    status: .succeeded,
                    detail: "Measured acoustic candidates."
                ),
                MusicvideoAnalysisRunner.StageDiagnostic(
                    stage: "neural_beat_grid",
                    status: .succeeded,
                    detail: "Measured neural beat grid."
                ),
            ]
        if let alignmentReport {
            diagnostics.append(
                MusicvideoAnalysisRunner.StageDiagnostic(
                    stage: "lyrics_alignment",
                    status: alignmentReport.hasSuccessfulAlignment
                        || alignmentReport.hasReliableStructureEvidence
                        ? .succeeded : .degraded,
                    detail: "Measured lyric alignment.",
                    timingEvidence: alignmentReport.timingEvidence,
                    timingMethod: alignmentReport.timingMethod
                )
            )
        }
        var object = try #require(
            try JSONSerialization.jsonObject(
                with: MusicvideoAnalysisRunner.encodeArtifact(
                    canonical.analysis,
                    structureResolution: canonical.structureResolution,
                    stageDiagnostics: diagnostics
                )
            ) as? [String: Any]
        )
        object["tempo_multiplier"] = 1
        object["interpretation"] = [
            "section_labels": canonical.analysis.sections.map {
                ["index": String($0.index), "label": "section\($0.index)", "confidence": "0.9"]
            },
            "anomalies": [],
            "overall_character": "Measured structure under gate verification.",
        ]
        let url = root.appendingPathComponent("analysis/song.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let lyrics: String?
        if let alignmentReport {
            lyrics = alignmentReport.lines.map { line in
                let marker = line.sectionMarker.map { "[\($0)]\n" } ?? ""
                return marker + line.text
            }.joined(separator: "\n")
            let lyricsURL = root.appendingPathComponent("lyrics/lyrics.txt")
            try FileManager.default.createDirectory(
                at: lyricsURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(lyrics!.utf8).write(to: lyricsURL)
        } else {
            lyrics = nil
        }
        let alignmentProof: AnalysisMeasurementProof.LyricsAlignmentProof?
        if let lyrics, let alignmentReport {
            alignmentProof = AnalysisMeasurementProof.LyricsAlignmentProof(
                sourcePath: "audio/song.wav",
                sourceSHA256: try FileDigest.sha256(of: song),
                lyricsSHA256: AnalysisMeasurementProofStore.lyricsFingerprint(lyrics),
                alignmentSHA256: try AnalysisMeasurementProofStore.alignmentFingerprint(
                    object
                ),
                timingEvidence: alignmentReport.timingEvidence,
                timingMethod: alignmentReport.timingMethod,
                markerCount: alignmentReport.markerCount,
                lyricTokenCount: alignmentReport.lines.flatMap(\.words).count,
                matchedTokenCount: alignmentReport.lines
                    .flatMap(\.words)
                    .filter { $0.score != nil }
                    .count
            )
        } else {
            alignmentProof = nil
        }
        try AnalysisMeasurementProofStore.save(
            AnalysisMeasurementProof(
                project: "demo",
                songSHA256: songHash,
                lyricsAlignment: alignmentProof
            ),
            dataRoot: root
        )
        return url
    }

    private func writeGeneratedBibleProof(
        _ root: URL,
        path: String
    ) throws {
        let url = root.appendingPathComponent(path)
        try savePipelineAssetProof(
            PipelineAssetProof(
                project: "demo",
                scope: "bible",
                entries: [
                    path: PipelineAssetProofEntry(
                        path: path,
                        sha256: try FileDigest.sha256(of: url),
                        providerPrompt: "Compiled sheet prompt",
                        generationModel: "image-model",
                        sourceMediaId: "generated-sheet"
                    ),
                ]
            ),
            dataRoot: root
        )
    }

    @Test("a late lyric marker cannot create a system boundary at track end")
    func lateLyricMarkerDoesNotCreateBoundary() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let alignment = LyricsAlignment.alignDetailed(
            lyrics: "[Verse]\nhello world\n[Outro]\nfinal words",
            transcript: [
                .init(text: "hello", start: 0.1, end: 0.3),
                .init(text: "world", start: 0.3, end: 0.5),
                .init(text: "final", start: 63.5, end: 63.7),
                .init(text: "words", start: 63.7, end: 63.9),
            ]
        )
        _ = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[63.6]],
            alignmentReport: alignment
        )

        try MusicvideoGateChecks.requireMeasuredAnalysis(dataRoot: root)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
    }

    @Test("native lyric marker near track end resolves to internal acoustic evidence")
    func lateNativeLyricMarkerUsesInternalEvidence() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let alignment = LyricsAlignment.alignDetailed(
            lyrics: "[Verse]\nhello world\n[Outro]\nfinal words",
            transcript: [
                .init(text: "hello", start: 0.1, end: 0.3),
                .init(text: "world", start: 0.3, end: 0.5),
                .init(text: "final", start: 63.5, end: 63.7),
                .init(text: "words", start: 63.7, end: 63.9),
            ]
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[62], [62.4]],
            alignmentReport: alignment,
            includeSystemHierarchy: false
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let resolution = try #require(object["structure_resolution"] as? [String: Any])
        let evidence = try #require(resolution["boundary_evidence"] as? [[String: Any]])
        #expect(evidence.contains {
            ($0["time"] as? NSNumber)?.doubleValue == 62
                && $0["kind"] as? String == "lyrics_supported_acoustic"
        })
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
    }

    @Test("unresolved native structure reports its actual evidence failure")
    func unresolvedNativeStructureReportsNativeFailure() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[16], [16.4]],
            includeSystemHierarchy: false,
            downbeats: [0]
        )

        do {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
            Issue.record("expected unresolved native structure to block approval")
        } catch let blocked as GateBlocked {
            #expect(blocked.message.contains("native structure remains unresolved"))
            #expect(!blocked.message.contains("Apple Music Understanding"))
        }
    }

    private func shotlist(
        duration: Double = 12,
        keyframeStrategy: KeyframeStrategy = .start,
        sourceMode: SourceMode = .generated,
        productionPlan: ShotProductionPlan? = nil,
        generator: String = "test"
    ) throws -> Shotlist {
        let song = try Song(
            title: "song",
            audioPath: "audio/song.wav",
            analysisPath: "analysis/song.json",
            bpm: 120,
            durationS: duration
        )
        let shot = try Shot(
            id: "s001",
            section: "intro",
            timeStart: 0,
            timeEnd: duration,
            durationS: duration,
            type: .performance,
            sourceMode: sourceMode,
            description: "A complete shot",
            visualPrompt: "A performer holds the opening pose in a measured wide frame.",
            mood: "restrained",
            keyframeStrategy: keyframeStrategy,
            productionPlan: productionPlan
        )
        return try Shotlist(
            schema_: shotlistSchemaVersion,
            mode: .section,
            project: "demo",
            song: song,
            generated: "2026-07-26T00:00:00Z",
            generator: generator,
            shots: [shot]
        )
    }

    @discardableResult
    private func saveShotlistWithExecutionPlan(
        _ shotlist: Shotlist,
        to dataRoot: URL,
        version: Int? = nil,
        stillShotIDs: Set<String> = []
    ) throws -> URL {
        let shotlistURL = try saveShotlist(
            shotlist,
            to: dataRoot,
            version: version
        )
        var media: [ProjectMediaReferenceV1] = []
        var sourceAssetIDs: [String: String] = [:]
        for shot in shotlist.shots {
            guard let sourcePath = shot.sourcePath else { continue }
            let sourceURL = try ProjectLocalFile.resolve(
                sourcePath,
                dataRoot: dataRoot
            )
            let sourceAssetID = "source-\(shot.id)"
            sourceAssetIDs[shot.id] = sourceAssetID
            media.append(
                ProjectMediaReferenceV1(
                    id: sourceAssetID,
                    role: "core.project-media",
                    path: sourcePath,
                    sha256: try FileDigest.sha256(of: sourceURL)
                )
            )
        }
        let context = ProjectCreativeContextV1(
            projectID: shotlist.project,
            artifacts: [],
            media: media
        )
        let contextData = try ExecutionPlanCanonicalCodec.encode(context)
        let executionShots = shotlist.shots.map { shot in
            let sourceMode: ExecutionSourceModeV1
            switch shot.sourceMode {
            case .generated:
                sourceMode = .generated
            case .imported:
                sourceMode = .imported
            case .aiEnhanced:
                sourceMode = .aiEnhanced
            }
            let requirement: GenerationRequirementV1?
            if sourceMode == .imported {
                requirement = nil
            } else if stillShotIDs.contains(shot.id) {
                requirement = GenerationRequirementV1(
                    modalityID: "image",
                    modeIDs: [
                        ShotDeliveryModeResolverV1.timelineAnimatedStillModeID,
                    ],
                    visibleEntityCount: 0,
                    requiresOutputAudio: false
                )
            } else {
                requirement = GenerationRequirementV1(
                    modalityID: "video",
                    modeIDs: ["video_generation"],
                    visibleEntityCount: 0,
                    sourceVideoAssetID: sourceMode == .aiEnhanced
                        ? sourceAssetIDs[shot.id] : nil,
                    duration: RequestedDurationV1(
                        preferredSeconds: shot.durationS
                    ),
                    requiresOutputAudio: false
                )
            }
            return ExecutionShotV1(
                id: shot.id,
                sourceMode: sourceMode,
                sourceAssetID: sourceAssetIDs[shot.id],
                startState: ExecutionStateV1(summary: "Opening state for \(shot.id)."),
                endState: ExecutionStateV1(summary: "Closing state for \(shot.id)."),
                primaryAction: shot.productionPlan?.primaryAction ?? shot.description,
                camera: ExecutionCameraPlanV1(
                    movementID: shot.productionPlan?.cameraMovement.rawValue ?? "static"
                ),
                continuityLocks: shot.productionPlan?.continuityLocks ?? [],
                renderability: .green,
                acceptance: [
                    ExecutionAcceptanceCriterionV1(
                        id: "accept-\(shot.id)",
                        requirement: "The output matches the approved shot.",
                        severity: "required"
                    ),
                ],
                generationRequirement: requirement
            )
        }
        let plan = ExecutionPlanV1(
            id: "test-execution-plan",
            projectID: shotlist.project,
            creativeContext: CanonicalArtifactReferenceV1(
                id: ExecutionPlanV1.creativeContextArtifactID,
                role: ExecutionPlanV1.creativeContextArtifactRole,
                path: PipelineLayout.creativeContextFile,
                sha256: FileDigest.sha256(of: contextData)
            ),
            shots: executionShots
        )
        try ExecutionPlanValidator.validate(plan, against: context)
        let planData = try ExecutionPlanCanonicalCodec.encode(plan)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let publicationData = try encoder.encode(
            ExecutionPlanPublication(
                schema: "execution-plan-publication/v1",
                contextSHA256: FileDigest.sha256(of: contextData),
                planSHA256: FileDigest.sha256(of: planData)
            )
        )
        for (data, path) in [
            (contextData, PipelineLayout.creativeContextFile),
            (planData, PipelineLayout.executionPlanFile),
            (publicationData, ExecutionPlanV1.publicationArtifactPath),
        ] {
            let url = dataRoot.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        }
        return shotlistURL
    }

    private func brief() throws -> Brief {
        try Brief(
            project: "demo",
            generated: "2026-07-26T00:00:00Z",
            mission: .demo,
            targetPlatform: "YouTube",
            aspectRatio: .landscape16x9,
            projectMode: "section",
            budgetEur: 50,
            conceptType: .narrative,
            visualMedium: .animation2d,
            visualMediumNotes: "restrained hand-drawn animation",
            tone: [.quiet],
            figures: .none,
            lyricsIntegration: .metaphorical
        )
    }

    private func storyboardSteps(
        locationView: String = "wide",
        firstBlocking: [[String: String]] = []
    ) throws -> [Step] {
        try (1...4).map { index in
            try Step(
                id: "intro.\(String(format: "%02d", index))",
                function: index == 1 ? .transition : .story,
                subject: "The performer holds opening pose \(index).",
                camera: "Wide static frame.",
                settingHint: "yard, from the gate",
                locationViewRequest: locationView,
                framing: "wide",
                cameraSetup: [
                    "height": "eye_level",
                    "angle": "frontal",
                    "lens_hint": "wide",
                ],
                characterBlocking: index == 1 ? firstBlocking : []
            )
        }
    }

    private func writePlanningStyle(_ root: URL) throws {
        try YAMLArtifactStore(dataRoot: root).save(
            try brief(),
            to: PipelineLayout.briefFile
        )
        try YAMLArtifactStore(dataRoot: root).save(
            try ProductionDesign(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                colorScript: ["intro": "Muted blue dawn."]
            ),
            to: "production_design/production_design.yaml"
        )
    }

    // MARK: - Fail-closed pack wiring (the triangle Engine↔Plugin↔Agent must be live)

    @Test("requireWiredPack: a generic project (no declared pack) is unaffected")
    func wiringGenericPasses() throws {
        try GateGuard.requireWiredPack(declared: nil, resolved: nil, registry: EngineRegistry())
    }

    @Test("requireWiredPack: a declared pack that didn't wire blocks EVERY approval (P0 fail-closed)")
    func wiringDeclaredButUnwiredBlocks() {
        // Package declares musicvideo but the runtime resolved nil / built an empty registry — no step
        // may be approved, or the pipeline would advance ungated masquerading as generic.
        #expect(throws: GateBlocked.self) {
            try GateGuard.requireWiredPack(declared: "musicvideo", resolved: nil, registry: EngineRegistry())
        }
        #expect(throws: GateBlocked.self) {
            try GateGuard.requireWiredPack(declared: "musicvideo", resolved: "musicvideo", registry: EngineRegistry())
        }
    }

    @Test("requireWiredPack: a genuinely wired pack passes")
    func wiringWiredPasses() throws {
        let registry = EngineRegistry()
        registry.registerWiringProbe { PackWiring.token(pack: "musicvideo", nonce: $0) }
        try GateGuard.requireWiredPack(declared: "musicvideo", resolved: "musicvideo", registry: registry)
    }

    @Test("analysis gate requires measured rhythm and A2 interpretation")
    func analysisRequirement() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let labels = [[
            "index": "0",
            "label": "intro",
            "confidence": "0.9",
        ]]

        // No artifact → blocked.
        #expect(throws: GateBlocked.self) { try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root) }

        // Degenerate artifact (no beats/downbeats) → blocked.
        try writeAnalysis(root, beats: [], downbeats: [], duration: 0)
        #expect(throws: GateBlocked.self) { try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root) }

        // Real rhythm data but NO interpretation yet (A2 not done) → still blocked.
        try writeAnalysis(root, beats: [0.5, 1.0, 1.5], downbeats: [0.5, 2.5], duration: 12.0)
        #expect(throws: GateBlocked.self) { try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root) }

        // Labels cannot make unresolved structural timing approvable.
        try writeAnalysis(root, beats: [0.5, 1.0, 1.5], downbeats: [0.5, 2.5], duration: 12.0, sectionLabels: labels)
        let analysisURL = root.appendingPathComponent("analysis/song.json")
        var unresolved = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: analysisURL)) as? [String: Any]
        )
        var resolution = try #require(unresolved["structure_resolution"] as? [String: Any])
        resolution["status"] = "needs_review"
        resolution["method"] = "unresolved"
        unresolved["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: unresolved).write(to: analysisURL)
        #expect(throws: GateBlocked.self) { try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root) }

        // Lyrics are optional when the system hierarchy resolves the structure.
        try writeAnalysis(root, beats: [0.5, 1.0, 1.5], downbeats: [0.5, 2.5], duration: 12.0, sectionLabels: labels)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)

        try Data("replacement".utf8).write(
            to: root.appendingPathComponent("audio/song.wav")
        )
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("analysis gate accepts the verified system hierarchy contract")
    func analysisGateAcceptsConsolidatedArtifact() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeConsolidatedAnalysis(root, detectorBoundaries: [[23.3], [25.1]])
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
    }

    @Test("analysis gate reports inconsistent system rhythm without discarding its hierarchy")
    func analysisGateReportsSystemRhythmFailurePrecisely() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[23.3], [25.1]]
        )
        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        object["downbeat_source"] = Analysis.DownbeatSource.beatTransformer.rawValue
        var diagnostics = try #require(object["stage_diagnostics"] as? [[String: Any]])
        diagnostics[0]["status"] = "degraded"
        diagnostics[0]["detail"] = "Retained fallback rhythm."
        object["stage_diagnostics"] = diagnostics
        try JSONSerialization.data(withJSONObject: object).write(to: url)

        let resolution = try #require(object["structure_resolution"] as? [String: Any])
        #expect(resolution["status"] as? String == "resolved")
        #expect(resolution["hierarchy"] as? [String: Any] != nil)
        do {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
            Issue.record("Expected inconsistent Music Understanding rhythm to block approval.")
        } catch let blocked as GateBlocked {
            #expect(blocked.message.contains("canonical beat/bar/BPM grid"))
        }
    }

    @Test("analysis gate accepts lyric labels attached to measured system boundaries")
    func analysisGateAcceptsSystemBoundaryLabels() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = LyricsAlignment.alignDetailed(
            lyrics: "[Intro]\nopen words\n[Verse]\nverse words\n[Outro]\nending words",
            transcript: [
                .init(text: "open", start: 0.1, end: 0.3),
                .init(text: "words", start: 0.3, end: 0.5),
                .init(text: "verse", start: 20.0, end: 20.2),
                .init(text: "words", start: 20.2, end: 20.4),
                .init(text: "ending", start: 52.0, end: 52.2),
                .init(text: "words", start: 52.2, end: 52.4),
            ]
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[19.6, 40.4], [39.5]],
            alignmentReport: report
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let resolution = try #require(object["structure_resolution"] as? [String: Any])
        #expect(resolution["status"] as? String == "resolved")
        #expect(resolution["resolved_alignment_marker_count"] as? Int == 2)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
    }

    @Test("analysis gate lets speech recognition label acoustic boundaries")
    func analysisGateAcceptsRecognizedLabelsOnAcousticBoundaries() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = LyricsAlignment.alignDetailed(
            lyrics: "[Verse]\nopen words\n[Bridge]\nwide open",
            transcript: [
                .init(text: "open", start: 16.1, end: 16.3),
                .init(text: "words", start: 16.3, end: 16.5),
                .init(text: "wide", start: 40.1, end: 40.3),
                .init(text: "open", start: 40.3, end: 40.5),
            ]
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[16, 40, 58], [16.4, 40.4, 58.4]],
            alignmentReport: report,
            includeSystemHierarchy: false
        )
        let object = try #require(
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: url)
            ) as? [String: Any]
        )
        let resolution = try #require(
            object["structure_resolution"] as? [String: Any]
        )
        let evidence = try #require(
            resolution["boundary_evidence"] as? [[String: Any]]
        )
        #expect(evidence.filter {
            $0["kind"] as? String == "lyrics_supported_acoustic"
        }.count == 2)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)

        var tampered = object
        var alignment = try #require(tampered["alignment"] as? [[String: Any]])
        alignment[0]["start"] = 24.0
        tampered["alignment"] = alignment
        try JSONSerialization.data(withJSONObject: tampered).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireMeasuredAnalysis(dataRoot: root)
        }

        tampered = object
        var sections = try #require(tampered["sections"] as? [[String: Any]])
        sections[1]["label"] = "chorus"
        tampered["sections"] = sections
        try JSONSerialization.data(withJSONObject: tampered).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
        try MusicvideoGateChecks.requireMeasuredAnalysis(dataRoot: root)
        let before = try Data(contentsOf: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireAnalysisCandidate(dataRoot: root, data: before)
        }
        try MusicvideoGateChecks.requireAnalysisCandidate(
            dataRoot: root,
            data: JSONSerialization.data(withJSONObject: object)
        )
        #expect(try Data(contentsOf: url) == before)
    }

    @Test("native analysis gate preserves an opening lyric marker label")
    func analysisGateRejectsTamperedOpeningLabel() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = LyricsAlignment.alignDetailed(
            lyrics: "[Intro]\nopen words\n[Verse]\nwide open",
            transcript: [
                .init(text: "open", start: 0.1, end: 0.3),
                .init(text: "words", start: 0.3, end: 0.5),
                .init(text: "wide", start: 16.1, end: 16.3),
                .init(text: "open", start: 16.3, end: 16.5),
            ]
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[16, 58], [16.4, 58.4]],
            alignmentReport: report,
            includeSystemHierarchy: false
        )
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)

        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        var sections = try #require(object["sections"] as? [[String: Any]])
        sections[0]["label"] = "tampered"
        object["sections"] = sections
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("analysis gate reproduces known-text alignment provenance")
    func analysisGateAcceptsKnownTextAlignmentBoundaries() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = LyricsAlignment.alignKnownTextDetailed(
            lyrics: "[Verse]\nopen words\n[Bridge]\nwide open",
            measurement: KnownTextAlignmentMeasurement(
                words: [
                    .init(text: "open", start: 16.1, end: 16.3),
                    .init(text: "words", start: 16.3, end: 16.5),
                    .init(text: "wide", start: 40.1, end: 40.3),
                    .init(text: "open", start: 40.3, end: 40.5),
                ],
                timingMethod: .attentionDTW
            )
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[58], [58.4]],
            alignmentReport: report,
            includeSystemHierarchy: false
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let resolution = try #require(object["structure_resolution"] as? [String: Any])
        #expect(resolution["alignment_timing_evidence"] as? String == "known_text_alignment")
        let evidence = try #require(resolution["boundary_evidence"] as? [[String: Any]])
        #expect(evidence.filter {
            $0["kind"] as? String == "lyrics_known_text_alignment"
        }.count == 2)
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)

        var tampered = object
        var tamperedResolution = resolution
        tamperedResolution["alignment_timing_evidence"] = "recognized_speech"
        tampered["structure_resolution"] = tamperedResolution
        try JSONSerialization.data(withJSONObject: tampered).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("analysis gate rejects artifact-only escalation to known-text timing")
    func analysisGateRejectsKnownTextTimingEscalation() throws {
        try assertKnownTextTimingEscalationBlocked(includeSystemHierarchy: false)
    }

    @Test("system hierarchy gate rejects artifact-only escalation to known-text timing")
    func systemHierarchyGateRejectsKnownTextTimingEscalation() throws {
        try assertKnownTextTimingEscalationBlocked(includeSystemHierarchy: true)
    }

    private func assertKnownTextTimingEscalationBlocked(
        includeSystemHierarchy: Bool
    ) throws {
        let knownTextRoot = try tempRoot()
        let recognizedRoot = try tempRoot()
        defer {
            try? FileManager.default.removeItem(at: knownTextRoot)
            try? FileManager.default.removeItem(at: recognizedRoot)
        }
        let lyrics = "[Verse]\nopen words\n[Bridge]\nwide open"
        let transcript = [
            TranscriptToken(text: "open", start: 16.1, end: 16.3),
            TranscriptToken(text: "words", start: 16.3, end: 16.5),
            TranscriptToken(text: "wide", start: 40.1, end: 40.3),
            TranscriptToken(text: "open", start: 40.3, end: 40.5),
        ]
        let knownText = LyricsAlignment.alignKnownTextDetailed(
            lyrics: lyrics,
            measurement: KnownTextAlignmentMeasurement(
                words: transcript.map {
                    TranscribedWord(text: $0.text, start: $0.start, end: $0.end)
                },
                timingMethod: .attentionDTW
            )
        )
        let recognized = LyricsAlignment.alignDetailed(
            lyrics: lyrics,
            transcript: transcript
        )
        _ = try writeConsolidatedAnalysis(
            knownTextRoot,
            detectorBoundaries: [[58], [58.4]],
            alignmentReport: knownText,
            includeSystemHierarchy: includeSystemHierarchy
        )
        _ = try writeConsolidatedAnalysis(
            recognizedRoot,
            detectorBoundaries: [[58], [58.4]],
            alignmentReport: recognized,
            includeSystemHierarchy: includeSystemHierarchy
        )
        let recognizedProof = try #require(
            AnalysisMeasurementProofStore.url(dataRoot: recognizedRoot)
        )
        let knownTextProof = try #require(
            AnalysisMeasurementProofStore.url(dataRoot: knownTextRoot)
        )
        try Data(contentsOf: recognizedProof).write(to: knownTextProof, options: .atomic)

        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: knownTextRoot)
        }
    }

    @Test("analysis gate reproduces the earliest strongest terminal consensus")
    func analysisGateAcceptsPreferredOutroBoundary() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = LyricsAlignment.alignDetailed(
            lyrics: "[Verse]\nopen words\n[Chorus]\nwide open",
            transcript: [
                .init(text: "open", start: 16.1, end: 16.3),
                .init(text: "words", start: 16.3, end: 16.5),
                .init(text: "wide", start: 40.1, end: 40.3),
                .init(text: "open", start: 40.3, end: 40.5),
            ]
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[16, 40, 58, 62], [16.4, 40.4, 58.4, 62.4]],
            alignmentReport: report,
            includeSystemHierarchy: false,
            duration: 68
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let sections = try #require(object["sections"] as? [[String: Any]])
        #expect(sections.compactMap { ($0["start"] as? NSNumber)?.doubleValue } == [0, 16, 40, 58])
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)

        var tampered = object
        var resolution = try #require(tampered["structure_resolution"] as? [String: Any])
        var evidence = try #require(resolution["boundary_evidence"] as? [[String: Any]])
        evidence[evidence.count - 1]["time"] = 62.0
        resolution["boundary_evidence"] = evidence
        tampered["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: tampered).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("analysis gate accepts reviewable native evidence without a system hierarchy")
    func analysisGateAcceptsNativeOnlyArtifact() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[8, 16, 24, 32, 40], [12, 20, 28, 36]],
            includeSystemHierarchy: false
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        let resolution = try #require(object["structure_resolution"] as? [String: Any])
        #expect(resolution["status"] as? String == "review_required")
        try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
    }

    @Test("analysis gate independently rejects tampered boundary evidence")
    func analysisGateRejectsTamperedBoundaryEvidence() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writeConsolidatedAnalysis(root, detectorBoundaries: [[23.3], [25.1]])
        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        var resolution = try #require(object["structure_resolution"] as? [String: Any])
        resolution["candidate_boundary_count"] = 3
        object["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }

        _ = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[23.3], [25.1]],
            includeSystemHierarchy: false
        )
        object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        var sections = try #require(object["sections"] as? [[String: Any]])
        sections[1]["start"] = 22.0
        object["sections"] = sections
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }

        _ = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[23.3], [25.1]],
            includeSystemHierarchy: false
        )
        object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        sections = try #require(object["sections"] as? [[String: Any]])
        sections = [sections[0]]
        sections[0]["end"] = 64.0
        object["sections"] = sections
        resolution = try #require(object["structure_resolution"] as? [String: Any])
        resolution["accepted_boundary_count"] = 0
        resolution["discarded_boundary_count"] = 2
        resolution["boundary_evidence"] = []
        object["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }

        _ = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[23.3], [25.1]],
            includeSystemHierarchy: false
        )
        object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        var candidates = try #require(object["structure_candidates"] as? [[String: Any]])
        candidates[0]["source"] = "forged_detector"
        object["structure_candidates"] = candidates
        resolution = try #require(object["structure_resolution"] as? [String: Any])
        resolution["detector_sources"] = ["forged_detector", "essentia"]
        var evidence = try #require(resolution["boundary_evidence"] as? [[String: Any]])
        evidence[0]["detector_sources"] = ["forged_detector", "essentia"]
        resolution["boundary_evidence"] = evidence
        object["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("analysis gate rejects contradictory system diagnostics")
    func analysisGateRejectsContradictorySystemDiagnostics() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writeConsolidatedAnalysis(root, detectorBoundaries: [[23.3], [25.1]])
        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        var diagnostics = try #require(object["stage_diagnostics"] as? [[String: Any]])
        diagnostics.append([
            "stage": "music_understanding",
            "status": "failed",
            "detail": "Contradictory duplicate.",
        ])
        object["stage_diagnostics"] = diagnostics
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("analysis gate independently reconstructs lyric labels from alignment")
    func analysisGateRejectsTamperedLyricEvidence() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let report = LyricsAlignment.alignDetailed(
            lyrics: "[Intro]\nopen words\n[Verse]\nverse words",
            transcript: [
                .init(text: "open", start: 0.1, end: 0.3),
                .init(text: "words", start: 0.3, end: 0.5),
                .init(text: "verse", start: 20.0, end: 20.2),
                .init(text: "words", start: 20.2, end: 20.4),
            ]
        )
        let url = try writeConsolidatedAnalysis(
            root,
            detectorBoundaries: [[19.6], [20.2]],
            alignmentReport: report
        )
        var object = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        )
        var resolution = try #require(object["structure_resolution"] as? [String: Any])
        var evidence = try #require(resolution["boundary_evidence"] as? [[String: Any]])
        evidence[0]["lyric_marker"] = "tampered"
        resolution["boundary_evidence"] = evidence
        object["structure_resolution"] = resolution
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealAnalysis(dataRoot: root)
        }
    }

    @Test("project track discovery rejects a symlink outside the project")
    func projectTrackRejectsSymlinkEscape() throws {
        let cleanup = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "song-symlink-\(UUID().uuidString)",
                isDirectory: true
            )
        let root = cleanup.appendingPathComponent("project/pipeline")
        let outside = cleanup.appendingPathComponent("outside.wav")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("audio"),
            withIntermediateDirectories: true
        )
        try Data("outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("audio/song.wav"),
            withDestinationURL: outside
        )
        defer { try? FileManager.default.removeItem(at: cleanup) }

        #expect(AudioProjectLayout.songFiles(dataRoot: root).isEmpty)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireProjectTrack(dataRoot: root)
        }
    }

    @Test("musicvideo registers deterministic hard-gate requirements per phase")
    func requirementRegistered() {
        PackCatalog.register(MusicvideoPack())
        let registry = PackCatalog.registry(activePack: "musicvideo")
        // The per-phase acceptance harness: every content phase has a deterministic requirement.
        let contentPhases = ["analysis", "brief", "production_design", "treatment", "script",
                             "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames",
                             "render_review", "render"]
        for phase in ["project_init"] + contentPhases {
            #expect(registry.gateRequirements[phase] != nil, "\(phase) must have a gate requirement")
        }
        #expect(registry.gateRequirements["cover"] == nil)
        for phase in contentPhases {
            #expect(
                registry.phaseLineageProviders[phase] != nil,
                "\(phase) must have a lineage provider"
            )
        }
        // A generic project carries none.
        #expect(PackCatalog.registry(activePack: nil).gateRequirements["analysis"] == nil)
    }

    @Test("registered phase lineage rejects missing, changed, and stale artifacts")
    func lineageRequirement() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let labels = [[
            "index": "0",
            "label": "intro",
            "confidence": "0.9",
        ]]
        try writeAnalysis(
            root,
            beats: [0, 0.5, 1],
            downbeats: [0, 2],
            duration: 12,
            sectionLabels: labels
        )
        PackCatalog.register(MusicvideoPack())
        let registry = PackCatalog.registry(activePack: "musicvideo")
        let analysisRequirement = try #require(
            registry.gateRequirements["analysis"]
        )
        let analysisProvider = try #require(
            registry.phaseLineageProviders["analysis"]
        )
        try analysisRequirement(root)
        #expect(throws: GateBlocked("Can't approve \"analysis\": its artifact has no verified input lineage. "
            + "Rebuild it through the phase's schema-validated tools.")) {
            try PipelineLineageStore.requireCurrent(
                phase: "analysis", snapshot: try analysisProvider(root), dataRoot: root
            )
        }
        try PipelineLineageStore.record(
            phase: "analysis",
            snapshot: try analysisProvider(root),
            dataRoot: root
        )
        try analysisRequirement(root)
        try PipelineLineageStore.requireCurrent(
            phase: "analysis", snapshot: try analysisProvider(root), dataRoot: root
        )

        let analysisURL = root.appendingPathComponent("analysis/song.json")
        try Data(#"{"phase":"brief"}"#.utf8).write(
            to: root.appendingPathComponent("analysis/affect.json"),
            options: .atomic
        )
        try analysisRequirement(root)
        try PipelineLineageStore.requireCurrent(
            phase: "analysis", snapshot: try analysisProvider(root), dataRoot: root
        )

        var object = try #require(
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: analysisURL)
            ) as? [String: Any]
        )
        var interpretation = try #require(
            object["interpretation"] as? [String: Any]
        )
        interpretation["overall_character"] = "Changed after the phase write."
        object["interpretation"] = interpretation
        try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        ).write(to: analysisURL, options: .atomic)
        #expect(throws: GateBlocked("Can't approve \"analysis\": its persisted artifact changed outside the "
            + "schema-validated phase writer. Rebuild the phase.")) {
            try PipelineLineageStore.requireCurrent(
                phase: "analysis", snapshot: try analysisProvider(root), dataRoot: root
            )
        }

        try YAMLArtifactStore(dataRoot: root).save(
            try brief(),
            to: PipelineLayout.briefFile
        )
        try YAMLArtifactStore(dataRoot: root).save(
            ProjectMeta(project: "demo", mode: .section, budgetEur: 50),
            to: PipelineLayout.projectFile
        )
        let declinePath = "brief/greenfield-confirmation.json"
        let declineBytes = Data(#"{"decision":"greenfield"}"#.utf8)
        let declineURL = root.appendingPathComponent(declinePath)
        try FileManager.default.createDirectory(at: declineURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try declineBytes.write(to: declineURL, options: .atomic)
        let decline = CanonicalArtifactReferenceV1(id: "greenfield", role: "core.intake",
            path: declinePath, sha256: FileDigest.sha256(of: declineBytes))
        let source = StorySourceV1(header: .init(projectID: "demo", revision: 1,
            origin: .userSupplied, inputs: [decline]), declineReceipt: decline)
        try source.requireCurrentBytes(dataRoot: root)
        try JSONArtifactStore(dataRoot: root).save(source, to: StorySourceV1.currentPath)
        let analysis = CanonicalArtifactReferenceV1(id: "analysis", role: "musicvideo.analysis",
            path: "analysis/song.json", sha256: try FileDigest.sha256(of: analysisURL))
        let track = CanonicalArtifactReferenceV1(id: "track", role: "musicvideo.track",
            path: "audio/song.wav", sha256: try FileDigest.sha256(of: root.appendingPathComponent("audio/song.wav")))
        let range = PlaybackRangeV1(header: .init(projectID: "demo", revision: 1,
            origin: .userSupplied, inputs: [analysis, track]), kind: .fullSong, analysis: analysis,
            timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), audioDurationTicks: 288,
            startTicks: 0, durationTicks: 288)
        try range.validate()
        try range.header.requireCurrentInputs(dataRoot: root)
        try JSONArtifactStore(dataRoot: root).save(range, to: PlaybackRangeV1.currentPath)
        let briefProvider = try #require(
            registry.phaseLineageProviders["brief"]
        )
        try PipelineLineageStore.record(
            phase: "brief",
            snapshot: try briefProvider(root),
            dataRoot: root
        )
        let briefRequirement = try #require(
            registry.gateRequirements["brief"]
        )
        try briefRequirement(root)
        try PipelineLineageStore.requireCurrent(
            phase: "brief", snapshot: try briefProvider(root), dataRoot: root
        )

        interpretation["overall_character"] = "Changed again upstream."
        object["interpretation"] = interpretation
        try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        ).write(to: analysisURL, options: .atomic)
        #expect(throws: GateBlocked("Can't approve \"brief\": an upstream input changed after this artifact "
            + "was written. Rebuild the phase from the current pipeline state.")) {
            try PipelineLineageStore.requireCurrent(
                phase: "brief", snapshot: try briefProvider(root), dataRoot: root
            )
        }
    }

    @Test("every release pipeline gate fails closed when its artifact is absent")
    func everyReleaseGateFailsClosed() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-gates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try YAMLArtifactStore(dataRoot: root).save(
            ProjectMeta(project: "demo", mode: .beat),
            to: PipelineLayout.projectFile
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("shotlist", isDirectory: true), withIntermediateDirectories: true
        )
        PackCatalog.register(MusicvideoPack())
        let registry = PackCatalog.registry(activePack: "musicvideo")
        for phase in [
            "project_init", "analysis", "brief", "production_design",
            "treatment", "storyboard", "bible", "shotlist", "sanity",
            "frames", "render",
        ] {
            let requirement = try #require(registry.gateRequirements[phase])
            if ["treatment", "storyboard"].contains(phase) {
                #expect(throws: ProjectLocalFileError.missingOrNonRegularFile(TreatmentCausalityV2.currentPath)) {
                    try requirement(root)
                }
            } else if ["shotlist", "sanity", "frames", "render"].contains(phase) {
                #expect(throws: ProductionPlanningError.invalid("productionPlan.missing")) {
                    try requirement(root)
                }
            } else if phase == "bible" {
                #expect(throws: GateBlocked("The current production Bible is missing.")) {
                    try requirement(root)
                }
            } else {
                #expect(throws: GateBlocked.self, "\(phase) must fail closed") {
                    try requirement(root)
                }
            }
        }
    }

    @Test("storyboard gate binds every section to the measured analysis timeline")
    func storyboardRequirement() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeAnalysis(
            root,
            beats: [0, 0.5, 1],
            downbeats: [0, 2],
            duration: 12,
            sectionLabels: [[
                "index": "0",
                "label": "intro",
                "confidence": "0.9",
            ]]
        )
        let steps = try storyboardSteps()
        let valid = try Storyboard(
            meta: try StoryboardMeta(
                project: "demo",
                version: 1,
                generated: "2026-07-26T00:00:00Z",
                summaryOneline: "A measured opening."
            ),
            sections: [
                try Section(
                    id: "intro",
                    label: "intro",
                    timeStart: 0,
                    timeEnd: 12,
                    energy: "low",
                    function: "aufbau",
                    steps: steps
                ),
            ]
        )
        try StoryboardStore.save(valid, to: root)
        try MusicvideoGateChecks.requireRealStoryboard(dataRoot: root)

        let unanchored = try Storyboard(
            meta: try StoryboardMeta(
                project: "demo",
                version: 2,
                generated: "2026-07-26T00:00:00Z",
                summaryOneline: "An unanchored opening."
            ),
            sections: [
                try Section(
                    id: "intro",
                    label: "intro",
                    timeStart: 0,
                    timeEnd: 12,
                    energy: "low",
                    function: "aufbau",
                    steps: try storyboardSteps(firstBlocking: [[
                        "character_ref": "performer",
                        "position": "left third",
                        "pose": "standing",
                        "gaze": "toward the yard",
                        "relation_to_set": "beside the gate",
                        "set_anchor": "screen-left",
                    ]])
                ),
            ]
        )
        try StoryboardStore.save(unanchored, to: root)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealStoryboard(dataRoot: root)
        }

        let truncated = try Storyboard(
            meta: try StoryboardMeta(
                project: "demo",
                version: 3,
                generated: "2026-07-26T00:00:00Z",
                summaryOneline: "An incomplete opening."
            ),
            sections: [
                try Section(
                    id: "intro",
                    label: "intro",
                    timeStart: 0,
                    timeEnd: 6,
                    energy: "low",
                    function: "aufbau",
                    steps: steps
                ),
            ]
        )
        try StoryboardStore.save(truncated, to: root)
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealStoryboard(dataRoot: root)
        }
    }

    @Test("planning gates accept coherent artifacts and enforce shot plan ownership")
    func coherentPlanningArtifacts() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeAnalysis(
            root,
            beats: [0, 0.5, 1],
            downbeats: [0, 2],
            duration: 12,
            sectionLabels: [[
                "index": "0",
                "label": "intro",
                "confidence": "0.9",
            ]]
        )

        try YAMLArtifactStore(dataRoot: root).save(
            try brief(),
            to: PipelineLayout.briefFile
        )
        try YAMLArtifactStore(dataRoot: root).save(
            ProjectMeta(project: "demo", mode: .section, budgetEur: 50),
            to: PipelineLayout.projectFile
        )
        try MusicvideoGateChecks.requireRealBrief(dataRoot: root)

        try YAMLArtifactStore(dataRoot: root).save(
            try ProductionDesign(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                colorScript: ["intro": "Muted blue dawn."]
            ),
            to: "production_design/production_design.yaml"
        )
        try MusicvideoGateChecks.requireRealProductionDesign(dataRoot: root)

        try TreatmentStore.save(
            Treatment(
                meta: try TreatmentMeta(
                    project: "demo",
                    version: 1,
                    generated: "2026-07-26T00:00:00Z",
                    origin: .agentProposal,
                    generator: "test",
                    summaryOneline: "A restrained dawn resolves into motion."
                ),
                bodyMarkdown: "The restrained hand-drawn animation observes "
                    + "the empty yard before the day begins."
            ),
            to: root
        )
        try MusicvideoGateChecks.requireRealTreatment(dataRoot: root)

        let steps = try storyboardSteps()
        try StoryboardStore.save(
            try Storyboard(
                meta: try StoryboardMeta(
                    project: "demo",
                    version: 1,
                    generated: "2026-07-26T00:00:00Z",
                    summaryOneline: "A restrained dawn."
                ),
                sections: [
                    try Section(
                        id: "intro",
                        label: "intro",
                        timeStart: 0,
                        timeEnd: 12,
                        energy: "low",
                        function: "aufbau",
                        steps: steps
                    ),
                ]
            ),
            to: root
        )
        try MusicvideoGateChecks.requireRealStoryboard(dataRoot: root)

        let anchor = root.appendingPathComponent("bible/yard-wide.png")
        try FileManager.default.createDirectory(
            at: anchor.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("anchor".utf8).write(to: anchor)
        try YAMLArtifactStore(dataRoot: root).save(
            try Bible(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                look: LookGuide(style: "restrained hand-drawn animation"),
                locations: [
                    try Location(
                        id: "yard",
                        name: "Schoolyard",
                        visualPrompt: "A quiet schoolyard at blue hour.",
                        sheets: ["wide": "bible/yard-wide.png"]
                    ),
                ]
            ),
            to: PipelineLayout.bibleFile
        )
        try writeGeneratedBibleProof(
            root,
            path: "bible/yard-wide.png"
        )
        try MusicvideoGateChecks.requireRealBible(dataRoot: root)

        _ = try saveShotlistWithExecutionPlan(try shotlist(), to: root)
        try MusicvideoGateChecks.requireRealShotlist(dataRoot: root)

        _ = try saveShotlistWithExecutionPlan(
            try shotlist(generator: "shotlist-agent@write_shotlist"),
            to: root
        )
        try MusicvideoGateChecks.requireRealShotlist(dataRoot: root)

        _ = try saveShotlistWithExecutionPlan(
            try shotlist(generator: "shotlist-agent@write_shotlist/v3"),
            to: root
        )
        try MusicvideoGateChecks.requireRealShotlist(dataRoot: root)

        _ = try saveShotlistWithExecutionPlan(
            try shotlist(generator: Shotlist.agentWriterGenerator),
            to: root
        )
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealShotlist(dataRoot: root)
        }

        let plan = try ShotProductionPlan(
            primaryAction: "The performer holds the opening pose.",
            cameraMovement: .static,
            narrativeBeat: .establish,
            renderability: .green,
            continuityLocks: []
        )
        _ = try saveShotlistWithExecutionPlan(
            try shotlist(
                keyframeStrategy: .none,
                sourceMode: .imported,
                productionPlan: plan,
                generator: Shotlist.agentWriterGenerator
            ),
            to: root
        )
        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealShotlist(dataRoot: root)
        }

        _ = try saveShotlistWithExecutionPlan(
            try shotlist(
                productionPlan: plan,
                generator: Shotlist.agentWriterGenerator
            ),
            to: root
        )
        try MusicvideoGateChecks.requireRealShotlist(dataRoot: root)
    }

    @Test("planning gates reject non-image reference files")
    func planningGateRejectsNonImageReference() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeAnalysis(
            root,
            beats: [0, 0.5, 1],
            downbeats: [0, 2],
            duration: 12,
            sectionLabels: [[
                "index": "0",
                "label": "intro",
                "confidence": "0.9",
            ]]
        )
        try YAMLArtifactStore(dataRoot: root).save(
            try brief(),
            to: PipelineLayout.briefFile
        )
        try YAMLArtifactStore(dataRoot: root).save(
            ProjectMeta(project: "demo", mode: .section, budgetEur: 50),
            to: PipelineLayout.projectFile
        )
        let reference = root.appendingPathComponent(
            "production_design/refs/style.txt"
        )
        try FileManager.default.createDirectory(
            at: reference.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not an image".utf8).write(to: reference)
        try YAMLArtifactStore(dataRoot: root).save(
            try ProductionDesign(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                visualMedium: .animation2d,
                visualMediumNotes: "restrained hand-drawn animation",
                refs: [
                    ProductionDesignReference(
                        path: "production_design/refs/style.txt"
                    ),
                ]
            ),
            to: "production_design/production_design.yaml"
        )

        #expect(throws: GateBlocked.self) {
            try MusicvideoGateChecks.requireRealProductionDesign(
                dataRoot: root
            )
        }
    }

    @Test("bible gate requires every view demanded by the storyboard")
    func bibleRequiresStoryboardViews() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try writePlanningStyle(root)
        let steps = try storyboardSteps(locationView: "entrance")
        try StoryboardStore.save(
            try Storyboard(
                meta: try StoryboardMeta(
                    project: "demo",
                    version: 1,
                    generated: "2026-07-26T00:00:00Z",
                    summaryOneline: "The gate opens the film."
                ),
                sections: [
                    try Section(
                        id: "intro",
                        label: "intro",
                        timeStart: 0,
                        timeEnd: 12,
                        energy: "low",
                        function: "aufbau",
                        steps: steps
                    ),
                ]
            ),
            to: root
        )
        let anchor = root.appendingPathComponent("bible/wide.png")
        try FileManager.default.createDirectory(
            at: anchor.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("anchor".utf8).write(to: anchor)
        let missing = try Bible(
            project: "demo",
            generated: "2026-07-26T00:00:00Z",
            generator: "test",
            look: LookGuide(style: "restrained hand-drawn animation"),
            locations: [
                try Location(
                    id: "yard",
                    name: "Schoolyard",
                    visualPrompt: "A quiet schoolyard.",
                    sheets: ["wide": "bible/wide.png"]
                ),
            ]
        )
        try YAMLArtifactStore(dataRoot: root).save(
            missing,
            to: PipelineLayout.bibleFile
        )
        try writeGeneratedBibleProof(
            root,
            path: "bible/wide.png"
        )
        do {
            try MusicvideoGateChecks.requireRealBible(dataRoot: root)
            Issue.record("Bible approval must require the requested location view")
        } catch let failure as PhaseArtifactFailure {
            #expect(failure.requirement == .locationViews)
            #expect(failure.diagnostic.contains("entrance"))
        }
    }

    @Test("bible gate accepts an explicitly confirmed existing Canon view")
    func bibleAcceptsConfirmedCanonView() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try writePlanningStyle(root)
        try StoryboardStore.save(
            try Storyboard(
                meta: try StoryboardMeta(
                    project: "demo",
                    version: 1,
                    generated: "2026-07-26T00:00:00Z",
                    summaryOneline: "The yard establishes the film."
                ),
                sections: [
                    try Section(
                        id: "intro",
                        label: "intro",
                        timeStart: 0,
                        timeEnd: 12,
                        energy: "low",
                        function: "aufbau",
                        steps: try storyboardSteps()
                    ),
                ]
            ),
            to: root
        )
        let path = "import/locations/yard/wide.png"
        let image = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: image.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("confirmed-canon".utf8).write(to: image)
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .character,
            identityName: "Schoolyard",
            identitySlug: "yard",
            paths: [path],
            dataRoot: root,
            confirmedAt: "2026-07-26T00:00:00Z"
        )
        try YAMLArtifactStore(dataRoot: root).save(
            try Bible(
                project: "demo",
                generated: "2026-07-26T00:00:00Z",
                generator: "test",
                look: LookGuide(style: "restrained hand-drawn animation"),
                locations: [
                    try Location(
                        id: "yard",
                        name: "Schoolyard",
                        visualPrompt: "A quiet schoolyard at blue hour.",
                        sheets: ["wide": path]
                    ),
                ]
            ),
            to: PipelineLayout.bibleFile
        )

        #expect(throws: PhaseArtifactFailure.self) {
            try MusicvideoGateChecks.requireRealBible(dataRoot: root)
        }
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .location,
            identityName: "Different location",
            identitySlug: "other-yard",
            paths: [path],
            dataRoot: root,
            confirmedAt: "2026-07-26T00:00:00Z"
        )
        #expect(throws: PhaseArtifactFailure.self) {
            try MusicvideoGateChecks.requireRealBible(dataRoot: root)
        }
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .location,
            identityName: "Schoolyard",
            identitySlug: "other-yard",
            paths: [path],
            dataRoot: root,
            confirmedAt: "2026-07-26T00:00:00Z"
        )
        #expect(throws: PhaseArtifactFailure.self) {
            try MusicvideoGateChecks.requireRealBible(dataRoot: root)
        }
        try ConfirmedIdentityAssetStoreV1.recordIntake(
            role: .location,
            identityName: "Schoolyard",
            identitySlug: "yard",
            paths: [path],
            dataRoot: root,
            confirmedAt: "2026-07-26T00:00:00Z"
        )
        try MusicvideoGateChecks.requireRealBible(dataRoot: root)

        try Data("changed-after-confirmation".utf8).write(to: image)
        #expect(throws: PhaseArtifactFailure.self) {
            try MusicvideoGateChecks.requireRealBible(dataRoot: root)
        }
    }

    @Test("checkApprovable passes with no requirement and rethrows a blocked one")
    func checkApprovable() throws {
        let root = FileManager.default.temporaryDirectory
        try GateGuard.checkApprovable(phase: "brief", dataRoot: root, requirement: nil)
        #expect(throws: GateBlocked.self) {
            try GateGuard.checkApprovable(phase: "analysis", dataRoot: root, requirement: { _ in throw GateBlocked("nope") })
        }
    }

    @Test("requireChain blocks until every upstream gate is approved")
    func requireChainBlocks() throws {
        var gates = Gates(project: "p")
        GatesOperations.approve(&gates, phase: "project_init")
        #expect(throws: GateBlocked.self) {
            try GateGuard.requireChain(gates, order: coreGatePhases, through: "brief")
        }
        GatesOperations.approve(&gates, phase: "brief")
        try GateGuard.requireChain(gates, order: coreGatePhases, through: "brief")
    }

    @Test("requirePriorApproved enforces in-order approval")
    func priorApproved() throws {
        var gates = Gates(project: "p")
        // The first phase has no predecessors — always approvable.
        try GateGuard.requirePriorApproved(gates, order: coreGatePhases, phase: "project_init")
        // brief needs project_init first.
        #expect(throws: GateBlocked.self) {
            try GateGuard.requirePriorApproved(gates, order: coreGatePhases, phase: "brief")
        }
        GatesOperations.approve(&gates, phase: "project_init")
        try GateGuard.requirePriorApproved(gates, order: coreGatePhases, phase: "brief")
    }
}
