import AppKit
import AVFoundation
import NexGenEngine

@MainActor
enum ProductionV2OwnerAcceptance {
    enum Kind: String { case core, musicvideo }

    static func run(kind: Kind, output: URL, continuing flow: MusicvideoHostFlowAcceptance? = nil,
                    privateSongSHA256: String? = nil, performanceAlignment: Bool = false) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested || (MusicvideoHostFlowAcceptance.isRequested && flow != nil) else { throw GateBlocked("The owner driver requires explicit native acceptance.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard flow == nil || (kind == .musicvideo && privateSongSHA256?.count == 64) else {
            throw GateBlocked("Continue the actual private Music Video document with its verified original song digest.")
        }
        guard !performanceAlignment || (kind == .musicvideo && flow == nil) else { throw GateBlocked("Performance acceptance requires its own actual Music Video startup.") }
        let mixed = flow == nil
        let generation = try ProductionV2GenerationAcceptance()
        defer { generation.close() }
        let coreRuntime = ProductionV2RecordingRuntime()
        let original: ProductionPlanningAcceptanceFixture.Context
        let startup: MusicvideoHostFlowAcceptance?
        switch kind {
        case .core:
            original = try await ProductionCoreStartupOwnerAcceptance.start(runtime: coreRuntime, output: output)
            startup = nil
        case .musicvideo:
            let actualFlow: MusicvideoHostFlowAcceptance
            if let flow { actualFlow = flow } else { actualFlow = try await musicvideoStart(output: output) }
            let flow = actualFlow
            startup = flow
            original = .init(document: flow.document, packageURL: flow.projectURL, dataRoot: flow.dataRoot,
                executor: generation.executor(editor: flow.editor))
        }
        let editor = original.editor
        generation.configure(editor: editor)
        let context = ProductionPlanningAcceptanceFixture.Context(document: original.document, packageURL: original.packageURL,
            dataRoot: original.dataRoot, executor: generation.executor(editor: editor))
        if !NSDocumentController.shared.documents.contains(where: { $0 === context.document }) {
            NSDocumentController.shared.addDocument(context.document)
        }
        if context.document.windowControllers.isEmpty { context.document.makeWindowControllers() }
        guard let window = context.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The V2 acceptance has no actual document window.")
        }
        window.setContentSize(AppTheme.Window.projectMin)
        window.appearance = NSAppearance(named: .darkAqua)
        context.document.showWindows(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "owner-v2-" + kind.rawValue)
        var documentOpen = true
        defer { if documentOpen { context.document.close() } }
        do {
            await editor.refreshEngineState()
            let viewport = try actualViewport(window)
            let expectedPhases = ["project_init"] + (kind == .musicvideo ? ["analysis"] : [])
                + ["brief", "production_design", "treatment", "script", "storyboard", "shot_planning", "bible",
                   "shotlist", "sanity", "frames", "render_review", "render"]
            guard editor.projectState?.phases.map(\.phase) == expectedPhases else {
                throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
            }
            if kind == .musicvideo {
                try await seedMusicvideoScript(context: context, driver: driver, directorStyle: "director-wes-anderson-symmetry-deadpan",
                    storyVariants: true)
            } else { let priorCoreTurns = coreRuntime.phases.count
                guard editor.agentService.send(text: "Acceptance transport: retain the current Core phase context.", mentions: [], hidden: true) else {
                    throw GateBlocked("The real Core recording runtime could not start its document session.")
                }
                try await driver.wait("recording Core context ready") {
                    !editor.agentService.isStreaming && coreRuntime.phases.count > priorCoreTurns && coreRuntime.phases.last == "script" && editor.agentService.currentSessionId != nil
                }
            }
            try await driver.click("editor.workspace.production", in: window, enabled: false)
            try await driver.wait("production owner workspace") { editor.workspaceFocus == .production }
            if flow != nil {
                try driver.record("private production workspace", fields: ["projectKey": editor.projectId ?? "",
                    "window": window.windowNumber, "workspace": editor.workspaceFocus.rawValue])
            }
            let privateBinding = try await preservedSong(context: context, expectedSHA256: privateSongSHA256)
            let source: URL
            if mixed {
                let fixture = ["corefilmreview", "performance", "filmreview"].contains(ProcessInfo.processInfo.environment["NGV_FILE_DIALOG_TEST_CASE"] ?? "")
                    ? output.appendingPathComponent("Moving shapes with tone.mov") : nil
                source = try await ProductionPlanningAcceptanceFixture.makeSourceVideo(durationSeconds: 8, destination: fixture)
            }
            else {
                let root = context.dataRoot
                let seconds = try await Task.detached {
                    let range = try PlanningWriterIO.read(PlaybackRangeV1.self, at: PlaybackRangeV1.currentPath, dataRoot: root)
                    return range.timebase.seconds(for: range.audioDurationTicks)
                }.value
                guard seconds.isFinite, seconds > 0, seconds * 30 < Double(Int.max) else { throw GateBlocked("The private source song has an invalid full duration.") }
                source = output.appendingPathComponent("private-song-moving-source.mov")
                try await FullflowAcceptanceFixture.writeVideo(to: source, duration: seconds, fps: 30, warm: true)
            }
            _ = try await ProductionV2PlanningAcceptance.run(context: context, sourceVideo: source, driver: driver, generatedFirstShot: mixed, sketchGeneration: mixed ? generation : nil)
            let additionalAudio = kind == .musicvideo ? try await ProductionV2AudioAcceptance.insert(context: context, driver: driver) : nil
            try await ProductionV2PreRenderAcceptance.references(context: context, driver: driver, additionalAudioPath: additionalAudio?.path,
                requiresNativeLook: mixed, typedBibleGeneration: mixed ? generation : nil)
            if mixed { try await ProductionV2PlanningAcceptance.sketchPass(context: context, generation: generation, driver: driver) }
            let generated: PipelineProductionPlanWriter.ShotProposal?
            if mixed { generated = try await generation.proposal(context: context, timingAudio: performanceAlignment) } else { generated = nil }
            var music: MusicvideoProductionPlanDraftV1?
            if let additionalAudio {
                let base = try await ProductionPlanningAcceptanceFixture.musicvideoPlan(in: context)
                music = try await ProductionV2AudioAcceptance.bind(additionalAudio, in: base, context: context)
            } else { music = nil }
            if performanceAlignment {
                guard let base = music else { throw GateBlocked("The performance scenario has no actual Music Video plan.") }
                music = try await ProductionPerformanceAlignmentAcceptance.bind(base, context: context)
            }
            _ = try await ProductionPlanningAcceptanceFixture.promoteImported(in: context, generatedShots: generated.map { [$0] } ?? [], musicvideoPlan: music)
            if kind == .core && mixed {
                try await ProductionTechnicalOwnerAcceptance.run(context: context, driver: driver)
            }
            try await ProductionV2PreRenderAcceptance.review(context: context, driver: driver)
            var selectedTakeID: String?, selectedRangeID: String?
            if mixed {
                let takeID = try await generation.render(context: context, sourceVideo: source, driver: driver, timingAudio: performanceAlignment)
                let range = try await ProductionV2TakeAcceptance.run(takeID: takeID, context: context, driver: driver, requiresImageInspection: true)
                selectedTakeID = takeID; selectedRangeID = range.id
            } else {
                try await ProductionPlanningAcceptanceFixture.run("next_render_shot", args: ["phase": "final"], in: context)
            }
            let performance: [String: Any]?
            if performanceAlignment {
                guard let selectedTakeID, let selectedRangeID else { throw GateBlocked("The performance scenario has no natively selected take and range.") }
                performance = try await ProductionPerformanceAlignmentAcceptance.run(context: context,
                    takeID: selectedTakeID, rangeID: selectedRangeID, driver: driver)
            } else { performance = nil }
            let delivery = try await ProductionV2FilmAcceptance.run(context: context, driver: driver, output: output,
                additionalAudio: additionalAudio, requiresReviewedTake: mixed, retainPictureTransform: kind == .musicvideo)
            let cover = kind == .musicvideo
                ? try await ProductionV2CoverAcceptance.run(context: context, generation: generation, driver: driver, output: output) : nil
            let before = try await canonicalEvidence(context: context)
            if mixed { try await ProductionBibleEntityAcceptance.captureBeforeSave(editor: context.editor, output: output) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                context.document.save(to: context.packageURL, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            context.document.close()
            documentOpen = false
            let reopenedRuntime = ProductionV2RecordingRuntime()
            let reopenedService: AgentService
            if kind == .core { reopenedService = reopenedRuntime.service() }
            else {
                let runtime = MusicvideoHostFlowAcceptance.RecordingRuntime(backend: .claudeCode)
                reopenedService = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
                    runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil })
            }
            let reopened = try await VideoProject.load(from: context.packageURL, agentService: reopenedService)
            var reopenedClosed = false
            defer { if !reopenedClosed { reopened.close() } }
            // Loading reads the package only; the editor session adopts its working copy.
            generation.configure(editor: reopened.editorViewModel)
            NSDocumentController.shared.addDocument(reopened); reopened.makeWindowControllers()
            await reopened.generationRestorationTask?.value
            guard let home = reopened.editorViewModel.workingRoot, let root = DataRootResolver.dataRoot(of: home) else {
                throw GateBlocked("The completed film could not reopen its working copy.")
            }
            let restored = ProductionPlanningAcceptanceFixture.Context(document: reopened, packageURL: context.packageURL,
                dataRoot: root, executor: generation.executor(editor: reopened.editorViewModel))
            await reopened.editorViewModel.refreshEngineState()
            let after = try await canonicalEvidence(context: restored)
            guard try await preservedSong(context: restored, expectedSHA256: privateSongSHA256) == privateBinding else {
                throw GateBlocked("The private song, analysis or playback range changed during the complete owner workflow.")
            }
            guard before == after else { throw GateBlocked("Save and reopen changed the canonical planning, selection, film review or delivery evidence.") }
            if let cover {
                try await ProductionCoverOwnerEvidence.requireReopened(cover, editor: reopened.editorViewModel, output: output)
            }
            if mixed { try await ProductionBibleEntityAcceptance.requireReopened(editor: reopened.editorViewModel, output: output) }
            if let generated {
                let selected = try await Task.detached { try PipelineProductionRenderWriter.requireSelected(shotID: generated.execution.id, dataRoot: root) }.value
                guard selected.selection.takeID == selectedTakeID, selected.selection.nativeRange?.id == selectedRangeID else {
                    throw GateBlocked("The reopened film lost its actual native take-range selection.")
                }
            }
            if performanceAlignment {
                try await Task.detached {
                    let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
                    for shot in projection.shots {
                        let references = try PipelineProductionPerformanceAlignment.requireCurrent(shotID: shot.id, projection: projection, dataRoot: root)
                        guard !references.isEmpty else { throw GateBlocked("The reopened performance shot lost its real native alignment receipt.") }
                    }
                }.value
            }
            let timeline = reopened.editorViewModel.timeline, resolver = reopened.editorViewModel.mediaResolver.snapshot()
            _ = try await Task.detached { try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: root, timeline: timeline, resolver: resolver) }.value
            guard reopened.editorViewModel.projectState?.isComplete == true,
                  reopened.editorViewModel.projectState?.phases.map(\.phase) == expectedPhases,
                  reopened.editorViewModel.projectState?.phases.allSatisfy(\.approved) == true else {
                throw GateBlocked("The saved film has not completed every actual V2 phase.")
            }
            let reopenedEvidence: [String: Any] = ["canonicalSHA256": after,
                "approvedPhases": reopened.editorViewModel.projectState?.phases.filter(\.approved).map(\.phase) ?? [],
                "complete": reopened.editorViewModel.projectState?.isComplete ?? false]
            var objectContext: [[String: Any]] = []
            if mixed {
                reopened.close(); reopenedClosed = true
                guard let objectScale = viewport["textScale"] else { throw GateBlocked("The actual owner text scale is unavailable.") }
                objectContext = try await ProductionObjectContextAcceptance.run(savedProject: context.packageURL,
                    output: output.appendingPathComponent("object-context"), scale: objectScale)
            }
            let nativeGates = driver.interactions.compactMap { row -> [String: Any]? in
                guard row["kind"] as? String == "verified-state",
                      (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
                return row["evidence"] as? [String: Any]
            }
            let coreStartup: [String: Any]?
            if kind == .core {
                coreStartup = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("core-enrollment-result.json"))) as? [String: Any]
            } else { coreStartup = nil }
            let coreGates = (coreStartup?["interactions"] as? [[String: Any]] ?? []).compactMap { row -> [String: Any]? in
                guard row["kind"] as? String == "verified-state",
                      (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
                return row["evidence"] as? [String: Any]
            }
            let startupGates = try startup?.gateApprovals.map { gate -> [String: Any] in
                guard var row = try ProductionPlanningAcceptanceFixture.object(gate) as? [String: Any] else {
                    throw GateBlocked("Startup gate evidence is not an object.")
                }
                row["screenshots"] = gate.screenshots.map { (mixed ? "startup/" : "") + $0 }
                return row
            } ?? []
            var result: [String: Any] = ["workflow": kind.rawValue, "phases": expectedPhases,
                "nativeGateApprovals": startupGates + coreGates + nativeGates,
                "viewport": viewport, "executionFixture": mixed ? "mixed_generated_imported" : "private_song_imported",
                "privateSongBinding": privateBinding, "reopened": reopenedEvidence, "canonicalSHA256": before,
                "delivery": delivery, "cover": cover as Any? ?? NSNull(), "nativeEvidence": driver.result(),
                "performanceAlignment": performance as Any? ?? NSNull(), "objectContext": objectContext,
                "patternEvidenceDirectory": kind == .musicvideo && mixed ? "patterns" as Any : NSNull(),
                "coreStartup": kind == .core ? "core-enrollment-result.json" as Any : NSNull(),
                "startup": try startup.map { try ProductionPlanningAcceptanceFixture.object($0.report()) } ?? NSNull()]
            if privateSongSHA256 != nil {
                let retained = output.appendingPathComponent("approved-project.ngv", isDirectory: true)
                try FileManager.default.copyItem(at: context.packageURL, to: retained)
                guard let root = DataRootResolver.dataRoot(of: retained) else {
                    throw GateBlocked("The retained private project has no canonical data root.")
                }
                for (path, sha256) in before {
                    guard try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: root)) == sha256 else {
                        throw GateBlocked("The retained private project differs from the reopened film.")
                    }
                }
                result["retainedProject"] = "approved-project.ngv"
            }
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("owner-v2-result.json"), options: .atomic)
            return result
        } catch {
            driver.failure(error)
            throw error
        }
    }

    static func actualViewport(_ window: NSWindow) throws -> [String: Double] {
        guard let view = window.contentView else { throw GateBlocked("The owner window has no visible content.") }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        let scale = AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey))
        guard abs(bounds.width - AppTheme.Window.projectMin.width) < 0.5,
              abs(bounds.height - AppTheme.Window.projectMin.height) < 0.5,
              [AppTheme.Typography.standardScale, AppTheme.Typography.largeScale, AppTheme.Typography.largestScale].contains(scale) else {
            throw GateBlocked("The actual owner window is not at its minimum size and requested supported text scale.")
        }
        return ["width": bounds.width, "height": bounds.height, "textScale": scale]
    }

    private static func preservedSong(context: ProductionPlanningAcceptanceFixture.Context, expectedSHA256: String?) async throws -> [String: String] {
        guard let expectedSHA256 else { return [:] }
        let root = context.dataRoot
        return try await Task.detached {
            let songs = AudioProjectLayout.songFiles(dataRoot: root)
            guard songs.count == 1, let song = songs.first,
                  try FileDigest.sha256(of: song) == expectedSHA256,
                  let analysis = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: root) else {
                throw GateBlocked("The complete private owner path lost its exact analyzed source song.")
            }
            return ["songSHA256": expectedSHA256, "analysisSHA256": try FileDigest.sha256(of: analysis),
                "playbackRangeSHA256": try FileDigest.sha256(of: root.appendingPathComponent(PlaybackRangeV1.currentPath))]
        }.value
    }

    private static func musicvideoStart(output: URL) async throws -> MusicvideoHostFlowAcceptance {
        guard let binding = PluginLoader.liveBinding(id: "musicvideo"), HostWorkflowKey.isCurrentMusicvideoV2(version: binding.version),
              binding.projectSchema == HostWorkflowKey.musicvideoV2Schema else { throw GateBlocked("Load the exact actual Music Video V2 pack for its owner acceptance.") }
        let song = output.appendingPathComponent("owner-song.wav")
        try writeSong(to: song, duration: 8)
        let flow = try await MusicvideoHostFlowAcceptance.start(track: song, lyrics: nil, binding: binding,
            evidenceURL: output.appendingPathComponent("startup"), nativeCreation: true, startResolution: .hd720)
        try await flow.runAnalysis { $0.registerAudioDecoder(AVFoundationAudioDecoder()) }
        try await PackSurfaceStatRowAcceptance.run(editor: flow.editor,
            projectWindow: flow.document.windowControllers.first?.window, output: output.appendingPathComponent("stat-row"))
        guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: flow.dataRoot),
              let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let sections = object["sections"] as? [[String: Any]], !sections.isEmpty else { throw GateBlocked("The actual song analysis contains no measured sections.") }
        try await flow.finishPlanningIntake(sectionLabels: sections.indices.map { "section\($0 + 1)" },
            finalResolution: .res720p, conceptType: .abstract, reconfirmRangeAfterReanalysis: true, beforeBriefApproval: { editor in
                _ = try await PatternRecommendationsAcceptance.run(editor: editor, directory: output.appendingPathComponent("patterns"))
            })
        return flow
    }

    static func seedMusicvideoScript(context: ProductionPlanningAcceptanceFixture.Context,
                                            driver: ProductionVisualSourcesDriver, directorStyle: String? = nil,
                                            storyVariants: Bool = false) async throws {
        let root = context.dataRoot
        let path = "production_design/refs/lighting.png"
        _ = try ProjectLocalFile.ensureDirectory("production_design/refs", dataRoot: root)
        try FullflowAcceptanceFixture.writeReference(to: root.appendingPathComponent(path))
        var design: [String: Any] = ["visual_medium": "live_action_realistic", "visual_medium_notes": "",
            "refs": [["path": path, "note": "Hard side light and a pale neutral background."]],
            "color_script": [], "lighting_anchor": ""]
        // The delivered film is reviewed against the chosen style's criteria before export.
        if let directorStyle { design["style_selection"] = ["directorID": directorStyle, "signatureDimensions": [], "overrides": []] }
        try await ProductionPlanningAcceptanceFixture.run("write_production_design", args: design, in: context)
        try await ProductionV2PlanningAcceptance.approve("production_design", artifact: PipelineLayout.productionDesignFile,
            next: "treatment", context: context, driver: driver)
        if storyVariants { try await TreatmentVariantAcceptance.run(context: context, driver: driver) }
        try await ProductionPlanningAcceptanceFixture.writeTreatment(in: context)
        try await ProductionV2PlanningAcceptance.approve("treatment", artifact: PipelineLayout.treatmentCurrentFile,
            next: "script", context: context, driver: driver)
        try await ProductionPlanningAcceptanceFixture.writeScript(in: context)
    }

    private static func canonicalEvidence(context: ProductionPlanningAcceptanceFixture.Context) async throws -> [String: String] {
        let root = context.dataRoot
        return try await Task.detached {
            let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
            let board = try PlanningWriterIO.storyboard(dataRoot: root)
            let paths = [ScriptV1.currentPath, StoryboardV2.currentPath, StoryboardTimingV1.currentPath,
                ShotPlanningDraftV1.currentPath, ProductionPlanProjectionV1.versionPath(projection.header.revision),
                RenderReviewV1.currentPath, ProductionPlanAssemblyProofV1.relativePath, ProductionSequenceReviewV2.relativePath,
                PipelineLayout.gatesFile, TimelineStyleReview.relativePath] + board.timing.shots.flatMap { $0.moments.compactMap(\.asset).flatMap { [$0.image.path, $0.proof.path] } }
            return try Dictionary(uniqueKeysWithValues: Set(paths).map { ($0, try FileDigest.sha256(of: ProjectLocalFile.resolve($0, dataRoot: root))) })
        }.value
    }

    private static func writeSong(to url: URL, duration: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(duration * 48_000)),
              let samples = buffer.floatChannelData?[0] else { throw GateBlocked("The synthetic source song could not be allocated.") }
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let t = Double(index) / 48_000, sweep = t * t / duration
            let carrier = 0.65 * sin(2 * .pi * (173 * t + 71 * sweep)) + 0.25 * sin(2 * .pi * (421 * t + 137 * sweep))
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let click = beat < 0.04 ? 0.6 * exp(-40 * beat) * sin(2 * .pi * 1000 * beat) : 0
            samples[index] = Float((carrier * 0.02 + click) * min(1, min(t, duration - t) / 0.01))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
