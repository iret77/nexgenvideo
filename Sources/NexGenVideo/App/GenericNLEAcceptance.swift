import AppKit
import AVFoundation
import ImageIO
import NexGenEngine

@MainActor
enum GenericNLEAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        let name = "generic-nle-\(Int(scale * 100))"
        let directory = output.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let package = directory.appendingPathComponent("Native editing.ngv", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        var empty = Timeline()
        empty.width = 320; empty.height = 180; empty.fps = 30; empty.settingsConfigured = true
        try JSONEncoder().encode(empty).write(to: package.appendingPathComponent(Project.timelineFilename))
        try JSONEncoder().encode(MediaManifest()).write(to: package.appendingPathComponent(Project.manifestFilename))
        try JSONEncoder().encode(GenerationLog()).write(to: package.appendingPathComponent(Project.generationLogFilename))
        let projectID = try ProjectIdentity.uuid(for: package)
        let source = directory.appendingPathComponent("Original warm moving shot.mov")
        try await FullflowAcceptanceFixture.writeVideo(to: source, duration: 8, fps: 30, warm: true)
        let sourceSHA = try await Task.detached { try FileDigest.sha256(of: source) }.value
        let document = try await VideoProject.load(from: package)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        guard let window = document.windowControllers.first?.window else { throw GateBlocked("The plain editing window did not open.") }
        document.showWindows()
        NSApp.mainMenu = MainMenuBuilder.buildMenu()
        let requestedViewport = NSSize(width: 960, height: 640)
        window.setContentSize(requestedViewport)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let editor = document.editorViewModel
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: name)
        var documentClosed = false
        defer { if !documentClosed { document.close() } }
        do {
            try await driver.wait("plain document at requested scale") {
                guard let host = window.contentView else { return false }
                return abs(host.bounds.width - 960) < 1 && abs(host.bounds.height - 640) < 1
                    && AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey)) == scale
            }
            try await workspace(.media, editor: editor, window: window, driver: driver)
            try await driver.chooseFile(source, in: window, trigger: "media.action.Import")
            try await driver.wait("actual media import", seconds: 30) {
                editor.mediaAssets.count == 1 && editor.mediaAssets.first?.userFacingFilename == source.lastPathComponent
            }
            guard let asset = editor.mediaAssets.first, let imported = editor.mediaResolver.resolveURL(for: asset.id) else {
                throw GateBlocked("Native import did not resolve its imported source.")
            }
            let importedSHA = try await Task.detached(operation: { try FileDigest.sha256(of: imported) }).value
            let importPreservedBytes = importedSHA == sourceSHA && editor.mediaAssets.count == 1
                && asset.userFacingFilename == source.lastPathComponent
            let importLeftTimelineEmpty = editor.timeline.tracks.flatMap(\.clips).isEmpty
            guard importPreservedBytes, importLeftTimelineEmpty else {
                throw GateBlocked("Native import changed source bytes or inserted a clip without an edit decision.")
            }
            try driver.capture("imported", target: window)
            try await workspace(.edit, editor: editor, window: window, driver: driver)
            try await driver.click("media.asset." + asset.id, in: window)
            try await driver.wait("source controls") { driver.state("source.insert." + asset.id, in: window) == true }
            for id in ["source.in." + asset.id, "source.out." + asset.id, "source.insert." + asset.id] {
                try await driver.reveal(id, in: window)
                try driver.visible([id], in: window)
            }
            try await driver.click("source.insert." + asset.id, in: window)
            try await driver.wait("native source insertion") { editor.timeline.tracks.flatMap(\.clips).count == 1 }
            guard let first = editor.timeline.tracks.first?.clips.first else { throw GateBlocked("The native source insertion produced no clip.") }
            let sourceInserted = first.mediaRef == asset.id && first.durationFrames == 240 && first.startFrame == 0
            guard sourceInserted else { throw GateBlocked("The inserted clip did not preserve the imported eight-second source.") }
            try await pointerOnClip(first, editor: editor, window: window, driver: driver)
            try await driver.wait("timeline clip selection") { editor.selectedClipIds == [first.id] && editor.activePreviewTab == .timeline }
            try await pointerOnRuler(frame: 90, window: window, driver: driver)
            try await driver.wait("native timeline seek") { editor.currentFrame == 90 }
            let unsplit = editor.timeline
            try driver.pressKey(40, characters: "k", modifiers: .command, in: window)
            try await driver.wait("native split") { editor.timeline.tracks.flatMap(\.clips).count == 2 }
            let split = editor.timeline
            let splitIntervals = split.tracks.flatMap(\.clips).map(\.durationFrames).sorted() == [90, 150] && split.totalFrames == 240
            guard splitIntervals else { throw GateBlocked("Split changed the source interval or total film duration.") }
            try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
            try await driver.wait("native split undo") { editor.timeline == unsplit }
            let splitUndone = editor.timeline == unsplit
            try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
            try await driver.wait("native split redo") { editor.timeline == split }
            let splitRedone = editor.timeline == split
            guard let left = split.tracks.first?.clips.first else { throw GateBlocked("The first split clip disappeared.") }
            try await pointerOnClip(left, editor: editor, window: window, driver: driver)
            try await driver.wait("copy source selection") { editor.selectedClipIds == [left.id] }
            try driver.pressKey(8, characters: "c", modifiers: .command, in: window)
            try driver.pressKey(9, characters: "v", modifiers: .command, in: window)
            try await driver.wait("native paste") { editor.timeline.tracks.flatMap(\.clips).count > 2 }
            let pasted = editor.timeline
            let pastedClipCount = pasted.tracks.flatMap(\.clips).count
            try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
            try await driver.wait("native paste undo") { editor.timeline == split }
            let pasteUndone = editor.timeline == split
            try driver.pressKey(6, characters: "Z", modifiers: [.command, .shift], in: window)
            try await driver.wait("native paste redo") { editor.timeline == pasted }
            let pasteRedone = editor.timeline == pasted
            try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
            try await driver.wait("restore edited cut") { editor.timeline == split }
            let clipboardUndoRedo = pastedClipCount > 2 && pasteUndone && pasteRedone && editor.timeline == split
            try driver.capture("edit-undo-clipboard", target: window)
            try await clipDragKeepsWindow(editor: editor, restoring: split, window: window, driver: driver)
            // Selection and playhead are kept per workspace, so the finishing target is chosen in Postproduction.
            try await workspace(.postproduction, editor: editor, window: window, driver: driver)
            try await settledTimeline(in: window, driver: driver)
            try await pointerOnClip(left, editor: editor, window: window, driver: driver)
            try await pointerOnRuler(frame: 30, window: window, driver: driver)
            try await driver.wait("finishing playhead inside selected clip") {
                editor.currentFrame == 30 && editor.selectedClipIds == [left.id] && editor.inspectedObject == .clip(left.id)
            }
            let finishing = try await PostproductionControlsAcceptance.run(editor: editor, clipID: left.id, window: window, driver: driver)
            var lut = try await NativeLUTAcceptance.run(editor: editor, clipID: left.id, directory: directory, window: window, driver: driver)
            try await driver.fill("inspector.value.Opacity", value: "50", in: window, requireFocusExit: true)
            try await driver.wait("native opacity finishing") {
                editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == left.id })?.opacity == 0.5
            }
            try driver.capture("postproduction", target: window)
            let finished = editor.timeline
            let finishedOpacity = finished.tracks.flatMap(\.clips).first(where: { $0.id == left.id })?.opacity
            let finishedSHA = try ExportArtwork.timelineHash(finished)
            try await workspace(.export, editor: editor, window: window, driver: driver)
            if editor.activePreviewTab != .timeline { try await driver.click("export.artwork.show-film", in: window) }
            try await driver.click("export.artwork.frame", in: window)
            try await driver.wait("actual film poster selection") { driver.text("export.artwork.selection", in: window)?.hasPrefix("Film frame ") == true }
            try await driver.reveal("export.start", in: window)
            try driver.capture("export-settings", target: window)
            let movie = directory.appendingPathComponent("Final cut.mp4")
            try await driver.click("export.start", in: window)
            try await driver.saveFile(movie, in: window)
            try await driver.wait("finished export or failure", seconds: 90) {
                ExportQueue.shared.jobs(ownerKey: editor.openWorkingCopyKey).first?.status.isTerminal == true
                    || !(driver.text("export.error", in: window) ?? "").isEmpty
            }
            guard let job = ExportQueue.shared.jobs(ownerKey: editor.openWorkingCopyKey).first,
                  job.status == .completed, job.destinationURL?.standardizedFileURL.resolvingSymlinksInPath() == movie.standardizedFileURL.resolvingSymlinksInPath(),
                  let home = editor.workingRoot else {
                throw GateBlocked("Plain editing export failed: " + (driver.text("export.error", in: window) ?? "No completed export."))
            }
            let root = try ExportDataRoot.resolve(in: home)
            let receipt = try PipelineDeliveryStore.loadAttempt(id: job.id, dataRoot: root)
            let loadedPoster = try ExportArtwork.load(spec: receipt.spec, dataRoot: root, timelineSHA256: finishedSHA)
            guard let poster = loadedPoster else { throw GateBlocked("Plain output has no poster for its finished timeline.") }
            let writtenPosterSHA = try FileDigest.sha256(of: ExportArtwork.outputURL(for: movie))
            let exportAndPoster = job.status == .completed && receipt.probeQC?.passed == true
                && receipt.finishedTimelineSHA256 == finishedSHA && writtenPosterSHA == poster.pngSHA256
            let unenrolled = DataRootResolver.dataRoot(of: home) == nil && editor.declaredPluginBinding == nil
                && editor.declaredProductionContract == nil
            guard exportAndPoster, unenrolled else { throw GateBlocked("Plain output lacks its own film/poster proof or enrolled production unexpectedly.") }
            try await ExportOwnerAcceptanceSupport.openDetails(job.id, in: window, driver: driver)
            try await driver.reveal("export.qc", in: window)
            try await driver.wait("visible output quality result") { driver.text("export.qc", in: window) == "passed" }
            let visibleQCText = driver.text("export.qc", in: window)
            try driver.capture("verified-output", target: window)
            try await driver.reveal("export.artwork.verified", in: window)
            try await driver.wait("visible poster proof") { driver.text("export.artwork.verified", in: window) == poster.pngSHA256 }
            let visiblePosterProof = driver.text("export.artwork.verified", in: window)
            try await ExportOwnerAcceptanceSupport.showPoster(job.id, sha256: poster.pngSHA256, in: window, driver: driver)
            try driver.capture("verified-poster", target: window)
            let decoded = try await decode(movie)
            let decodedGrade = decoded.frames == 240 && abs(decoded.duration - 8) < 0.0001
                && decoded.firstRed < 15
                && decoded.firstGreen / decoded.lastGreen > 0.35 && decoded.firstGreen / decoded.lastGreen < 0.85
                && decoded.lastRed > 180 && decoded.lastRed < 245 && decoded.motionPixels > 20
            let decodedSplitBoundary = abs(decoded.beforeSplitRed - decoded.firstRed) < 8
                && abs(decoded.afterSplitRed - decoded.lastRed) < 8
                && decoded.afterSplitRed - decoded.beforeSplitRed > 150
                && abs(decoded.beforeSplitGreen - decoded.firstGreen) < 8
                && abs(decoded.afterSplitGreen - decoded.lastGreen) < 8
                && decoded.afterSplitGreen - decoded.beforeSplitGreen > 8
            guard decodedGrade, decodedSplitBoundary else {
                throw GateBlocked("Independent movie decoding did not preserve duration, source motion, native LUT and opacity edits.")
            }
            lut["exportGradeVerified"] = decodedGrade
            let packageTimeline = try JSONDecoder().decode(Timeline.self,
                from: Data(contentsOf: package.appendingPathComponent(Project.timelineFilename)))
            let attemptPath = package.appendingPathComponent("pipeline/delivery/attempts/\(job.id).v1.json").path
            let unsavedBaseline = document.isDocumentEdited && packageTimeline != finished
                && home.standardizedFileURL.resolvingSymlinksInPath() != package.standardizedFileURL.resolvingSymlinksInPath()
                && !FileManager.default.fileExists(atPath: attemptPath)
            guard unsavedBaseline else {
                throw GateBlocked("The native Save check has no unsaved timeline and delivery changes to prove.")
            }
            try driver.pressKey(1, characters: "s", modifiers: .command, in: window)
            var savedTimeline: Timeline?
            try await driver.wait("native document save", seconds: 30) {
                guard !document.isDocumentEdited,
                      let bytes = try? Data(contentsOf: package.appendingPathComponent(Project.timelineFilename)),
                      let saved = try? JSONDecoder().decode(Timeline.self, from: bytes) else { return false }
                savedTimeline = saved
                return saved == finished && FileManager.default.fileExists(atPath: attemptPath)
            }
            guard let observedViewport = window.contentView?.bounds.size else { throw GateBlocked("The plain editing window has no content.") }
            document.close()
            documentClosed = true
            try NativeLUTAcceptance.requireSaved(lut, in: package)
            let reopened = try await VideoProject.load(from: package)
            NSDocumentController.shared.addDocument(reopened)
            reopened.makeWindowControllers()
            var reopenedClosed = false
            defer { if !reopenedClosed { reopened.close() } }
            let reopenedEditor = reopened.editorViewModel
            guard let reopenedHome = reopenedEditor.workingRoot else { throw GateBlocked("The reopened plain editing project has no working copy.") }
            let reopenedExact = savedTimeline == finished && reopenedEditor.timeline == finished
                && ProjectIdentity.existingUUID(for: reopenedHome) == projectID
            let reopenedUnenrolled = DataRootResolver.dataRoot(of: reopenedHome) == nil
            guard reopenedExact, reopenedUnenrolled else {
                throw GateBlocked("Saving and reopening changed the plain editing project.")
            }
            let reopenedRoot = try ExportDataRoot.resolve(in: reopenedHome)
            try NativeLUTAcceptance.requireSaved(lut, in: reopenedHome)
            guard let lutPath = lut["secondPath"] as? String, let lutSHA = lut["secondSHA256"] as? String else {
                throw GateBlocked("The native LUT evidence has no saved resource.")
            }
            let reopenedLUTSHA = try FileDigest.sha256(of: reopenedHome.appendingPathComponent(lutPath))
            lut["nativeSaveAndReopen"] = reopenedLUTSHA == lutSHA && reopenedEditor.timeline == finished
            let persisted = try PipelineDeliveryStore.loadAttempt(id: job.id, dataRoot: reopenedRoot)
            guard persisted == receipt else { throw GateBlocked("The delivery receipt did not survive Save and reopen.") }
            guard let restoredWindow = reopened.windowControllers.first?.window else {
                throw GateBlocked("The reopened editing window is unavailable.")
            }
            let reopenedPackageTimeline = try Data(contentsOf: package.appendingPathComponent(Project.timelineFilename))
            reopened.showWindows()
            restoredWindow.setContentSize(requestedViewport)
            restoredWindow.makeKeyAndOrderFront(nil)
            try await driver.waitForPresentation(of: restoredWindow, requiredViewport: requestedViewport) {
                restoredWindow.isKeyWindow
            }
            if reopenedEditor.workspaceFocus != .production {
                try await workspace(.production, editor: reopenedEditor, window: restoredWindow, driver: driver)
            }
            let titleBar = try await titleBarChrome(editor: reopenedEditor, window: restoredWindow, driver: driver)
            guard reopenedEditor.timeline == finished, DataRootResolver.dataRoot(of: reopenedHome) == nil,
                  reopenedEditor.declaredPluginBinding == nil else {
                throw GateBlocked("Visiting Production changed or enrolled the plain editing project.")
            }
            reopened.close(); reopenedClosed = true
            let originalPackageTimeline = try Data(contentsOf: package.appendingPathComponent(Project.timelineFilename))
            guard originalPackageTimeline == reopenedPackageTimeline else {
                throw GateBlocked("Visiting Production rewrote the saved plain editing project.")
            }
            lut["legacyRecovery"] = try await NativeLUTRecoveryAcceptance.run(savedProject: package,
                replacement: directory.appendingPathComponent("second-look/Look.cube"), output: output, scale: scale)
            guard try Data(contentsOf: package.appendingPathComponent(Project.timelineFilename)) == originalPackageTimeline else {
                throw GateBlocked("The separate LUT recovery case changed the original saved film.")
            }
            let colorReference = try await ColorReferenceComparisonAcceptance.run(savedProject: package, output: output, scale: scale)
            let renderedPostproduction = try await PostproductionRenderedOutputAcceptance.run(output: output, scale: scale)
            try driver.record("plain editing persistence and decoded output", fields: ["projectID": projectID,
                "jobID": job.id, "sourceSHA256": sourceSHA, "timelineSHA256": finishedSHA,
                "posterSHA256": poster.pngSHA256, "decodedFrames": decoded.frames,
                "decodedFirstRed": decoded.firstRed, "decodedLastRed": decoded.lastRed,
                "decodedFirstGreen": decoded.firstGreen, "decodedLastGreen": decoded.lastGreen,
                "beforeSplitRed": decoded.beforeSplitRed, "afterSplitRed": decoded.afterSplitRed, "motionPixels": decoded.motionPixels])
            var result = driver.result()
            if let recovery = lut["legacyRecovery"] as? [String: Any], let images = recovery["screenshots"] as? [String] {
                result["screenshots"] = driver.screenshots + images
            }
            let finishingObserved = (finishing["controls"] as? [String])?.isEmpty == false && finishedOpacity == 0.5
            let claims: [String: Bool] = ["nativeImport": importPreservedBytes, "libraryImportDidNotInsert": importLeftTimelineEmpty,
                "nativeSourceInsert": sourceInserted, "nativeSplitUndoRedo": splitIntervals && splitUndone && splitRedone,
                "nativeClipboardUndoRedo": clipboardUndoRedo, "nativePostproduction": finishingObserved,
                "nativeExportAndPoster": exportAndPoster && persisted == receipt,
                "visibleQC": visibleQCText == "passed" && visiblePosterProof == poster.pngSHA256,
                "nativeSaveAndReopen": reopenedExact && persisted == receipt, "noProductionEnrollment": unenrolled && reopenedUnenrolled,
                "splitBoundaryVerified": splitIntervals && decodedSplitBoundary, "unsavedBaselineVerified": unsavedBaseline]
            for (key, value) in claims { result[key] = value }
            result.merge(["scale": scale, "requestedViewport": [requestedViewport.width, requestedViewport.height],
                "viewport": [observedViewport.width, observedViewport.height], "finishingControls": finishing,
                "nativeLUT": lut, "titleBar": titleBar, "colorReference": colorReference, "renderedPostproduction": renderedPostproduction,
                "decodedFrames": decoded.frames, "durationSeconds": decoded.duration, "motionPixels": decoded.motionPixels,
                "timelineSHA256": finishedSHA, "outputSHA256": receipt.outputSHA256 ?? "", "posterSHA256": poster.pngSHA256]) { _, new in new }
            return result
        } catch { driver.failure(error); throw error }
    }

    private static func timelineView(in window: NSWindow) throws -> TimelineView {
        func visibleTimeline(_ view: NSView) -> TimelineView? {
            guard !view.isHiddenOrHasHiddenAncestor else { return nil }
            if let timeline = view as? TimelineView, !timeline.visibleRect.isEmpty { return timeline }
            return view.subviews.lazy.compactMap(visibleTimeline).first
        }
        guard let root = window.contentView, let view = visibleTimeline(root) else { throw GateBlocked("The visible native timeline is unavailable.") }
        return view
    }

    static func workspace(_ focus: EditorViewModel.WorkspaceFocus, editor: EditorViewModel,
                          window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let id = "editor.workspace." + focus.rawValue
        try await driver.click(id, in: window, enabled: false)
        try await driver.wait("workspace " + focus.rawValue) {
            editor.workspaceFocus == focus && driver.state(id, in: window) == true
        }
    }

    static var titleBarMouseDown: ((NSEvent) -> Void)?

    // Window moves happen in the window server, so only HID input proves title-bar dragging.
    static func titleBarChrome(editor: EditorViewModel, window: NSWindow,
                               driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        try await driver.waitForPresentation(of: window)
        let original = window.frame
        guard let viewport = window.contentView?.bounds.size else { throw GateBlocked("The plain editing window has no content.") }
        let delta = CGSize(width: 60, height: 120)
        guard let visible = window.screen?.visibleFrame else { throw GateBlocked("The plain editing window has no screen.") }
        var start = original
        if try titleBarDragPoint(in: window) == nil {
            start.size.width = min(visible.width - delta.width, original.width + titleBarDragWidening)
        }
        // Started flush with the menu bar, the window moved only sideways on macOS 27.3; start clear of it and travel far.
        start.origin.x = floor(visible.midX - (start.width + delta.width) / 2)
        start.origin.y = min(ceil(visible.midY - (start.height - delta.height) / 2), visible.maxY - titleBarDragClearance - start.height)
        let end = start.offsetBy(dx: delta.width, dy: -delta.height)
        let endBar = NSRect(x: end.minX, y: end.maxY - AppTheme.Layout.titleBarChromeHeight, width: end.width,
                            height: AppTheme.Layout.titleBarChromeHeight)
        guard start.width >= original.width, visible.contains(start), visible.contains(endBar) else {
            throw GateBlocked("The screen cannot fit the full title bar drag.")
        }
        window.setFrame(start, display: true)
        try await driver.waitForPresentation(of: window) { window.isKeyWindow && window.frame == start }
        guard let point = try titleBarDragPoint(in: window) else {
            throw GateBlocked("The title bar shows no empty area to drag at this scale.")
        }
        let before = window.frame
        try driver.capture("title-bar-start", target: window)
        try await hidDrag(from: point, by: delta, window: window, driver: driver, titleBar: true)
        var observed = [String]()
        defer { try? driver.record("title bar movement", fields: ["before": NSStringFromRect(before),
            "visibleFrame": NSStringFromRect(visible), "observed": observed]) }
        // Quartz y grows downward, Cocoa y upward; the gesture may start after a few points of travel.
        try await driver.wait("title bar drag moves the window") {
            let frame = NSStringFromRect(window.frame)
            if frame != observed.last { observed.append(frame) }
            let moved = CGSize(width: window.frame.minX - before.minX, height: before.minY - window.frame.minY)
            return window.frame.size == before.size
                && (delta.width - titleBarDragSlop...delta.width + 2).contains(moved.width)
                && (delta.height - titleBarDragSlop...delta.height + 2).contains(moved.height)
        }
        let dragged = window.frame
        window.setFrame(before, display: true)
        try await driver.waitForPresentation(of: window) { window.frame == before }
        try await hidDoubleClick(at: point, window: window, driver: driver)
        try await driver.waitForPresentation(of: window) { window.frame.size != before.size }
        let zoomed = window.frame
        window.setFrame(original, display: true)
        try await driver.waitForPresentation(of: window, requiredViewport: viewport) { window.frame == original }
        var panels: [String: Bool] = [:]
        for id in ["editor.panel.inspector", "editor.panel.sidebar"] {
            let shown = { id == "editor.panel.inspector" ? editor.isInspectorPresented : editor.isSidebarPresented }
            let initial = shown()
            for expected in [!initial, initial] {
                try await driver.click(id, in: window, enabled: false)
                try await driver.wait("title bar \(id) shown \(expected)") {
                    shown() == expected && driver.state(id, in: window) == expected
                }
            }
            panels[id] = initial
        }
        try await driver.waitForPresentation(of: window, requiredViewport: viewport)
        let fields: [String: Any] = ["point": [point.x, point.y], "before": NSStringFromRect(before),
            "dragged": NSStringFromRect(dragged), "zoomed": NSStringFromRect(zoomed), "original": NSStringFromRect(original),
            "panelsToggledAndRestored": panels]
        try driver.record("title bar drag, zoom and panel buttons", fields: fields)
        return fields
    }

    static let titleBarDragWidening: CGFloat = 480
    static let titleBarDragMinGap: CGFloat = 40
    static let titleBarDragSlop: CGFloat = 12
    static let titleBarDragClearance: CGFloat = 8

    /// Quartz point in the widest empty title-bar gap beside the workspace switch, nil when no gap is wide enough.
    static func titleBarDragPoint(in window: NSWindow) throws -> CGPoint? {
        guard let root = window.contentView, let screen = NSScreen.screens.first,
              let bar = WorkspaceUIAcceptance.probeFrame(identifier: "editor.titlebar", in: window),
              let name = WorkspaceUIAcceptance.probeFrame(identifier: "editor.titlebar.name", in: window),
              let format = WorkspaceUIAcceptance.probeFrame(identifier: "editor.titlebar.format", in: window) else {
            throw GateBlocked("The title bar probes are unavailable.")
        }
        let switches = EditorViewModel.WorkspaceFocus.allCases.compactMap {
            WorkspaceUIAcceptance.probeFrame(identifier: "editor.workspace." + $0.rawValue, in: window)
        }
        guard let first = switches.map(\.minX).min(), let last = switches.map(\.maxX).max() else {
            throw GateBlocked("The title bar workspace switch is unavailable.")
        }
        let gaps = [(name.maxX, first), (last, format.minX)].map { (start: $0.0, width: $0.1 - $0.0) }
        guard let gap = gaps.max(by: { $0.width < $1.width }), gap.width >= titleBarDragMinGap else { return nil }
        let local = NSPoint(x: gap.start + gap.width / 2, y: bar.midY)
        let global = window.convertPoint(toScreen: root.convert(local, to: nil))
        return CGPoint(x: global.x, y: screen.frame.maxY - global.y)
    }

    static func hidDrag(from location: CGPoint, by delta: CGSize, window: NSWindow,
                        driver: ProductionVisualSourcesDriver, titleBar: Bool = false) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        try await ProductionNativeReadingAcceptance.movePointer(to: location, window: window, driver: driver, transaction: transaction)
        guard let screen = NSScreen.screens.first, let root = window.contentView else {
            throw GateBlocked("The native drag window is unavailable.")
        }
        let global = NSPoint(x: location.x, y: screen.frame.maxY - location.y)
        let local = window.convertPoint(fromScreen: global)
        let hit = root.hitTest(root.superview?.convert(local, from: nil) ?? local)
        let tag = Int64.random(in: 1...Int64.max)
        let number = window.windowNumber
        let down = titleBar ? DispatchSemaphore(value: 0) : nil
        var received = false
        if let down {
            titleBarMouseDown = { event in
                guard event.window === window, event.clickCount == 1,
                      event.cgEvent?.getIntegerValueField(.eventSourceUserData) == tag else { return }
                received = true
                down.signal()
            }
        }
        defer { titleBarMouseDown = nil }
        func record(_ frames: [CGRect]) throws {
            try driver.record("native HID drag", fields: ["from": [location.x, location.y],
                "delta": [delta.width, delta.height], "window": number, "hit": hit.map { String(describing: type(of: $0)) } ?? "none",
                "titleBarMouseDown": received, "serverFrames": frames.map(NSStringFromRect), "after": NSStringFromRect(window.frame)])
        }
        guard window.isKeyWindow, NSWindow.windowNumber(at: global, belowWindowWithWindowNumber: 0) == number,
              !CGEventSource.buttonState(.combinedSessionState, button: .left) else {
            throw GateBlocked("The native drag no longer owns its starting point.")
        }
        // AppKit can track the mouse synchronously until Up, so the poster must run independently.
        try Task.checkCancellation()
        let poster = Task.detached {
            try postDrag(from: location, by: delta, tag: tag, window: number, titleDown: down)
        }
        do {
            let frames = try await withTaskCancellationHandler {
                try await poster.value
            } onCancel: { poster.cancel() }
            try record(frames)
        } catch {
            try? record([])
            throw error
        }
    }

    private nonisolated static func postDrag(from location: CGPoint, by delta: CGSize, tag: Int64,
                                             window: Int, titleDown: DispatchSemaphore?) throws -> [CGRect] {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { throw GateBlocked("No native event source for the drag.") }
        let steps = 12
        var frames: [CGRect] = []
        var previous = location
        var pressed = false
        defer {
            if pressed, let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                                         mouseCursorPosition: previous, mouseButton: .left) {
                up.setIntegerValueField(.eventSourceUserData, value: tag)
                up.post(tap: .cghidEventTap)
            }
        }
        for step in 0...(steps + 1) {
            try Task.checkCancellation()
            let fraction = CGFloat(min(step, steps)) / CGFloat(steps)
            let point = CGPoint(x: location.x + (delta.width * fraction).rounded(), y: location.y + (delta.height * fraction).rounded())
            let type: CGEventType = step == 0 ? .leftMouseDown : step == steps + 1 ? .leftMouseUp : .leftMouseDragged
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                      mouseButton: .left) else { throw GateBlocked("The native drag event is unavailable.") }
            event.setIntegerValueField(.eventSourceUserData, value: tag)
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - previous.x).rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64((point.y - previous.y).rounded()))
            event.post(tap: .cghidEventTap)
            pressed = type != .leftMouseUp
            previous = point
            if step == 0, let titleDown, titleDown.wait(timeout: .now() + 2) != .success {
                throw GateBlocked("The title bar did not receive the tagged mouse-down.")
            }
            Thread.sleep(forTimeInterval: 0.03)
            if titleDown != nil, let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[String: Any]],
               let raw = rows.first?[kCGWindowBounds as String] as? [String: Any],
               let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) {
                frames.append(bounds)
            }
        }
        return frames
    }

    static func hidDoubleClick(at location: CGPoint, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        try await ProductionNativeReadingAcceptance.movePointer(to: location, window: window, driver: driver, transaction: transaction)
        try Task.checkCancellation()
        try await Task.detached { try postDoubleClick(at: location) }.value
        try driver.record("native HID double-click", fields: ["at": [location.x, location.y], "window": window.windowNumber])
    }

    private nonisolated static func postDoubleClick(at location: CGPoint) throws {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { throw GateBlocked("No native event source for the double-click.") }
        for click in 1...2 {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location,
                                          mouseButton: .left) else { throw GateBlocked("The native click event is unavailable.") }
                event.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                event.post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
    }

    // A real clip drag must move the clip, never the window (background dragging stays off).
    static func clipDragKeepsWindow(editor: EditorViewModel, restoring cut: Timeline, window: NSWindow,
                                    driver: ProductionVisualSourcesDriver) async throws {
        guard let clip = cut.tracks.flatMap(\.clips).max(by: { $0.startFrame < $1.startFrame }),
              let screen = NSScreen.screens.first else { throw GateBlocked("The edited cut has no clip to drag.") }
        try await settledTimeline(in: window, driver: driver)
        let (view, point) = try await revealPointerTarget("drag clip " + clip.id, lane: true, window: window, driver: driver) { view in
            guard let index = editor.timeline.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clip.id }) }) else {
                throw GateBlocked("The native drag clip is missing.")
            }
            return view.geometry.clipRect(for: clip, trackIndex: index)
        }
        let global = window.convertPoint(toScreen: view.convert(point, to: nil))
        let location = CGPoint(x: global.x, y: screen.frame.maxY - global.y)
        let before = window.frame
        try await hidDrag(from: location, by: CGSize(width: 40, height: 0), window: window, driver: driver)
        try await driver.wait("native clip drag moves the clip") {
            (editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == clip.id })?.startFrame ?? clip.startFrame) > clip.startFrame
        }
        let moved = editor.timeline.tracks.flatMap(\.clips).first(where: { $0.id == clip.id })?.startFrame ?? clip.startFrame
        guard window.frame == before else {
            throw GateBlocked("Dragging a timeline clip also moved the window: " + NSStringFromRect(window.frame))
        }
        try driver.pressKey(6, characters: "z", modifiers: .command, in: window)
        try await driver.wait("clip drag undo") { editor.timeline == cut }
        try driver.record("native clip drag keeps the window in place", fields: ["clip": clip.id,
            "startFrame": [clip.startFrame, moved], "window": NSStringFromRect(before)])
    }

    // The Edit layout and its divider positions are built after the workspace focus changes.
    @discardableResult
    static func settledTimeline(in window: NSWindow, driver: ProductionVisualSourcesDriver) async throws -> TimelineView {
        var settled: TimelineView?, geometry: [NSRect] = []
        var stableSince = 0.0, samples = 0
        do {
            try await driver.waitForPresentation(of: window) {
                guard window.isKeyWindow, let root = window.contentView, let view = try? timelineView(in: window) else {
                    settled = nil
                    samples = 0
                    return false
                }
                let current = [view.convert(view.bounds, to: root), view.visibleRect]
                let now = ProcessInfo.processInfo.systemUptime
                guard view === settled, current == geometry else {
                    settled = view
                    geometry = current
                    stableSince = now
                    samples = 1
                    return false
                }
                samples += 1
                return now - stableSince >= 0.25
            }
        } catch {
            try? driver.record("visible native timeline did not settle", fields: ["window": window.windowNumber,
                "key": window.isKeyWindow, "timelineFound": (try? timelineView(in: window)) != nil,
                "geometry": geometry.map(NSStringFromRect), "samples": samples,
                "stableSeconds": settled == nil ? 0 : ProcessInfo.processInfo.systemUptime - stableSince])
            throw error
        }
        guard let settled, (try? timelineView(in: window)) === settled else {
            throw GateBlocked("The visible native timeline changed after it settled.")
        }
        try driver.record("visible native timeline settled", fields: ["window": window.windowNumber,
            "geometry": geometry.map(NSStringFromRect), "samples": samples])
        return settled
    }

    static func pointerOnClip(_ clip: Clip, editor: EditorViewModel, window: NSWindow,
                              driver: ProductionVisualSourcesDriver) async throws {
        let (view, point) = try await revealPointerTarget("clip " + clip.id, lane: true, window: window, driver: driver) { view in
            guard let index = editor.timeline.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clip.id }) }) else {
                throw GateBlocked("The native target clip is missing.")
            }
            return view.geometry.clipRect(for: clip, trackIndex: index)
        }
        try pointer(point, in: view, window: window, driver: driver)
    }

    static func pointerOnRuler(frame: Int, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let (view, point) = try await revealPointerTarget("ruler frame \(frame)", lane: false, window: window, driver: driver) { view in
            NSRect(x: view.geometry.xForFrame(frame), y: view.visibleRect.minY,
                   width: view.geometry.pixelsPerFrame, height: view.geometry.rulerHeight)
        }
        try pointer(point, in: view, window: window, driver: driver)
    }

    static let pointerSpan: CGFloat = 4
    // A click inside a trim handle starts a trim, so a lane target needs room for its body.
    static let laneTargetWidth = 2 * AppTheme.Timeline.trimHandleWidth + pointerSpan

    static func pointerViewport(_ view: TimelineView, belowRuler: Bool) -> NSRect {
        pointerViewport(visible: view.visibleRect, rulerHeight: view.geometry.rulerHeight, belowRuler: belowRuler)
    }

    // The sticky ruler covers the top of the lanes, so lane targets exclude it.
    static func pointerViewport(visible: NSRect, rulerHeight: CGFloat, belowRuler: Bool) -> NSRect {
        var viewport = visible.insetBy(dx: 1, dy: 1)
        if belowRuler {
            viewport.origin.y += rulerHeight
            viewport.size.height -= rulerHeight
        }
        return viewport
    }

    enum PointerReveal: Equatable {
        case point(NSPoint)
        case scrollVertically(distance: CGFloat)
        case scrollHorizontally(distance: CGFloat)
        case zoomIn(anchor: NSPoint)
        case unreachable
    }

    // A lane target shows its whole height so the click cannot land on a fade or volume handle.
    static func pointerReveal(target rect: NSRect, viewport: NSRect, scrolled clip: NSRect, document: NSRect,
                              lane: Bool) -> PointerReveal {
        let preferred = NSPoint(x: rect.midX, y: rect.midY)
        // A ruler frame narrower than the pointer span would let point rounding select a neighbouring frame.
        if !lane, rect.width >= pointerSpan, viewport.contains(preferred) { return .point(preferred) }
        let visibleWidth = min(rect.maxX, viewport.maxX) - max(rect.minX, viewport.minX)
        let visibleHeight = min(rect.maxY, viewport.maxY) - max(rect.minY, viewport.minY)
        let wide = visibleWidth >= (lane ? laneTargetWidth : pointerSpan)
        let tall = visibleHeight >= min(rect.height, lane ? viewport.height : pointerSpan)
        if wide && tall {
            if viewport.contains(preferred) { return .point(preferred) }
            let visible = rect.intersection(viewport)
            return .point(NSPoint(x: visible.midX, y: visible.midY))
        }
        if !tall {
            let distance = rect.midY - viewport.midY
            let room = distance > 0 ? document.maxY - clip.maxY : clip.minY - document.minY
            return room > 0 ? .scrollVertically(distance: distance) : .unreachable
        }
        let distance = rect.midX - viewport.midX
        let room = distance > 0 ? document.maxX - clip.maxX : clip.minX - document.minX
        let needed = distance > 0 ? rect.maxX - viewport.maxX : viewport.minX - rect.minX
        // A pan that cannot cover the whole shortfall (a fit-all timeline has at most a sub-point of slack) cannot reveal it.
        if needed > 0, room >= needed { return .scrollHorizontally(distance: distance) }
        return .zoomIn(anchor: NSPoint(x: min(max(rect.midX, viewport.minX), viewport.maxX),
                                       y: min(max(rect.midY, viewport.minY), viewport.maxY)))
    }

    private static func revealPointerTarget(_ label: String, lane: Bool, window: NSWindow,
                                            driver: ProductionVisualSourcesDriver,
                                            target: (TimelineView) throws -> NSRect) async throws -> (TimelineView, NSPoint) {
        var steps: [String] = []
        var pointsPerUnit: [TimelineWheel: Double] = [.vertical: 1, .horizontal: Zoom.panSpeed]
        var pending: (kind: TimelineWheel, units: Int32, origin: NSPoint)?
        for _ in 0..<80 {
            let view = try timelineView(in: window)
            if let wheel = pending, let scroll = view.enclosingScrollView {
                let clip = scroll.contentView.bounds, document = view.bounds
                let vertical = wheel.kind == .vertical
                let moved = vertical ? clip.minY - wheel.origin.y : clip.minX - wheel.origin.x
                let atEdge = vertical ? clip.minY <= document.minY + 1 || clip.maxY >= document.maxY - 1
                    : clip.minX <= document.minX + 1 || clip.maxX >= document.maxX - 1
                pointsPerUnit[wheel.kind] = wheelPointsPerUnit(pointsPerUnit[wheel.kind] ?? 1, units: wheel.units,
                                                               moved: moved, atEdge: atEdge)
            }
            pending = nil
            let rect = try target(view)
            guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), rect.width > 0, rect.height > 0,
                  let scroll = view.enclosingScrollView else {
                throw GateBlocked("The timeline pointer target has no finite area: " + label)
            }
            let viewport = pointerViewport(view, belowRuler: lane)
            let reveal = pointerReveal(target: rect, viewport: viewport, scrolled: scroll.contentView.bounds,
                                       document: view.bounds, lane: lane)
            switch reveal {
            case .point(let point):
                if !steps.isEmpty {
                    try driver.record("native timeline pointer target revealed", fields: ["target": label, "steps": steps,
                        "targetRect": [rect.minX, rect.minY, rect.width, rect.height], "point": [point.x, point.y],
                        "pixelsPerFrame": view.geometry.pixelsPerFrame])
                }
                return (view, point)
            case .scrollVertically(let distance), .scrollHorizontally(let distance):
                let kind: TimelineWheel
                if case .scrollVertically = reveal { kind = .vertical } else { kind = .horizontal }
                let rate = pointsPerUnit[kind] ?? 1
                let units = timelineWheelDelta(distance, unitsPerPoint: 1 / rate)
                steps.append("wheel-\(kind) \(units) at " + String(format: "%.2f", rate) + " pt/unit")
                pending = (kind, units, scroll.contentView.bounds.origin)
                try await timelineWheel(units, kind, view: view, window: window, driver: driver)
            case .zoomIn(let anchor):
                guard view.geometry.pixelsPerFrame < Zoom.max else {
                    throw GateBlocked("The timeline pointer target stays clipped at maximum zoom: " + label)
                }
                steps.append("wheel-zoom")
                try await timelineWheel(timelineZoomDelta, .zoom, at: anchor, view: view, window: window, driver: driver)
            case .unreachable:
                throw GateBlocked("The timeline pointer target is clipped and cannot be scrolled into view: " + label)
            }
            try await settledTimeline(in: window, driver: driver)
        }
        throw GateBlocked("The timeline pointer target is still clipped after native zoom and scrolling: " + label)
    }

    // Option-wheel zoom keeps the frame under the pointer in place; this delta zooms by about 1.5x.
    static let timelineZoomDelta: Int32 = 10

    // A positive wheel delta moves the timeline toward its start and top.
    static func timelineWheelDelta(_ distance: CGFloat, unitsPerPoint: Double) -> Int32 {
        let units = min(60, max(1, (abs(Double(distance)) * unitsPerPoint).rounded(.down)))
        return Int32(distance > 0 ? -units : units)
    }

    // Posted wheel units travel a system-scaled distance; a stop at the document edge only bounds it from below.
    static func wheelPointsPerUnit(_ current: Double, units: Int32, moved: CGFloat, atEdge: Bool) -> Double {
        guard units != 0 else { return current }
        let observed = abs(Double(moved)) / abs(Double(units))
        guard observed.isFinite, observed > 0 else { return current }
        return atEdge ? max(current, observed) : observed
    }

    enum TimelineWheel { case vertical, horizontal, zoom }

    static func holdingModifier(_ modifier: (key: CGKeyCode, flag: CGEventFlags)?, _ body: () async throws -> Void) async throws {
        func post(down: Bool) throws {
            guard let modifier else { return }
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: modifier.key, keyDown: down) else {
                throw GateBlocked("The native modifier key is unavailable.")
            }
            key.flags = down ? modifier.flag : []
            key.post(tap: .cghidEventTap)
        }
        try post(down: true)
        do {
            if modifier != nil { try await Task.sleep(for: .milliseconds(30)) }
            try await body()
        } catch {
            try? post(down: false)
            throw error
        }
        try post(down: false)
    }

    static func timelineWheel(_ delta: Int32, _ kind: TimelineWheel, at anchor: NSPoint? = nil, view: TimelineView,
                              window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        guard let screen = NSScreen.screens.first else { throw GateBlocked("No native screen for timeline scroll.") }
        let p = anchor ?? NSPoint(x: view.visibleRect.midX, y: view.visibleRect.maxY - 8)
        guard window.isKeyWindow, view.window === window, !view.isHiddenOrHasHiddenAncestor, view.visibleRect.contains(p),
              let root = window.contentView, let hit = root.hitTest(view.convert(p, to: root.superview)),
              hit === view || hit.isDescendant(of: view) else { throw GateBlocked("The native timeline target is clipped or covered.") }
        let global = window.convertPoint(toScreen: view.convert(p, to: nil))
        let location = CGPoint(x: global.x, y: screen.frame.maxY - global.y)
        try await ProductionNativeReadingAcceptance.movePointer(to: location, window: window, driver: driver, transaction: transaction)
        let before = view.visibleRect, zoom = view.geometry.pixelsPerFrame
        let modifier: (key: CGKeyCode, flag: CGEventFlags)? = switch kind {
        case .vertical: nil
        case .horizontal: (55, .maskCommand)
        case .zoom: (58, .maskAlternate)
        }
        // The timeline reads the wheel event's modifier flags, so the modifier is held like a user holds it.
        try await holdingModifier(modifier) {
            for event in try HangDiagnosticReplay.scrollGestureEvents(delta: delta, location: location) {
                guard let cg = event.cgEvent else { throw GateBlocked("The native wheel event is unavailable.") }
                if let modifier { cg.flags.insert(modifier.flag) }
                cg.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        let requested: [String: Any] = ["kind": String(describing: kind), "delta": delta, "anchor": [p.x, p.y],
            "before": [before.minX, before.minY], "pixelsPerFrame": zoom]
        do {
            try await driver.wait("actual timeline wheel delivery") {
                switch kind {
                case .vertical: view.visibleRect.minY != before.minY
                case .horizontal: view.visibleRect.minX != before.minX
                case .zoom: view.geometry.pixelsPerFrame != zoom
                }
            }
        } catch {
            try? driver.record("timeline wheel not delivered", fields: requested.merging(["after": [view.visibleRect.minX,
                view.visibleRect.minY], "pixelsPerFrameAfter": view.geometry.pixelsPerFrame]) { _, new in new })
            throw error
        }
        try driver.record("timeline-wheel", fields: ["horizontal": kind == .horizontal, "zoom": kind == .zoom, "delta": delta,
            "kind": String(describing: kind), "anchor": [p.x, p.y],
            "before": [before.minX, before.minY], "after": [view.visibleRect.minX, view.visibleRect.minY],
            "pixelsPerFrame": [zoom, view.geometry.pixelsPerFrame]])
    }

    private static func pointer(_ point: NSPoint, in view: TimelineView, window: NSWindow,
                                driver: ProductionVisualSourcesDriver) throws {
        guard window.isKeyWindow, view.visibleRect.insetBy(dx: 1, dy: 1).contains(point),
              let root = window.contentView else { throw GateBlocked("The timeline pointer target is clipped.") }
        let local = view.convert(point, to: root.superview)
        guard let hit = root.hitTest(local), hit === view || hit.isDescendant(of: view) else {
            throw GateBlocked("Another surface covers the native timeline pointer target.")
        }
        let location = view.convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw GateBlocked("Could not create native timeline pointer input.")
            }
            NSApp.postEvent(event, atStart: false)
        }
        try driver.record("native timeline pointer", fields: ["point": [point.x, point.y], "window": window.windowNumber])
    }

    private nonisolated static func decode(_ url: URL) async throws -> (frames: Int, duration: Double, firstRed: Double, lastRed: Double, beforeSplitRed: Double, afterSplitRed: Double, motionPixels: Double, firstGreen: Double, lastGreen: Double, beforeSplitGreen: Double, afterSplitGreen: Double) {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw GateBlocked("The exported movie has no video.") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? GateBlocked("The exported movie cannot be decoded.") }
        var count = 0, first = 0.0, last = 0.0, beforeSplit = 0.0, afterSplit = 0.0
        var firstGreen = 0.0, lastGreen = 0.0, beforeSplitGreen = 0.0, afterSplitGreen = 0.0
        var centers: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let pixel = CMSampleBufferGetImageBuffer(sample) else { throw GateBlocked("A decoded frame has no pixels.") }
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            guard let data = CVPixelBufferGetBaseAddress(pixel) else {
                CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
                throw GateBlocked("A decoded frame has unreadable pixels.")
            }
            let width = CVPixelBufferGetWidth(pixel), height = CVPixelBufferGetHeight(pixel)
            let stride = CVPixelBufferGetBytesPerRow(pixel)
            let x = max(0, width / 20), y = max(0, height / 20)
            let red = Double(data.load(fromByteOffset: y * stride + x * 4 + 2, as: UInt8.self))
            let green = Double(data.load(fromByteOffset: y * stride + x * 4 + 1, as: UInt8.self))
            if count == 100 || count == 200 {
                let row = height / 2 * stride
                let white = (0..<width).filter { x in
                    data.load(fromByteOffset: row + x * 4 + 1, as: UInt8.self) > 230
                        && data.load(fromByteOffset: row + x * 4 + 2, as: UInt8.self) > 230
                }
                if !white.isEmpty { centers.append(Double(white.reduce(0, +)) / Double(white.count)) }
            }
            CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
            if count == 89 { beforeSplit = red; beforeSplitGreen = green }
            if count == 90 { afterSplit = red; afterSplitGreen = green }
            if count == 0 { first = red; firstGreen = green }
            last = red; lastGreen = green; count += 1
        }
        guard reader.status == .completed else { throw reader.error ?? GateBlocked("The exported movie did not decode completely.") }
        let motion = centers.count == 2 ? centers[1] - centers[0] : 0
        return (count, duration.seconds, first, last, beforeSplit, afterSplit, motion, firstGreen, lastGreen, beforeSplitGreen, afterSplitGreen)
    }
}
