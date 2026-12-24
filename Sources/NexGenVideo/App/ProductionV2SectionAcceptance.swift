import AppKit
import NexGenEngine

/// The owner flows as independent sections. Each runs in its own process and project: the steps before it are
/// prepared without a click by `OwnerFlowData`, then the section drives only its own native part.
@MainActor
enum ProductionV2SectionAcceptance {
    enum Section: String, CaseIterable, Sendable {
        case startup, storyboard, shotplanning, references, shotlist, prerender, take, film, reopen
    }

    /// The headless steps whose approved state a section starts from; Script is approved before them except for Storyboard,
    /// whose section revises and approves Script natively.
    static func preparedSteps(before section: Section) -> [OwnerFlowData.Step] {
        let added: [(Section, [OwnerFlowData.Step])] = [(.storyboard, []), (.shotplanning, [.storyboard]),
            (.references, [.shotPlanning]), (.shotlist, [.references]), (.prerender, [.shotList]),
            (.take, [.sanity, .frames, .renderReview]), (.film, [.take]), (.reopen, [.render, .filmReview])]
        var steps: [OwnerFlowData.Step] = []
        for (candidate, more) in added {
            steps += more
            if candidate == section { return steps }
        }
        return []
    }

    static var expectedCorePhases: [String] {
        ["project_init", "brief", "production_design", "treatment", "script", "storyboard", "shot_planning", "bible",
         "shotlist", "sanity", "frames", "render_review", "render"]
    }

    private struct Session {
        let context: ProductionPlanningAcceptanceFixture.Context
        let window: NSWindow
        let driver: ProductionVisualSourcesDriver
        let generation: ProductionV2GenerationAcceptance
        let runtime: ProductionV2RecordingRuntime
        let source: URL
        let viewport: [String: Double]
        let state: OwnerFlowData.State
    }

    static func run(_ section: Section, variant: OwnerFlowData.Variant, output: URL) async throws -> [String: Any] {
        guard WorkspaceUIAcceptance.isRequested else { throw GateBlocked("Sections require explicit native acceptance.") }
        guard variant == .core else { throw GateBlocked("Only the Core film is prepared in the app; \(variant.rawValue) is not migrated.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var result: [String: Any] = ["workflow": "core", "variant": variant.rawValue, "section": section.rawValue]
        if section == .startup {
            let runtime = ProductionV2RecordingRuntime()
            let context = try await ProductionCoreStartupOwnerAcceptance.start(runtime: runtime, output: output)
            defer { context.document.close() }
            guard context.editor.projectState?.phases.map(\.phase) == expectedCorePhases else {
                throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
            }
            let startup = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("core-enrollment-result.json"))) as? [String: Any]
            result["coreStartup"] = "core-enrollment-result.json"
            result["phases"] = expectedCorePhases
            result["nativeGateApprovals"] = (startup?["interactions"] as? [[String: Any]] ?? []).compactMap { row -> [String: Any]? in
                guard row["kind"] as? String == "verified-state", (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
                return row["evidence"] as? [String: Any]
            }
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("section-result.json"), options: .atomic)
            return result
        }
        let session = try await open(section, variant: variant, output: output)
        let context = session.context, driver = session.driver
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
                    driver: driver, generatesFirstShotSketches: variant.generatesFirstShot)
            case .shotplanning:
                let root = context.dataRoot
                let visual = try await Task.detached { try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false) }.value
                _ = try await ProductionV2PlanningAcceptance.runShotPlanning(context: context, visual: visual, sourceVideo: session.source,
                    driver: driver, generatedFirstShot: variant.generatesFirstShot, continuity: { OwnerFlowData.continuity($0, variant: variant) })
            case .references:
                try await ProductionV2PreRenderAcceptance.references(context: context, driver: driver,
                    requiresNativeLook: variant.generatesFirstShot, typedBibleGeneration: variant.generatesFirstShot ? session.generation : nil)
                if variant.generatesFirstShot {
                    // The inspected typed entities survive Save and reopen of this project.
                    try await ProductionBibleEntityAcceptance.captureBeforeSave(editor: context.editor, output: output)
                    documentOpen = false
                    let reopened = try await OwnerFlowData.saveAndReopen(context, configure: { session.generation.configure(editor: $0) },
                        executor: { session.generation.executor(editor: $0) })
                    defer { reopened.document.close() }
                    try await ProductionBibleEntityAcceptance.requireReopened(editor: reopened.editor, output: output)
                }
            case .shotlist:
                if variant.generatesFirstShot {
                    // The sketch pass generates through the actual image catalog this process discovers.
                    try await session.generation.discoverImages(driver: driver)
                    try await ProductionV2PlanningAcceptance.sketchPass(context: context, generation: session.generation, driver: driver)
                }
                let generated = variant.generatesFirstShot
                    ? try await session.generation.proposal(context: context, timingAudio: variant.timingAudio) : nil
                try await OwnerFlowData.writeShotList(in: context, variant: variant, generatedShot: generated)
                if variant == .core { try await ProductionTechnicalOwnerAcceptance.run(context: context, driver: driver) }
                try await ProductionV2PreRenderAcceptance.approveShotList(context: context, driver: driver)
            case .prerender:
                try await ProductionV2PreRenderAcceptance.preRender(context: context, driver: driver)
            case .take:
                let takeID = try await session.generation.render(context: context, sourceVideo: session.source, driver: driver,
                    timingAudio: variant.timingAudio)
                let range = try await ProductionV2TakeAcceptance.run(takeID: takeID, context: context, driver: driver,
                    requiresImageInspection: true)
                result["takeID"] = takeID; result["rangeID"] = range.id
            case .film:
                result["delivery"] = try await ProductionV2FilmAcceptance.run(context: context, driver: driver, output: output,
                    requiresReviewedTake: variant.generatesFirstShot, retainPictureTransform: variant.isMusicvideo)
            case .reopen:
                documentOpen = false
                result.merge(try await reopen(session, variant: variant, output: output)) { _, new in new }
            }
        } catch {
            driver.failure(error)
            throw error
        }
        result["phases"] = expectedCorePhases
        result["executionFixture"] = "mixed_generated_imported"
        result["viewport"] = session.viewport
        result["nativeEvidence"] = driver.result()
        result["nativeGateApprovals"] = driver.interactions.compactMap { row -> [String: Any]? in
            guard row["kind"] as? String == "verified-state", (row["label"] as? String)?.hasPrefix("native approval ") == true else { return nil }
            return row["evidence"] as? [String: Any]
        }
        result["preparedSteps"] = preparedSteps(before: section).map(\.rawValue)
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("section-result.json"), options: .atomic)
        return result
    }

    /// A Core project prepared up to the section, shown in its own window with the recording runtime on its current phase.
    private static func open(_ section: Section, variant: OwnerFlowData.Variant, output: URL) async throws -> Session {
        let runtime = ProductionV2RecordingRuntime()
        let generation = try ProductionV2GenerationAcceptance()
        let original = try await ProductionPlanningAcceptanceFixture.makeScript(agentService: runtime.service(),
            presentation: .nativeWindow, beforeTreatmentApproval: { try await OwnerFlowData.recordPromptTechnique(in: $0) },
            pinsCurrentKnowledge: true, directorStyle: ProductionPlanningAcceptanceFixture.ownerDirectorStyle)
        let editor = original.editor
        generation.configure(editor: editor)
        let context = ProductionPlanningAcceptanceFixture.Context(document: original.document, packageURL: original.packageURL,
            dataRoot: original.dataRoot, executor: generation.executor(editor: editor))
        var ready = false
        defer { if !ready { generation.close(); context.document.close() } }
        // The supervised dialog test of a section opens this exact source movie.
        let dialogCase = ProcessInfo.processInfo.environment["NGV_FILE_DIALOG_TEST_CASE"]?.hasPrefix("corefilmreview.") == true
        let source = try await ProductionPlanningAcceptanceFixture.makeSourceVideo(durationSeconds: 8,
            destination: dialogCase ? output.appendingPathComponent("Moving shapes with tone.mov") : nil)
        var state = OwnerFlowData.State(variant: variant, route: generation.route, sourceVideo: source, simulator: generation.simulator)
        state.sketchesGeneratedShotNatively = section == .shotlist
        if section != .storyboard { try await ProductionPlanningAcceptanceFixture.approve("script", in: context) }
        for step in preparedSteps(before: section) {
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
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: "owner-v2-core-" + section.rawValue)
        await editor.refreshEngineState()
        let viewport = try ProductionV2OwnerAcceptance.actualViewport(window)
        guard editor.projectState?.phases.map(\.phase) == expectedCorePhases else {
            throw GateBlocked("The actual owner workflow differs from the independent V2 phase sequence.")
        }
        let expected = editor.projectState?.nextPhaseName ?? "complete"
        let prior = runtime.phases.count
        guard editor.agentService.send(text: "Acceptance transport: retain the current Core phase context.", mentions: [], hidden: true) else {
            throw GateBlocked("The real Core recording runtime could not start its document session.")
        }
        try await driver.wait("recording Core context ready") {
            !editor.agentService.isStreaming && runtime.phases.count > prior && runtime.phases.last == expected
                && editor.agentService.currentSessionId != nil
        }
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await driver.wait("production owner workspace") { editor.workspaceFocus == .production }
        ready = true
        return Session(context: context, window: window, driver: driver, generation: generation, runtime: runtime,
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
        let reopenedRuntime = ProductionV2RecordingRuntime()
        let reopened = try await VideoProject.load(from: context.packageURL, agentService: reopenedRuntime.service())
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
        guard reopened.editorViewModel.projectState?.isComplete == true,
              reopened.editorViewModel.projectState?.phases.map(\.phase) == expectedCorePhases,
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
                         "selection": selectionAfter?.map { $0 ?? "" } ?? []], "objectContext": objectContext]
    }
}
