import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine

/// The native `assemble_timeline` workflow tool: places reviewed sources on a dedicated
/// assembly video track and applies the same canonical plan idempotently.
/// Driven through ToolExecutor against a temp scaffolded project
/// with a synthetic analysis + shotlist + render manifest.
@MainActor
@Suite("assemble_timeline")
struct AssembleTimelineTests {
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

    // 120 BPM at 30 fps: beats every 0.5 s (15 frames), downbeats every 2 s.
    private static let analysisJSON = """
        {
          "beats": [0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0],
          "downbeats": [0.0, 2.0, 4.0],
          "bpm": 120.0,
          "duration_s": 4.0,
          "sections": [
            {"start": 0.0, "end": 2.0, "index": 0, "cluster": 0},
            {"start": 2.0, "end": 4.0, "index": 1, "cluster": 1}
          ]
        }
        """

    /// Scaffold a project, drop a stub song in audio/, write the analysis artifact, save a 2-shot
    /// shotlist, and write two stub render outputs on disk. Returns
    /// (harness, dataRoot, cleanup-root, [output paths]).
    private func setup() throws -> (ToolHarness, URL, URL, [String]) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("assemble-\(UUID().uuidString)", isDirectory: true)
        let home = tmp.appendingPathComponent("proj", isDirectory: true)
        let dataRoot = try ProjectScaffold.initProject(home: home, name: "demo", mode: .section)

        // Song stub in audio/ so the analysis artifact path resolves to analysis/song.json.
        let audioDir = dataRoot.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: audioDir.appendingPathComponent("song.wav"))

        let analysisDir = dataRoot.appendingPathComponent("analysis", isDirectory: true)
        try FileManager.default.createDirectory(at: analysisDir, withIntermediateDirectories: true)
        try Data(Self.analysisJSON.utf8).write(to: analysisDir.appendingPathComponent("song.json"))

        let song = try Song(title: "t", audioPath: "audio/song.wav", analysisPath: "analysis/song.json", bpm: 120.0, durationS: 4.0)
        func shot(_ id: String, _ section: String, _ start: Double, _ end: Double) throws -> Shot {
            try Shot(
                id: id, section: section, timeStart: start, timeEnd: end, durationS: end - start,
                type: .performance, description: "desc", visualPrompt: "a wide shot", mood: "m"
            )
        }
        let shotlist = try Shotlist(
            schema_: shotlistSchemaVersion, mode: .section, project: "demo", song: song,
            generated: "2026-01-01", generator: "test",
            shots: [
                try shot("s001", "verse", 0.0, 1.0),
                try shot("s002", "verse", 1.0, 4.0),
            ]
        )
        _ = try saveShotlist(shotlist, to: dataRoot)

        // assemble_timeline is gated on an approved plan — approve the chain so these tests exercise
        // assembly, not gate policy (the gate itself is covered by the blocked test below).
        try approvePlanChain(dataRoot: dataRoot)
        try Fixtures.prepareProjectPackage(at: home)

        let harness = ToolHarness()
        harness.editor.projectURL = home
        let workingDataRoot = try #require(
            harness.editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
        )
        let projectHome = FrameInventory.projectHome(of: workingDataRoot)
        let outA = projectHome.appendingPathComponent("s001.mp4")
        let outB = projectHome.appendingPathComponent("s002.mp4")
        try Data("clipA".utf8).write(to: outA)
        try Data("clipB".utf8).write(to: outB)
        let currentShotlist = try #require(
            try loadShotlist(dataRoot: workingDataRoot)
        )
        func generationInput(for shotId: String) throws -> GenerationInput {
            let shot = try #require(
                currentShotlist.shots.first { $0.id == shotId }
            )
            let requirements = shot.requiredVideoPromptDirectives(revision: .current, cameraDuty: false)
                .joined(separator: ". ")
            var input = GenerationInput(
                prompt: "Compiled provider prompt."
                    + (requirements.isEmpty ? "" : " \(requirements)"),
                model: "video-model",
                duration: 1,
                aspectRatio: "16:9"
            )
            input.promptShotId = shotId
            input.promptProjectKey = harness.editor.projectId
                ?? workingDataRoot.standardizedFileURL
                    .resolvingSymlinksInPath().path
            input.promptShotFingerprint = try PromptCompiler.shotFingerprint(
                shot
            )
            input.productionRouting = PipelineProductionRoutingTests.generationInput(
                requirement: ProductionRequirementV1(
                    modalityID: CapabilityModalityV1.video.rawValue,
                    modeIDs: ["text-to-video"],
                    visibleEntityCount: 0,
                    duration: RequestedDurationV1(
                        preferredSeconds: 1,
                        minimumSeconds: 1,
                        maximumSeconds: 1
                    ),
                    aspectRatio: "16:9",
                    requiresOutputAudio: false
                ),
                modelID: "video-model",
                projectID: "demo",
                shotID: shotId
            ).productionRouting
            return input
        }
        harness.editor.mediaAssets.append(
            MediaAsset(
                id: "s001-video",
                url: outA,
                type: .video,
                name: "s001",
                generationInput: try generationInput(for: "s001")
            )
        )
        harness.editor.mediaAssets.append(
            MediaAsset(
                id: "s002-video",
                url: outB,
                type: .video,
                name: "s002",
                generationInput: try generationInput(for: "s002")
            )
        )
        return (
            harness,
            workingDataRoot,
            tmp,
            ["s001-video", "s002-video"]
        )
    }

    /// Approve every core phase up to and including shotlist, so assemble_timeline's require-chain passes.
    private func approvePlanChain(dataRoot: URL) throws {
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = (try? store.load(Gates.self, at: PipelineLayout.gatesFile)) ?? Gates(project: "demo")
        for phase in ["project_init", "brief", "production_design", "treatment", "storyboard", "bible", "shotlist"] {
            GatesOperations.approve(&gates, phase: phase)
        }
        try store.save(gates, to: PipelineLayout.gatesFile)
    }

    private func publishImportedExecutionPlan(
        shotlist: Shotlist,
        sourcePath: String,
        dataRoot: URL
    ) throws {
        let sourceURL = try ProjectLocalFile.resolve(
            sourcePath,
            dataRoot: dataRoot
        )
        let media = ProjectMediaReferenceV1(
            id: "source-s001",
            role: "core.project-media",
            path: sourcePath,
            sha256: try FileDigest.sha256(of: sourceURL)
        )
        let context = ProjectCreativeContextV1(
            projectID: shotlist.project,
            artifacts: [],
            media: [media]
        )
        let contextData = try ExecutionPlanCanonicalCodec.encode(context)
        let plan = ExecutionPlanV1(
            id: "import-only-plan",
            projectID: shotlist.project,
            creativeContext: CanonicalArtifactReferenceV1(
                id: ExecutionPlanV1.creativeContextArtifactID,
                role: ExecutionPlanV1.creativeContextArtifactRole,
                path: PipelineLayout.creativeContextFile,
                sha256: FileDigest.sha256(of: contextData)
            ),
            shots: [
                ExecutionShotV1(
                    id: "s001",
                    sourceMode: .imported,
                    sourceAssetID: media.id,
                    startState: ExecutionStateV1(
                        summary: "The source clip begins."
                    ),
                    endState: ExecutionStateV1(
                        summary: "The source clip ends."
                    ),
                    primaryAction: "Use the selected source performance.",
                    camera: ExecutionCameraPlanV1(movementID: "static"),
                    continuityLocks: [],
                    renderability: .green,
                    acceptance: [
                        ExecutionAcceptanceCriterionV1(
                            id: "source-current",
                            requirement: "Use the exact approved imported source.",
                            severity: "required"
                        ),
                    ]
                ),
            ]
        )
        try ExecutionPlanValidator.validate(plan, against: context)
        let planData = try ExecutionPlanCanonicalCodec.encode(plan)
        let publication = ExecutionPlanPublication(
            schema: "execution-plan-publication/v1",
            contextSHA256: FileDigest.sha256(of: contextData),
            planSHA256: FileDigest.sha256(of: planData)
        )
        for (data, path) in [
            (contextData, PipelineLayout.creativeContextFile),
            (planData, PipelineLayout.executionPlanFile),
            (
                try JSONEncoder().encode(publication),
                ExecutionPlanV1.publicationArtifactPath
            ),
        ] {
            let url = dataRoot.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        }
    }

    /// Record s001 and s002 as rendered for `phase`; s003 stays unrendered.
    private func recordTwoRenders(_ h: ToolHarness, dataRoot: URL, outputs: [String], phase: String = "final") async throws {
        _ = try await h.runOK("record_render", args: [
            "project_dir": dataRoot.path, "phase": phase, "shot_id": "s001", "output": outputs[0],
        ])
        _ = try await h.runOK("record_render", args: [
            "project_dir": dataRoot.path, "phase": phase, "shot_id": "s002", "output": outputs[1],
        ])
        #expect(try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: "demo", phase: phase).selected.isEmpty)
        try await recordAcceptedTakeReviews(h, dataRoot: dataRoot, phase: phase)
    }

    private func recordAcceptedTakeReviews(_ h: ToolHarness, dataRoot: URL, phase: String, additionalDuration: Double = 0) async throws {
        let index = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: "demo", phase: phase)
        let shotlist = try #require(try loadShotlist(dataRoot: dataRoot))
        for takeID in index.takeIDs {
            let take = try PipelineRenderTakeStore.take(id: takeID, dataRoot: dataRoot, phase: phase)
            let duration = try #require(shotlist.shots.first(where: { $0.id == take.shotID })).durationS + additionalDuration
            let findings = TakeReview.Pass.allCases.map {
                TakeReview.Finding(pass: $0, verdict: .conforms, observation: "Reviewed fixture pass.",
                    startSeconds: 0, endSeconds: duration)
            }
            let review = TakeReview(schema: "take-review/v1", takeID: takeID,
                outputSHA256: take.output.sha256, durationValue: Int64(duration * 1_000),
                durationTimescale: 1_000, reviewer: "native-user", findings: findings,
                reviewedAt: "2026-09-09T00:00:00Z")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(review)
            let current = dataRoot.appendingPathComponent(TakeReview.path(takeID: takeID))
            let archived = dataRoot.appendingPathComponent(
                "renders/takes/reviews/\(takeID)/\(FileDigest.sha256(of: data)).v1.json"
            )
            try FileManager.default.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: current, options: .atomic)
            try data.write(to: archived, options: .atomic)
            _ = try await h.runOK("record_render", args: [
                "project_dir": dataRoot.path, "phase": phase, "shot_id": take.shotID,
                "output": take.generationEventID, "expected_take_id": takeID,
            ])
        }
    }

    // MARK: - hard gate

    @Test("recording a candidate cannot select it without an accepted review")
    func unreviewedCandidateCannotBeSelected() async throws {
        let (h, dataRoot, cleanup, outputs) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        _ = try await h.runOK("record_render", args: ["phase": "final", "shot_id": "s001", "output": outputs[0]])
        let before = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: "demo", phase: "final")
        let takeID = try #require(before.takeIDs.first)
        #expect(before.selected.isEmpty)
        let rejected = await h.runRaw("record_render", args: [
            "phase": "final", "shot_id": "s001", "output": outputs[0], "expected_take_id": takeID,
        ])
        #expect(rejected.isError)
        #expect(ToolHarness.textOf(rejected).contains("Review and accept the exact take before selecting it."))
        #expect(try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: "demo", phase: "final") == before)
        try await recordAcceptedTakeReviews(h, dataRoot: dataRoot, phase: "final")
        #expect(try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: "demo", phase: "final").selected["s001"] == takeID)
    }

    @Test("assemble_timeline is blocked until the plan chain is approved")
    func assembleBlockedOnUnapprovedPlan() async throws {
        let (h, dataRoot, cleanup, outputs) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try await recordTwoRenders(h, dataRoot: dataRoot, outputs: outputs)

        // Un-approve an upstream gate — assembly must refuse (deterministic terminal backstop).
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        GatesOperations.reset(&gates, phase: "shotlist")
        try store.save(gates, to: PipelineLayout.gatesFile)

        let blocked = await h.runRaw("assemble_timeline", args: ["project_dir": dataRoot.path, "phase": "final"])
        #expect(blocked.isError == true)

        // Re-approve → assembly proceeds.
        GatesOperations.approve(&gates, phase: "shotlist")
        try store.save(gates, to: PipelineLayout.gatesFile)
        let ok = await h.runRaw("assemble_timeline", args: ["project_dir": dataRoot.path, "phase": "final"])
        #expect(ok.isError == false)
    }

    // MARK: - happy path

    @Test("generic assembly places every reviewed shot without requiring music semantics")
    func assemblesToTheBeat() async throws {
        let (h, dataRoot, cleanup, outputs) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try await recordTwoRenders(h, dataRoot: dataRoot, outputs: outputs)

        let result = try #require(try await h.runOK("assemble_timeline", args: [
            "project_dir": dataRoot.path, "phase": "final",
        ]) as? [String: Any])

        #expect(result["shots_placed"] as? Int == 2)
        let placements = try #require(result["placements"] as? [[String: Any]])
        #expect(placements.count == 2)
        // Generic policy preserves the authored shot timings.
        let startFrames = placements.compactMap { $0["start_frame"] as? Int }
        #expect(startFrames == [0, 30])

        let skipped = try #require(result["skipped"] as? [[String: Any]])
        #expect(skipped.isEmpty)

        // The video track carries exactly the two placed clips.
        let videoIndex = try #require(result["video_track_index"] as? Int)
        #expect(h.editor.timeline.tracks[videoIndex].type == .video)
        #expect(h.editor.timeline.tracks[videoIndex].clips.count == 2)
        #expect(
            Set(h.editor.timeline.tracks[videoIndex].clips.map(\.mediaRef))
                == ["s001-video", "s002-video"]
        )

        #expect(result["song_missing"] as? Bool == true)
        let audioClips = h.editor.timeline.tracks.filter { $0.type == .audio }.flatMap { $0.clips }
        #expect(audioClips.isEmpty)
    }

    // MARK: - re-run replaces, does not duplicate

    @Test("generated takes trim the pre-handle and refuse a source shorter than the net action plus handle")
    func trimsGeneratedHandles() async throws {
        let (h, dataRoot, cleanup, outputs) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try await recordTwoRenders(h, dataRoot: dataRoot, outputs: outputs)
        let brief = try Brief(project: "demo", generated: "fixture", mission: .demo,
            targetPlatform: "YouTube", aspectRatio: .landscape16x9, projectMode: "section",
            conceptType: .narrative, visualMedium: .liveActionRealistic, figures: .none,
            lyricsIntegration: .ignored, cutHandlesMode: .withOverlap)
        try YAMLArtifactStore(dataRoot: dataRoot).save(brief, to: PipelineLayout.briefFile)
        let timelineBefore = h.editor.timeline
        let tooShort = await h.runRaw("assemble_timeline", args: ["phase": "final"])
        #expect(tooShort.isError)
        #expect(ToolHarness.textOf(tooShort).contains("shorter than its planned timeline placement"))
        #expect(ToolHarness.textOf(tooShort).contains("Select an explicit reviewed take range"))
        #expect(h.editor.timeline == timelineBefore)
        try await recordAcceptedTakeReviews(h, dataRoot: dataRoot, phase: "final", additionalDuration: 2)
        _ = try await h.runOK("assemble_timeline", args: ["phase": "final"])
        let state = try #require(try PipelineAssemblyStore.load(dataRoot: dataRoot))
        #expect(state.plan.selectedMedia.map(\.sourceStartFrame) == [30, 30])
        #expect(state.plan.selectedMedia.map(\.sourceEndFrame) == [60, 120])
        let clips = h.editor.timeline.tracks.filter { $0.type == .video }.flatMap(\.clips)
        #expect(clips.map(\.trimStartFrame) == [30, 30])
        #expect(clips.map(\.durationFrames) == [30, 90])
    }

    @Test("assembling again rebuilds in place — no duplicated clips or song")
    func reRunReplaces() async throws {
        let (h, dataRoot, cleanup, outputs) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try await recordTwoRenders(h, dataRoot: dataRoot, outputs: outputs)

        _ = try await h.runOK("assemble_timeline", args: ["project_dir": dataRoot.path, "phase": "final"])
        let videoClipsAfterFirst = h.editor.timeline.tracks.filter { $0.type == .video }.flatMap { $0.clips }.count
        #expect(videoClipsAfterFirst == 2)

        let second = try #require(try await h.runOK("assemble_timeline", args: [
            "project_dir": dataRoot.path, "phase": "final",
        ]) as? [String: Any])
        #expect(second["shots_placed"] as? Int == 2)

        // Still two video clips and no implicit audio — the identical plan was not duplicated.
        let videoClips = h.editor.timeline.tracks.filter { $0.type == .video }.flatMap { $0.clips }
        let audioClips = h.editor.timeline.tracks.filter { $0.type == .audio }.flatMap { $0.clips }
        #expect(videoClips.count == 2)
        #expect(audioClips.isEmpty)
        #expect(second["idempotent"] as? Bool == true)
    }

    // MARK: - actionable errors

    @Test("errors when no shots are rendered yet")
    func errorsWithoutRenders() async throws {
        let (h, dataRoot, cleanup, _) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let result = await h.runRaw("assemble_timeline", args: ["project_dir": dataRoot.path, "phase": "final"])
        #expect(result.isError)
        #expect(ToolHarness.textOf(result).contains("requires every selected shot source"))
    }

    @Test("generic assembly works when the analysis artifact is missing")
    func worksWithoutAnalysis() async throws {
        let (h, dataRoot, cleanup, outputs) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        try FileManager.default.removeItem(at: dataRoot.appendingPathComponent("analysis/song.json"))
        try await recordTwoRenders(h, dataRoot: dataRoot, outputs: outputs)

        let result = await h.runRaw("assemble_timeline", args: ["project_dir": dataRoot.path, "phase": "final"])
        #expect(result.isError == false)
    }

    @Test("an imported-only plan assembles without a provider render")
    func assemblesImportedSourceWithoutGeneration() async throws {
        let (h, dataRoot, cleanup, _) = try setup()
        defer {
            h.editor.releaseWorkingCopy()
            try? FileManager.default.removeItem(at: cleanup)
        }
        let sourcePath = "media/imported.mp4"
        let sourceURL = dataRoot.appendingPathComponent(sourcePath)
        try FileManager.default.createDirectory(
            at: sourceURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("approved-import".utf8).write(to: sourceURL)
        h.editor.mediaAssets.append(MediaAsset(
            id: "imported-source",
            url: sourceURL,
            type: .video,
            name: "approved-import"
        ))
        let song = try Song(
            title: "t",
            audioPath: "audio/song.wav",
            analysisPath: "analysis/song.json",
            bpm: 120,
            durationS: 4
        )
        let imported = try Shot(
            id: "s001",
            section: "verse",
            timeStart: 0,
            timeEnd: 4,
            durationS: 4,
            type: .performance,
            sourceMode: .imported,
            description: "Use the approved performance.",
            visualPrompt: "The approved performance fills the frame.",
            mood: "restrained",
            keyframeStrategy: .none,
            sourcePath: sourcePath
        )
        let shotlist = try Shotlist(
            schema_: shotlistSchemaVersion,
            mode: .section,
            project: "demo",
            song: song,
            generated: "2026-09-09T00:00:00Z",
            generator: "test",
            shots: [imported]
        )
        _ = try saveShotlist(shotlist, to: dataRoot)
        try publishImportedExecutionPlan(
            shotlist: shotlist,
            sourcePath: sourcePath,
            dataRoot: dataRoot
        )

        let result = try #require(try await h.runOK(
            "assemble_timeline",
            args: ["project_dir": dataRoot.path, "phase": "final"]
        ) as? [String: Any])
        #expect(result["shots_placed"] as? Int == 1)
        #expect((result["skipped"] as? [[String: Any]])?.isEmpty == true)
        let proof = try JSONDecoder().decode(
            TimelineAssemblyProofV1.self,
            from: Data(contentsOf: dataRoot.appendingPathComponent("assembly.json"))
        )
        #expect(proof.placements.first?.sourcePath == sourcePath)
        #expect(proof.placements.first?.sourceKind == .video)
        let sourceData = try Data(contentsOf: sourceURL)
        #expect(proof.placements.first?.sourceSHA256
            == FileDigest.sha256(of: sourceData))
    }
}
