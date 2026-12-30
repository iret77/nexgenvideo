import AppKit
import AVFoundation
import NexGenEngine

@MainActor
enum ProductionV2OwnerAcceptance {
    /// The private-song owner film: continues the actual private Music Video document through every V2 phase with
    /// imported footage, then saves and reopens it. The synthetic owner flows run as sections in `ProductionV2SectionAcceptance`.
    static func run(output: URL, continuing flow: MusicvideoHostFlowAcceptance, privateSongSHA256: String) async throws -> [String: Any] {
        guard MusicvideoHostFlowAcceptance.isRequested else { throw GateBlocked("The owner driver requires explicit native acceptance.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard privateSongSHA256.count == 64 else {
            throw GateBlocked("Continue the actual private Music Video document with its verified original song digest.")
        }
        let generation = try ProductionV2GenerationAcceptance()
        defer { generation.close() }
        let started = startupContext(flow, generation: generation)
        if !NSDocumentController.shared.documents.contains(where: { $0 === started.document }) {
            NSDocumentController.shared.addDocument(started.document)
        }
        if started.document.windowControllers.isEmpty { started.document.makeWindowControllers() }
        guard let startWindow = started.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The V2 acceptance has no actual document window.")
        }
        startWindow.setContentSize(AppTheme.Window.projectMin)
        startWindow.appearance = NSAppearance(named: .darkAqua)
        started.document.showWindows(); startWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let driver = ProductionVisualSourcesDriver(window: startWindow, output: output, name: "owner-v2-musicvideo")
        var documentOpen = true
        defer { if documentOpen { flow.document.close() } }
        do {
            await started.editor.refreshEngineState()
            let viewport = try actualViewport(startWindow)
            let expectedPhases = ProductionV2SectionAcceptance.expectedPhases(.musicvideo)
            guard started.editor.projectState?.phases.map(\.phase) == expectedPhases else {
                throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
            }
            let context = try await seedMusicvideoScript(context: started, driver: driver, directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle,
                reopeningAtVariants: { try await reopen(flow, generation: generation, driver: driver) })
            let editor = context.editor, window = driver.window
            try await driver.click("editor.workspace.production", in: window, enabled: false)
            try await driver.wait("production owner workspace") { editor.workspaceFocus == .production }
            try driver.record("private production workspace", fields: ["projectKey": editor.projectId ?? "",
                "window": window.windowNumber, "workspace": editor.workspaceFocus.rawValue])
            let privateBinding = try await preservedSong(context: context, expectedSHA256: privateSongSHA256)
            let root = context.dataRoot
            let seconds = try await Task.detached {
                let range = try PlanningWriterIO.read(PlaybackRangeV1.self, at: PlaybackRangeV1.currentPath, dataRoot: root)
                return range.timebase.seconds(for: range.audioDurationTicks)
            }.value
            guard seconds.isFinite, seconds > 0, seconds * 30 < Double(Int.max) else { throw GateBlocked("The private source song has an invalid full duration.") }
            let source = output.appendingPathComponent("private-song-moving-source.mov")
            try await FullflowAcceptanceFixture.writeVideo(to: source, duration: seconds, fps: 30, warm: true)
            _ = try await ProductionV2PlanningAcceptance.run(context: context, sourceVideo: source, driver: driver, generatedFirstShot: false,
                sketchGeneration: nil, continuity: { OwnerFlowData.continuity($0, variant: .musicvideo) })
            let additionalAudio = try await ProductionV2AudioAcceptance.insert(context: context, driver: driver)
            try await ProductionV2PreRenderAcceptance.references(context: context, driver: driver, additionalAudioPath: additionalAudio.path,
                requiresNativeLook: false, typedBibleGeneration: nil)
            try await OwnerFlowData.writeShotList(in: context, variant: .musicvideo, generatedShot: nil, additionalAudio: additionalAudio)
            try await ProductionV2PreRenderAcceptance.review(context: context, driver: driver)
            try await ProductionPlanningAcceptanceFixture.run("next_render_shot", args: ["phase": "final"], in: context)
            let delivery = try await ProductionV2FilmAcceptance.run(context: context, driver: driver, output: output,
                additionalAudio: additionalAudio, requiresReviewedTake: false, retainPictureTransform: true)
            let cover = try await ProductionV2CoverAcceptance.run(context: context, generation: generation, driver: driver, output: output)
            let before = try await canonicalEvidence(context: context)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                context.document.save(to: context.packageURL, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            context.document.close()
            documentOpen = false
            let runtime = MusicvideoHostFlowAcceptance.RecordingRuntime(backend: .claudeCode)
            let reopened = try await VideoProject.load(from: context.packageURL, agentService: AgentService(backend: .claudeCode,
                refreshBackendStatusOnInit: false, runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil }))
            defer { reopened.close() }
            // Loading reads the package only; the editor session adopts its working copy.
            generation.configure(editor: reopened.editorViewModel)
            NSDocumentController.shared.addDocument(reopened); reopened.makeWindowControllers()
            await reopened.generationRestorationTask?.value
            guard let home = reopened.editorViewModel.workingRoot, let restoredRoot = DataRootResolver.dataRoot(of: home) else {
                throw GateBlocked("The completed film could not reopen its working copy.")
            }
            let restored = ProductionPlanningAcceptanceFixture.Context(document: reopened, packageURL: context.packageURL,
                dataRoot: restoredRoot, executor: generation.executor(editor: reopened.editorViewModel))
            await reopened.editorViewModel.refreshEngineState()
            let after = try await canonicalEvidence(context: restored)
            guard try await preservedSong(context: restored, expectedSHA256: privateSongSHA256) == privateBinding else {
                throw GateBlocked("The private song, analysis or playback range changed during the complete owner workflow.")
            }
            guard before == after else { throw GateBlocked("Save and reopen changed the canonical planning, selection, film review or delivery evidence.") }
            try await ProductionCoverOwnerEvidence.requireReopened(cover, editor: reopened.editorViewModel, output: output)
            let timeline = reopened.editorViewModel.timeline, resolver = reopened.editorViewModel.mediaResolver.snapshot()
            _ = try await Task.detached { try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: restoredRoot, timeline: timeline, resolver: resolver) }.value
            guard reopened.editorViewModel.projectState?.isComplete == true,
                  reopened.editorViewModel.projectState?.phases.map(\.phase) == expectedPhases,
                  reopened.editorViewModel.projectState?.phases.allSatisfy(\.approved) == true else {
                throw GateBlocked("The saved film has not completed every actual V2 phase.")
            }
            let reopenedEvidence: [String: Any] = ["canonicalSHA256": after,
                "approvedPhases": reopened.editorViewModel.projectState?.phases.filter(\.approved).map(\.phase) ?? [],
                "complete": reopened.editorViewModel.projectState?.isComplete ?? false]
            let nativeGates = driver.interactions.compactMap { row -> [String: Any]? in
                guard row["kind"] as? String == "verified-state",
                      (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
                return row["evidence"] as? [String: Any]
            }
            let startupGates = try flow.gateApprovals.map { gate -> [String: Any] in
                guard var row = try ProductionPlanningAcceptanceFixture.object(gate) as? [String: Any] else {
                    throw GateBlocked("Startup gate evidence is not an object.")
                }
                row["screenshots"] = gate.screenshots
                return row
            }
            var result: [String: Any] = ["workflow": "musicvideo", "phases": expectedPhases,
                "nativeGateApprovals": startupGates + nativeGates,
                "viewport": viewport, "executionFixture": "private_song_imported",
                "privateSongBinding": privateBinding, "reopened": reopenedEvidence, "canonicalSHA256": before,
                "delivery": delivery, "cover": cover, "nativeEvidence": driver.result(),
                "startup": try ProductionPlanningAcceptanceFixture.object(flow.report())]
            let retained = output.appendingPathComponent("approved-project.ngv", isDirectory: true)
            try FileManager.default.copyItem(at: context.packageURL, to: retained)
            guard let retainedRoot = DataRootResolver.dataRoot(of: retained) else {
                throw GateBlocked("The retained private project has no canonical data root.")
            }
            for (path, sha256) in before {
                guard try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: retainedRoot)) == sha256 else {
                    throw GateBlocked("The retained private project differs from the reopened film.")
                }
            }
            result["retainedProject"] = "approved-project.ngv"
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

    private static func preservedSong(context: ProductionPlanningAcceptanceFixture.Context, expectedSHA256: String) async throws -> [String: String] {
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

    static func musicvideoStart(output: URL) async throws -> MusicvideoHostFlowAcceptance {
        guard let binding = PluginLoader.liveBinding(id: "musicvideo"),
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

    static func startupContext(_ flow: MusicvideoHostFlowAcceptance,
                               generation: ProductionV2GenerationAcceptance) -> ProductionPlanningAcceptanceFixture.Context {
        generation.configure(editor: flow.editor)
        return ProductionPlanningAcceptanceFixture.Context(document: flow.document, packageURL: flow.projectURL,
            dataRoot: flow.dataRoot, executor: generation.executor(editor: flow.editor))
    }

    static func reopen(_ flow: MusicvideoHostFlowAcceptance, generation: ProductionV2GenerationAcceptance,
                       driver: ProductionVisualSourcesDriver) async throws -> ProductionPlanningAcceptanceFixture.Context {
        try await flow.reopenProject()
        await flow.document.generationRestorationTask?.value
        let window = try MusicvideoNativeAcceptance.window(for: flow.editor)
        window.appearance = NSAppearance(named: .darkAqua)
        driver.follow(window)
        return startupContext(flow, generation: generation)
    }

    /// Returns the open project: with story variants it is closed and reopened on the way.
    @discardableResult
    static func seedMusicvideoScript(context started: ProductionPlanningAcceptanceFixture.Context,
                                     driver: ProductionVisualSourcesDriver, directorStyle: String? = nil,
                                     reopeningAtVariants: TreatmentVariantAcceptance.Reopening? = nil) async throws
        -> ProductionPlanningAcceptanceFixture.Context {
        let root = started.dataRoot
        let path = "production_design/refs/lighting.png"
        _ = try ProjectLocalFile.ensureDirectory("production_design/refs", dataRoot: root)
        try FullflowAcceptanceFixture.writeReference(to: root.appendingPathComponent(path))
        var design: [String: Any] = ["visual_medium": "live_action_realistic", "visual_medium_notes": "",
            "refs": [["path": path, "note": "Hard side light and a pale neutral background."]],
            "color_script": [], "lighting_anchor": ""]
        // The delivered film is reviewed against the chosen style's criteria before export.
        if let directorStyle { design["style_selection"] = ["directorID": directorStyle, "signatureDimensions": [], "overrides": []] }
        try await ProductionPlanningAcceptanceFixture.run("write_production_design", args: design, in: started)
        try await ProductionV2PlanningAcceptance.approve("production_design", artifact: PipelineLayout.productionDesignFile,
            next: "treatment", context: started, driver: driver)
        var context = started
        if let reopeningAtVariants {
            context = try await TreatmentVariantAcceptance.run(context: started, driver: driver, reopening: reopeningAtVariants)
        }
        try await ProductionPlanningAcceptanceFixture.writeTreatment(in: context)
        // The story variants record the prompt technique themselves; no video prompt compiles without it.
        if reopeningAtVariants == nil { try await OwnerFlowData.recordPromptTechnique(in: context) }
        try await ProductionV2PlanningAcceptance.approve("treatment", artifact: PipelineLayout.treatmentCurrentFile,
            next: "script", context: context, driver: driver)
        try await ProductionPlanningAcceptanceFixture.writeScript(in: context)
        return context
    }

    private static func canonicalEvidence(context: ProductionPlanningAcceptanceFixture.Context) async throws -> [String: String] {
        let root = context.dataRoot
        return try await Task.detached { try OwnerFlowData.canonicalEvidence(dataRoot: root) }.value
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
