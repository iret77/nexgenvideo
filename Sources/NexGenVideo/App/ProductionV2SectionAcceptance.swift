import AppKit
import NexGenEngine

/// The owner flows as independent sections. Each runs in its own process and project: the steps before it are
/// prepared without a click by `OwnerFlowData`, then the section drives only its own native part.
@MainActor
enum ProductionV2SectionAcceptance {
    enum Section: String, CaseIterable, Sendable {
        case startup, storyboard, shotplanning, audio, references, shotlist, prerender, take, alignment, film, cover, reopen

        /// The sections of each film as `workspace_ui_sections.py` lists them; `test_production_section_evidence.py` compares both.
        static let sections: [OwnerFlowData.Variant: [Section]] = [
            .core: [.startup, .storyboard, .shotplanning, .references, .shotlist, .prerender, .take, .film, .reopen],
            .mixed: [.startup, .storyboard, .shotplanning, .audio, .references, .shotlist, .prerender, .take, .film, .cover, .reopen],
            .performance: [.shotlist, .prerender, .take, .alignment, .film, .reopen],
        ]

        func applies(to variant: OwnerFlowData.Variant) -> Bool { Self.sections[variant]?.contains(self) == true }
    }

    /// The headless steps whose approved state a section starts from; Script is approved before them except for Storyboard,
    /// whose section revises and approves Script natively.
    static func preparedSteps(before section: Section, variant: OwnerFlowData.Variant) -> [OwnerFlowData.Step] {
        let added: [(Section, [OwnerFlowData.Step])] = [(.storyboard, []), (.shotplanning, [.storyboard]),
            (.audio, [.shotPlanning]), (.references, [.audio]), (.shotlist, [.references]), (.prerender, [.shotList]),
            (.take, [.sanity, .frames, .renderReview]), (.alignment, [.take]), (.film, [.alignment]),
            (.cover, [.render, .filmReview]), (.reopen, [])]
        var steps: [OwnerFlowData.Step] = []
        for (candidate, more) in added {
            steps += more.filter { $0.applies(to: variant) }
            if candidate == section { return steps }
        }
        return []
    }

    static var expectedCorePhases: [String] {
        ["project_init", "brief", "production_design", "treatment", "script", "storyboard", "shot_planning", "bible",
         "shotlist", "sanity", "frames", "render_review", "render"]
    }

    static func expectedPhases(_ variant: OwnerFlowData.Variant) -> [String] {
        variant.isMusicvideo ? ["project_init", "analysis"] + expectedCorePhases.dropFirst() : expectedCorePhases
    }

    /// The case a variant's sections belong to, as the native selection names it.
    static func caseName(_ variant: OwnerFlowData.Variant) -> String {
        switch variant {
        case .core: "corefilmreview"
        case .mixed: "filmreview"
        case .performance: "performance"
        case .musicvideo: "musicvideo"
        }
    }

    private struct Session {
        let context: ProductionPlanningAcceptanceFixture.Context
        let window: NSWindow
        let driver: ProductionVisualSourcesDriver
        let generation: ProductionV2GenerationAcceptance
        /// The phases the recording runtime received a turn for.
        let recordedPhases: @MainActor () -> [String]
        let source: URL
        let viewport: [String: Double]
        let state: OwnerFlowData.State
    }

    static func run(_ section: Section, variant: OwnerFlowData.Variant, output: URL) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested else { throw GateBlocked("Sections require explicit native acceptance.") }
        guard section.applies(to: variant) else {
            throw GateBlocked("The \(variant.rawValue) film has no \(section.rawValue) section.")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let phases = expectedPhases(variant)
        var result: [String: Any] = ["workflow": variant.isMusicvideo ? "musicvideo" : "core", "variant": variant.rawValue,
            "section": section.rawValue, "phases": phases]
        if section == .startup {
            result.merge(try await startup(variant: variant, output: output)) { _, new in new }
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("section-result.json"), options: .atomic)
            return result
        }
        let session = try await open(section, variant: variant, output: output)
        let context = session.context, driver = session.driver, state = session.state
        var documentOpen = true
        defer {
            session.generation.close()
            if documentOpen { context.document.close() }
        }
        do {
            switch section {
            case .startup: break
            case .storyboard:
                _ = try await ProductionV2PlanningAcceptance.runStoryboard(context: context, sourceVideo: session.source,
                    driver: driver, generatesFirstShotSketches: variant.generatesFirstShot, variant: variant)
            case .shotplanning:
                let root = context.dataRoot
                let visual = try await Task.detached { try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false) }.value
                _ = try await ProductionV2PlanningAcceptance.runShotPlanning(context: context, visual: visual, sourceVideo: session.source,
                    driver: driver, generatedFirstShot: variant.generatesFirstShot, continuity: { OwnerFlowData.continuity($0, variant: variant) })
            case .audio:
                let audio = try await ProductionV2AudioAcceptance.insert(context: context, driver: driver)
                result["additionalAudio"] = ["path": audio.path, "sha256": audio.sha256, "mediaID": audio.mediaID,
                    "trackID": audio.trackID, "clipID": audio.clip.id]
            case .references:
                try await ProductionV2PreRenderAcceptance.references(context: context, driver: driver,
                    additionalAudioPath: state.additionalAudio?.path, requiresNativeLook: variant.generatesFirstShot,
                    typedBibleGeneration: variant.generatesFirstShot ? session.generation : nil)
                if variant.generatesFirstShot {
                    // The inspected typed entities survive Save and reopen of this project.
                    try await ProductionBibleEntityAcceptance.captureBeforeSave(editor: context.editor, output: output)
                    documentOpen = false
                    let reopened = try await OwnerFlowData.saveAndReopen(context,
                        configure: { session.generation.configure(editor: $0) }, executor: { session.generation.executor(editor: $0) })
                    defer { reopened.document.close() }
                    try await ProductionBibleEntityAcceptance.requireReopened(editor: reopened.editor, output: output)
                }
            case .shotlist:
                if variant.generatesFirstShot {
                    try await ProductionV2PlanningAcceptance.sketchPass(context: context, generation: session.generation, driver: driver)
                }
                let generated = variant.generatesFirstShot
                    ? try await session.generation.proposal(context: context, timingAudio: variant.timingAudio) : nil
                try await OwnerFlowData.writeShotList(in: context, variant: variant, generatedShot: generated,
                    additionalAudio: state.additionalAudio)
                if variant == .core { try await ProductionTechnicalOwnerAcceptance.run(context: context, driver: driver) }
                try await ProductionV2PreRenderAcceptance.approveShotList(context: context, driver: driver)
            case .prerender:
                try await ProductionV2PreRenderAcceptance.preRender(context: context, driver: driver)
                try await archiveReview(context: context, output: output)
            case .take:
                let takeID = try await session.generation.render(context: context, sourceVideo: session.source, driver: driver,
                    timingAudio: variant.timingAudio)
                let range = try await ProductionV2TakeAcceptance.run(takeID: takeID, context: context, driver: driver,
                    requiresImageInspection: true)
                try await ProductionV2TakeAcceptance.inspectInWorkspace(takeID: takeID, context: context, driver: driver)
                result["takeID"] = takeID; result["rangeID"] = range.id
                try await archiveReview(context: context, output: output)
                try await archiveTake(takeID, context: context, output: output)
            case .alignment:
                guard let takeID = state.takeID, let rangeID = state.rangeID else {
                    throw GateBlocked("The performance alignment has no prepared take and range.")
                }
                guard let upload = state.timingAudio, let shotID = state.generatedShot?.execution.id else {
                    throw GateBlocked("The prepared performance take uploaded no timing phrase.")
                }
                // The take's upload is prepared without a click here; its native approval is the take section's.
                result["preparedTimingAudio"] = ["shotID": shotID, "audioSHA256": upload.sha256, "byteCount": upload.byteCount, "modeID": upload.modeID,
                    "semanticJobID": upload.semanticJobID]
                result["performanceAlignment"] = try await ProductionPerformanceAlignmentAcceptance.run(context: context,
                    takeID: takeID, rangeID: rangeID, driver: driver)
            case .film:
                // The effect prepared before the Bible, which the assembled film must keep with its range and level.
                if let audio = state.additionalAudio {
                    result["additionalAudio"] = ["path": audio.path, "sha256": audio.sha256, "mediaID": audio.mediaID,
                        "trackID": audio.trackID, "clipID": audio.clip.id]
                }
                result["delivery"] = try await ProductionV2FilmAcceptance.run(context: context, driver: driver, output: output,
                    additionalAudio: state.additionalAudio, requiresReviewedTake: variant.generatesFirstShot,
                    retainPictureTransform: variant.isMusicvideo)
            case .cover:
                // The optional cover starts from Export, where a delivered film offers it.
                try await driver.click("editor.workspace.export", in: driver.window, enabled: false)
                try await driver.wait("export workspace") { context.editor.workspaceFocus == .export }
                let cover = try await ProductionV2CoverAcceptance.run(context: context, generation: session.generation,
                    driver: driver, output: output)
                result["cover"] = cover
                // The kept covers survive Save and reopen of the completed film.
                documentOpen = false
                let reopened = try await OwnerFlowData.saveAndReopen(context,
                    configure: { session.generation.configure(editor: $0) }, executor: { session.generation.executor(editor: $0) })
                defer { reopened.document.close() }
                try await ProductionCoverOwnerEvidence.requireReopened(cover, editor: reopened.editor, output: output)
            case .reopen:
                documentOpen = false
                result.merge(try await reopen(session, variant: variant, output: output)) { _, new in new }
            }
        } catch {
            driver.failure(error)
            throw error
        }
        result["executionFixture"] = "mixed_generated_imported"
        result["viewport"] = session.viewport
        result["nativeEvidence"] = driver.result()
        result["nativeGateApprovals"] = driver.interactions.compactMap { row -> [String: Any]? in
            guard row["kind"] as? String == "verified-state", (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
            return row["evidence"] as? [String: Any]
        }
        if variant.isMusicvideo { result["preparedAnalysisSeconds"] = MusicvideoStartupAcceptance.measuredAnalysisSeconds }
        result["preparedSteps"] = preparedSteps(before: section, variant: variant).map(\.rawValue)
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("section-result.json"), options: .atomic)
        return result
    }

    /// The stored input review and the inputs it was made from, for the validator.
    private static func archiveReview(context: ProductionPlanningAcceptanceFixture.Context, output: URL) async throws {
        let root = context.dataRoot
        try await Task.detached {
            guard let review = try PipelineRenderReviewWriter.loadIfPresent(dataRoot: root) else { throw GateBlocked("The section stored no input review.") }
            let evidence = try ProjectLocalFile.requireHash(review.reviewEvidence.sha256, at: review.reviewEvidence.path, dataRoot: root)
            try Data(contentsOf: ProjectLocalFile.resolve(RenderReviewV1.currentPath, dataRoot: root))
                .write(to: output.appendingPathComponent("owner-v2-render-review.json"), options: .atomic)
            try Data(contentsOf: evidence).write(to: output.appendingPathComponent("owner-v2-render-review-evidence.json"), options: .atomic)
        }.value
    }

    /// The stored take record and the generation package it was submitted with.
    private static func archiveTake(_ takeID: String, context: ProductionPlanningAcceptanceFixture.Context, output: URL) async throws {
        let root = context.dataRoot
        guard let home = context.editor.workingRoot else { throw GateBlocked("The take project closed.") }
        try await Task.detached {
            let record = try PipelineProductionRenderWriter.requireRecord(takeID: takeID, dataRoot: root)
            let receipt = try GenerationOutputReceipt.load(assetID: record.generation.id, home: home)
            let package = try GenerationPackageV1.load(id: receipt.package.id, home: home)
            try PlanningWriterIO.json(record).write(to: output.appendingPathComponent("owner-v2-take.json"), options: .atomic)
            try PlanningWriterIO.json(package).write(to: output.appendingPathComponent("owner-v2-generation-package.json"), options: .atomic)
        }.value
    }

    /// The native startup up to Script: the Core enrollment, or the Music Video's new project, analysis, intake, patterns,
    /// Production Design and story variants.
    private static func startup(variant: OwnerFlowData.Variant, output: URL) async throws -> [String: Any] {
        guard variant.isMusicvideo else {
            let runtime = ProductionV2RecordingRuntime()
            let context = try await ProductionCoreStartupOwnerAcceptance.start(runtime: runtime, output: output)
            defer { context.document.close() }
            guard context.editor.projectState?.phases.map(\.phase) == expectedCorePhases else {
                throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
            }
            let startup = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("core-enrollment-result.json"))) as? [String: Any]
            return ["coreStartup": "core-enrollment-result.json",
                "nativeGateApprovals": (startup?["interactions"] as? [[String: Any]] ?? []).compactMap { row -> [String: Any]? in
                    guard row["kind"] as? String == "verified-state", (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
                    return row["evidence"] as? [String: Any]
                }]
        }
        let generation = try ProductionV2GenerationAcceptance()
        defer { generation.close() }
        let flow = try await ProductionV2OwnerAcceptance.musicvideoStart(output: output)
        defer { flow.document.close() }
        let editor = flow.editor
        generation.configure(editor: editor)
        let context = ProductionPlanningAcceptanceFixture.Context(document: flow.document, packageURL: flow.projectURL,
            dataRoot: flow.dataRoot, executor: generation.executor(editor: editor))
        guard let window = flow.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The Music Video startup has no actual document window.")
        }
        window.setContentSize(AppTheme.Window.projectMin)
        window.appearance = NSAppearance(named: .darkAqua)
        flow.document.showWindows(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "owner-v2-\(variant.rawValue)-startup")
        do {
            await editor.refreshEngineState()
            let viewport = try ProductionV2OwnerAcceptance.actualViewport(window)
            guard editor.projectState?.phases.map(\.phase) == expectedPhases(variant) else {
                throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
            }
            try await ProductionV2OwnerAcceptance.seedMusicvideoScript(context: context, driver: driver,
                directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle,
                reopeningAtVariants: { try await ProductionV2OwnerAcceptance.reopen(flow, generation: generation, driver: driver) })
            let startupGates = try flow.gateApprovals.map { gate -> [String: Any] in
                guard var row = try ProductionPlanningAcceptanceFixture.object(gate) as? [String: Any] else {
                    throw GateBlocked("Startup gate evidence is not an object.")
                }
                row["screenshots"] = gate.screenshots.map { "startup/" + $0 }
                return row
            }
            let nativeGates = driver.interactions.compactMap { row -> [String: Any]? in
                guard row["kind"] as? String == "verified-state", (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
                return row["evidence"] as? [String: Any]
            }
            return ["startup": try ProductionPlanningAcceptanceFixture.object(flow.report()), "patternEvidenceDirectory": "patterns",
                "nativeGateApprovals": startupGates + nativeGates, "nativeEvidence": driver.result(), "viewport": viewport]
        } catch {
            driver.failure(error)
            throw error
        }
    }

    /// A project prepared up to the section, shown in its own window with the recording runtime on its current phase.
    private static func open(_ section: Section, variant: OwnerFlowData.Variant, output: URL) async throws -> Session {
        let generation = try ProductionV2GenerationAcceptance()
        let original: ProductionPlanningAcceptanceFixture.Context
        let recordedPhases: @MainActor () -> [String]
        if variant.isMusicvideo {
            let runtime = MusicvideoHostFlowAcceptance.RecordingRuntime(backend: .claudeCode)
            recordedPhases = { runtime.phases }
            original = try await MusicvideoStartupAcceptance.makeScript(analysis: .native, finalResolution: .res720p,
                makeExecutor: { generation.executor(editor: $0) }, presentation: .nativeWindow,
                directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle,
                agentService: AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
                    runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil }))
            // The native Music Video approvals run through the runtime registered for this editor.
            MusicvideoNativeAcceptance.register(editor: original.editor, runtime: runtime)
        } else {
            let runtime = ProductionV2RecordingRuntime()
            recordedPhases = { runtime.phases }
            original = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: runtime.service(),
                presentation: .nativeWindow, directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle,
                finalResolution: .res720p)
        }
        let editor = original.editor
        generation.configure(editor: editor)
        let context = ProductionPlanningAcceptanceFixture.Context(document: original.document, packageURL: original.packageURL,
            dataRoot: original.dataRoot, executor: generation.executor(editor: editor))
        var ready = false
        defer { if !ready { generation.close(); context.document.close() } }
        // The supervised dialog test of a section opens this exact source movie.
        let dialogCase = ProcessInfo.processInfo.environment["NGV_FILE_DIALOG_TEST_CASE"]?.hasPrefix(caseName(variant) + ".") == true
        let source = try await ProductionPlanningAcceptanceFixture.makeSourceVideo(durationSeconds: 8,
            destination: dialogCase ? output.appendingPathComponent("Moving shapes with tone.mov") : nil)
        var state = OwnerFlowData.State(variant: variant, route: generation.route, sourceVideo: source, simulator: generation.simulator)
        state.sketchesGeneratedShotNatively = section == .shotlist
        if section != .storyboard { try await ProductionPlanningAcceptanceFixture.approve("script", in: context) }
        for step in preparedSteps(before: section, variant: variant) {
            do { try await OwnerFlowData.advance(step, state: &state, context: context) } catch {
                throw GateBlocked("Preparing \(section.rawValue) failed at \(step.rawValue): \(error.localizedDescription)")
            }
        }
        if !NSDocumentController.shared.documents.contains(where: { $0 === context.document }) {
            NSDocumentController.shared.addDocument(context.document)
        }
        if context.document.windowControllers.isEmpty { context.document.makeWindowControllers() }
        guard let window = context.document.windowControllers.compactMap({ $0 as? EditorWindowController }).first?.window else {
            throw GateBlocked("The section has no actual document window.")
        }
        window.setContentSize(AppTheme.Window.projectMin)
        window.appearance = NSAppearance(named: .darkAqua)
        context.document.showWindows(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "owner-v2-\(variant.rawValue)-" + section.rawValue)
        await editor.refreshEngineState()
        let viewport = try ProductionV2OwnerAcceptance.actualViewport(window)
        guard editor.projectState?.phases.map(\.phase) == expectedPhases(variant) else {
            throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
        }
        let expected = editor.projectState?.nextPhaseName ?? "complete"
        let prior = recordedPhases().count
        guard editor.agentService.send(text: "Acceptance transport: retain the current phase context.", mentions: [], hidden: true) else {
            throw GateBlocked("The real recording runtime could not start its document session.")
        }
        try await driver.wait("recording context ready") {
            !editor.agentService.isStreaming && recordedPhases().count > prior && recordedPhases().last == expected
                && editor.agentService.currentSessionId != nil
        }
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await driver.wait("production owner workspace") { editor.workspaceFocus == .production }
        ready = true
        return Session(context: context, window: window, driver: driver, generation: generation, recordedPhases: recordedPhases,
            source: source, viewport: viewport, state: state)
    }

    /// Save, close and reopen the completed film in its own window; every canonical file and selection survives.
    private static func reopen(_ session: Session, variant: OwnerFlowData.Variant, output: URL) async throws -> [String: Any] {
        let context = session.context, generation = session.generation
        let root = context.dataRoot
        let before = try await Task.detached { try OwnerFlowData.canonicalEvidence(dataRoot: root) }.value
        let selectedShot = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root).shots.first?.id }.value
        let selectionBefore = try await Task.detached { () -> [String?]? in
            guard let selectedShot else { return nil }
            let selected = try PipelineProductionRenderWriter.requireSelected(shotID: selectedShot, dataRoot: root).selection
            return [selected.takeID, selected.nativeRange?.id]
        }.value
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.document.save(to: context.packageURL, ofType: VideoProject.typeIdentifier, for: .saveOperation) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        context.document.close()
        let reopenedService: AgentService
        if variant.isMusicvideo {
            let runtime = MusicvideoHostFlowAcceptance.RecordingRuntime(backend: .claudeCode)
            reopenedService = AgentService(backend: .claudeCode, refreshBackendStatusOnInit: false,
                runtimeAdapterFactory: { _ in runtime }, runtimeReadinessOverride: { nil })
        } else { reopenedService = ProductionV2RecordingRuntime().service() }
        let reopened = try await VideoProject.load(from: context.packageURL, agentService: reopenedService)
        var reopenedClosed = false
        defer { if !reopenedClosed { reopened.close() } }
        generation.configure(editor: reopened.editorViewModel)
        NSDocumentController.shared.addDocument(reopened); reopened.makeWindowControllers()
        await reopened.generationRestorationTask?.value
        guard let home = reopened.editorViewModel.workingRoot, let restoredRoot = DataRootResolver.dataRoot(of: home) else {
            throw GateBlocked("The completed film could not reopen its working copy.")
        }
        await reopened.editorViewModel.refreshEngineState()
        let after = try await Task.detached { try OwnerFlowData.canonicalEvidence(dataRoot: restoredRoot) }.value
        guard before == after else { throw GateBlocked("Save and reopen changed the canonical planning, selection, film review or delivery evidence.") }
        var selectionAfter: [String?]?
        if let selectedShot, let selectionBefore {
            let selected = try await Task.detached { () -> [String?] in
                let value = try PipelineProductionRenderWriter.requireSelected(shotID: selectedShot, dataRoot: restoredRoot).selection
                return [value.takeID, value.nativeRange?.id]
            }.value
            guard selected == selectionBefore else { throw GateBlocked("The reopened film lost its actual native take-range selection.") }
            selectionAfter = selected
        }
        let timeline = reopened.editorViewModel.timeline, resolver = reopened.editorViewModel.mediaResolver.snapshot()
        _ = try await Task.detached { try PipelineProductionSequenceReviewStore.requireCurrent(dataRoot: restoredRoot, timeline: timeline, resolver: resolver) }.value
        var alignedShots: [String] = []
        if variant.timingAudio {
            alignedShots = try await Task.detached { () -> [String] in
                let projection = try ProductionPlanningLineageV2.projection(dataRoot: restoredRoot)
                for shot in projection.shots {
                    let references = try PipelineProductionPerformanceAlignment.requireCurrent(shotID: shot.id, projection: projection, dataRoot: restoredRoot)
                    guard !references.isEmpty else { throw GateBlocked("The reopened performance shot lost its native alignment receipt.") }
                }
                return projection.shots.map(\.id)
            }.value
        }
        guard reopened.editorViewModel.projectState?.isComplete == true,
              reopened.editorViewModel.projectState?.phases.map(\.phase) == expectedPhases(variant),
              reopened.editorViewModel.projectState?.phases.allSatisfy(\.approved) == true else {
            throw GateBlocked("The saved film has not completed every actual V2 phase.")
        }
        let approved = reopened.editorViewModel.projectState?.phases.filter(\.approved).map(\.phase) ?? []
        reopened.close(); reopenedClosed = true
        guard let scale = session.viewport["textScale"] else { throw GateBlocked("The actual owner text scale is unavailable.") }
        let objectContext = try await ProductionObjectContextAcceptance.run(savedProject: context.packageURL,
            output: output.appendingPathComponent("object-context"), scale: scale)
        return ["canonicalSHA256": before, "selection": selectionBefore?.map { $0 ?? "" } ?? [],
            "reopened": ["canonicalSHA256": after, "complete": true, "approvedPhases": approved,
                         "selection": selectionAfter?.map { $0 ?? "" } ?? [], "alignedShots": alignedShots],
            "objectContext": objectContext]
    }
}
