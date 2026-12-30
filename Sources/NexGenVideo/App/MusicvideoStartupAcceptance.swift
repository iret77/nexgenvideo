import AppKit
import Foundation
import NexGenEngine

/// The Music Video startup from Track to Script through the tool calls the agent makes, without a window.
/// The test target supplies a seeded analysis and its linked pack; the app runs the installed pack's analysis.
@MainActor
enum MusicvideoStartupAcceptance {
    typealias Context = ProductionPlanningAcceptanceFixture.Context

    enum Analysis {
        /// Writes the track and a measured analysis into the new project's data root before it opens.
        case seeded(@MainActor (URL) throws -> Void)
        /// Writes a synthetic track and runs the pack's analysis phase after Project Init.
        case measured(seconds: Double, configure: ToolExecutor.AudioAnalysisConfiguration)

        /// The installed pack's analysis with the app's audio decoder, as the native Fullflow drives it.
        static var native: Analysis {
            .measured(seconds: 12, configure: { $0.registerAudioDecoder(AVFoundationAudioDecoder()) })
        }
    }

    static let projectName = "demo"
    /// How long the pack's own analysis of the last measured startup took.
    private(set) static var measuredAnalysisSeconds: Double?

    /// Binds the pack this app process loaded to a new project and starts its workflow.
    static func activateLoadedPack(at projectURL: URL) throws {
        guard let binding = PluginLoader.liveBinding(id: "musicvideo") else {
            throw GateBlocked("The Music Video startup requires the loaded Music Video pack.")
        }
        try ProjectPluginSettings.setActivePlugin(binding, projectURL: projectURL)
        guard let root = DataRootResolver.dataRoot(of: projectURL),
              let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: binding,
                                                                      expectedProductionContract: nil) else {
            throw GateBlocked("The loaded Music Video pack resolves no workflow for the new project.")
        }
        try PhaseContractRuntime.initializeWorkflowState(dataRoot: root, workflow: workflow)
    }

    static func makeScript(
        analysis: Analysis = .native,
        activate: @MainActor (URL) throws -> Void = { try MusicvideoStartupAcceptance.activateLoadedPack(at: $0) },
        finalResolution: VideoResolution = .res1080p,
        stopBeforeBrief: Bool = false,
        beforeDesignWrite: (@MainActor (Context) async throws -> Void)? = nil,
        lightingAnchor: (@MainActor (Context) async throws -> String)? = nil,
        makeExecutor: (EditorViewModel) -> ToolExecutor = { ToolExecutor(editor: $0) },
        presentation: ProductionPlanningAcceptanceFixture.Presentation = .editorSession,
        beforeTreatmentApproval: (@MainActor (Context) async throws -> Void)? = nil,
        directorStyle: String? = nil,
        agentService: AgentService? = nil
    ) async throws -> Context {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("Current musicvideo \(UUID().uuidString).ngv")
        let root = try ProjectScaffold.initProject(home: home, name: projectName, mode: .section,
            extraDirs: ["audio", "lyrics", "analysis"])
        try JSONEncoder().encode(Timeline()).write(to: home.appendingPathComponent(Project.timelineFilename))
        try JSONEncoder().encode(MediaManifest()).write(to: home.appendingPathComponent(Project.manifestFilename))
        try JSONEncoder().encode(GenerationLog()).write(to: home.appendingPathComponent(Project.generationLogFilename))
        _ = try ProjectIdentity.uuid(for: home)
        try activate(home)
        switch analysis {
        case .seeded(let seed):
            try seed(root)
        case .measured:
            // The track is attached to the open project below, as the native Track intake does.
            // The synthetic track has no words: the optional Lyrics step is skipped, as Continue does natively.
            guard let lyrics = try hardSteps().steps(for: "project_init").first(where: { $0.kind == .lyrics }) else {
                throw GateBlocked("The Music Video pack has no Lyrics step before Project Init.")
            }
            _ = try IntakeLedger.recordDecline(lyrics, dataRoot: root)
        }
        let document = try await VideoProject.load(from: home, agentService: agentService)
        var ready = false
        defer { if !ready { document.close() } }
        _ = NSApplication.shared
        if presentation == .nativeWindow { document.makeWindowControllers() }
        else { document.prepareEditorSession(presentation: .editorSession) }
        await document.generationRestorationTask?.value
        let editor = document.editorViewModel
        guard let working = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            throw GateBlocked("The Music Video startup did not open its working copy.")
        }
        let context = Context(document: document, packageURL: home, dataRoot: working,
            executor: makeExecutor(editor), presentation: presentation)
        if case .measured(let seconds, _) = analysis {
            // The song becomes the project's anchored song through the call the native Track intake makes.
            let track = FileManager.default.temporaryDirectory.appendingPathComponent("Track \(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: track, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: track) }
            let song = track.appendingPathComponent("song.wav")
            try FullflowAcceptanceFixture.writeTone(to: song, duration: seconds)
            _ = try await editor.attachProjectSong(from: song, dataRoot: working, replace: true, originalFilename: "song.wav",
                declaration: .init(packName: editor.declaredPluginName, binding: editor.declaredPluginBinding,
                    productionContract: editor.declaredProductionContract))
        }
        try await ProductionPlanningAcceptanceFixture.approve("project_init", in: context)
        if case .measured(_, let configure) = analysis {
            try await measure(in: context, configure: configure)
        }
        let labels = try sectionLabels(dataRoot: working)
        try await ProductionPlanningAcceptanceFixture.run("write_analysis_interpretation", args: [
            "tempo_multiplier": 1.0, "section_labels": labels,
            "anomalies": [], "overall_character": labels.count > 1
                ? "A measured opening followed by a verse." : "A single measured section.",
        ], in: context)
        try await ProductionPlanningAcceptanceFixture.approve("analysis", in: context)
        try PipelineStorySourceWriter.confirmGreenfield(editor: editor)
        for step in try hardSteps().steps(for: "brief") where step.kind != .script {
            _ = try IntakeLedger.recordDecline(step, dataRoot: working)
        }
        editor.agentService.abandonDialog()
        editor.pipelineAgentHarness.reset()
        await editor.refreshEngineState()
        if stopBeforeBrief { ready = true; return context }
        try await ProductionPlanningAcceptanceFixture.run("record_affect", args: [
            "detected": [["tag": "meditative", "weight": 1.0]], "basis": "inferred",
            "rationale": "Deterministic test interpretation of the measured track.",
        ], in: context)
        // The project resolution is the Brief's only source: set it the way Project Settings does, then let the
        // host bind final_resolution.
        let preset: QualityPreset = finalResolution == .res720p ? .hd720 : .fullHD
        let size = preset.resolution(currentWidth: editor.timeline.width, currentHeight: editor.timeline.height)
        editor.applyTimelineSettings(fps: editor.timeline.fps, width: size.width, height: size.height)
        try await ProductionPlanningAcceptanceFixture.run("write_brief", args: [
            "mission": "single_release", "target_platform": "YouTube", "aspect_ratio": "16:9",
            "project_mode": "section", "concept_type": "abstract", "visual_medium": "live_action_realistic",
            "figures": "none", "lyrics_integration": "metaphorical",
        ], in: context)
        try await ProductionPlanningAcceptanceFixture.approve("brief", in: context)
        let reference = "production_design/refs/lighting.png"
        _ = try ProjectLocalFile.ensureDirectory("production_design/refs", dataRoot: working)
        try FullflowAcceptanceFixture.writeReference(to: working.appendingPathComponent(reference))
        try await beforeDesignWrite?(context)
        let anchor = try await lightingAnchor?(context) ?? ""
        var design: [String: Any] = [
            "visual_medium": "live_action_realistic", "visual_medium_notes": "",
            "refs": [["path": reference, "note": "A quiet, clearly lit composition."]],
            "color_script": [], "lighting_anchor": anchor,
        ]
        // The delivered film is reviewed against the chosen style's criteria before export.
        if let directorStyle { design["style_selection"] = ["directorID": directorStyle, "signatureDimensions": [], "overrides": []] }
        try await ProductionPlanningAcceptanceFixture.run("write_production_design", args: design, in: context)
        try await ProductionPlanningAcceptanceFixture.approve("production_design", in: context)
        try await ProductionPlanningAcceptanceFixture.writeTreatment(in: context)
        // Treatment cannot be approved before the agent recorded the prompt technique.
        try await OwnerFlowData.recordPromptTechnique(in: context)
        try await beforeTreatmentApproval?(context)
        try await ProductionPlanningAcceptanceFixture.approve("treatment", in: context)
        try await ProductionPlanningAcceptanceFixture.writeScript(in: context)
        ready = true
        return context
    }

    private static func hardSteps() throws -> HardStepManifest {
        guard let pack = PackCatalog.pack(named: "musicvideo"), let manifest = HardStepManifest.load(pack: pack) else {
            throw GateBlocked("The Music Video pack has no hard-step manifest.")
        }
        return manifest
    }

    /// Runs the pack's analysis phase through the host phase coordinator, as the native analysis action does.
    private static func measure(in context: Context, configure: @escaping ToolExecutor.AudioAnalysisConfiguration) async throws {
        let executor = ToolExecutor(editor: context.editor, configureAudioAnalysis: configure)
        measuredAnalysisSeconds = nil
        let begin = ContinuousClock.now
        let result = await executor.execute(name: "run_phase", args: ["phase": "analysis", "project_dir": context.dataRoot.path])
        let text = result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        guard !result.isError, context.editor.pipelinePhaseExecution.snapshot?.status == .completed else {
            throw GateBlocked("The Music Video analysis phase did not complete: \(text)")
        }
        guard let requirement = PackCatalog.registry(activePack: context.editor.declaredPluginName)
            .artifactWriteRequirements["analysis"] else {
            throw GateBlocked("The loaded pack has no measured-analysis write requirement.")
        }
        try requirement(context.dataRoot)
        measuredAnalysisSeconds = (ContinuousClock.now - begin) / .seconds(1)
        await context.editor.refreshEngineState()
    }

    /// One supplied label per measured section: intro first, verses after it.
    static func sectionLabels(dataRoot: URL) throws -> [[String: Any]] {
        guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot),
              let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let sections = object["sections"] as? [[String: Any]], !sections.isEmpty else {
            throw GateBlocked("The Music Video analysis has no measured sections.")
        }
        return try sections.enumerated().map { position, section in
            guard let index = section["index"] as? NSNumber else { throw GateBlocked("A measured section has no index.") }
            return ["index": index.intValue, "label": position == 0 ? "intro" : "verse", "confidence": 1.0]
        }
    }
}
