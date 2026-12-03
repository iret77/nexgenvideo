import AppKit
import NexGenEngine

@MainActor
enum AppHelpOwnerAcceptance {
    static func run(editor: EditorViewModel, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        let before = editor.timeline
        var helpContents: [[String: Any]] = []
        for title in ["Keyboard Shortcuts", "MCP Instructions"] {
            try await AppNativeMenuAcceptance.choose(["Help", title], in: window, driver: driver)
            try await driver.wait("actual Help " + title) { HelpWindowController.shared.window?.isKeyWindow == true }
            guard let help = HelpWindowController.shared.window else { throw GateBlocked("The Help window did not open.") }
            let expected = title == "Keyboard Shortcuts" ? "Play / Pause" : "Server URL"
            let probe = title == "Keyboard Shortcuts" ? "help.shortcut.Play / Pause" : "help.mcp.server-url"
            var content: String?
            try await driver.wait("visible Help content for " + title) {
                content = driver.text(probe, in: help)
                return content?.contains(expected) == true && driver.shown(probe, in: help)
            }
            guard let content else { throw GateBlocked("The requested Help content is not visible: " + title) }
            helpContents.append(["menu": title, "visibleContent": content,
                "expectedVisible": content.contains(expected) && driver.shown(probe, in: help)])
            try driver.capture(title == "Keyboard Shortcuts" ? "shortcuts" : "mcp-help", target: help)
            try await AppNativeMenuAcceptance.close(help, driver: driver)
            try await driver.wait("return from Help") { window.isKeyWindow }
        }
        let tutorial = try await runTutorial(editor: editor, window: window, driver: driver)
        let submissionsBeforeFeedback = FeedbackWindowController.recordedSubmissions
        try await AppNativeMenuAcceptance.choose(["Help", "Send Feedback…"], in: window, driver: driver)
        try await driver.wait("actual feedback form") { FeedbackWindowController.shared.window?.isKeyWindow == true }
        guard let feedback = FeedbackWindowController.shared.window else { throw GateBlocked("The Feedback window did not open.") }
        try await driver.wait("empty Feedback form keeps Send disabled") {
            driver.shown("feedback.send", in: feedback) && driver.state("feedback.send", in: feedback) == false
        }
        let feedbackSendDisabled = driver.shown("feedback.send", in: feedback) && driver.state("feedback.send", in: feedback) == false
        try driver.capture("feedback-empty-not-sent", target: feedback)
        let feedbackFormRemained = driver.shown("feedback.send", in: feedback)
        try await AppNativeMenuAcceptance.close(feedback, driver: driver)
        try await driver.wait("return from Feedback without sending") { window.isKeyWindow }
        let submissionsAfterClose = FeedbackWindowController.recordedSubmissions
        let existingWindows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        let executable = Bundle.main.executableURL
        let executableBefore = try executable.map { try FileDigest.sha256(of: $0) }
        // Sparkle runs its result alert modally from a main-queue block, which starves main-actor tasks until it closes.
        @MainActor final class UpdaterSurfaces { var handled: [(window: NSWindow, dismiss: String)] = []; var error: (any Error)? }
        let surfaces = UpdaterSurfaces()
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard surfaces.error == nil, let update = NSApp.keyWindow, update.isVisible, !existingWindows.contains(update.windowNumber),
                      !surfaces.handled.contains(where: { $0.window === update }) else { return }
                do {
                    try driver.capture(surfaces.handled.isEmpty ? "update-check-no-install" : "update-result-no-install", target: update)
                    let buttons = AppNativeMenuAcceptance.buttons(in: update)
                    guard !buttons.contains(where: { $0.title == "Cancel Update" }) else {
                        throw GateBlocked("The update check reported an error instead of its result.")
                    }
                    if let dismiss = ["Cancel", "Remind Me Later", "OK"].first(where: { title in
                        buttons.contains { $0.title == title && $0.enabled }
                    }) {
                        surfaces.handled.append((update, dismiss))
                        try AppNativeMenuAcceptance.accessibilityClick(dismiss, in: update, driver: driver)
                    } else {
                        guard let close = update.standardWindowButton(.closeButton), close.isEnabled, !close.isHiddenOrHasHiddenAncestor else {
                            throw GateBlocked("The updater window offers no dismissal without installing.")
                        }
                        surfaces.handled.append((update, "window.close"))
                        try AppNativeMenuAcceptance.pointer(NSPoint(x: close.bounds.midX, y: close.bounds.midY), in: close,
                                                            window: update, driver: driver, label: "window.close")
                    }
                } catch {
                    surfaces.error = error
                    try? driver.record("updater-surface-failed", fields: ["reason": error.localizedDescription, "window": update.windowNumber])
                    if NSApp.modalWindow === update { NSApp.abortModal() }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        try await AppNativeMenuAcceptance.choose(["NexGenVideo", "Check for Updates…"], in: window, driver: driver)
        try await driver.wait("actual updater surface", seconds: 30) { !surfaces.handled.isEmpty || surfaces.error != nil }
        try await driver.wait("updater dismissed without installing", seconds: 30) {
            surfaces.error != nil || (surfaces.handled.allSatisfy { !$0.window.isVisible } && window.isKeyWindow
                && !Updater.shared.sessionInProgress)
        }
        timer.invalidate()
        if let error = surfaces.error { throw error }
        guard !surfaces.handled.isEmpty else { throw GateBlocked("The updater did not present its real window.") }
        let dismiss = surfaces.handled.first?.dismiss
        try await driver.wait("return from updater") { window.isKeyWindow }
        let executableAfter = try executable.map { try FileDigest.sha256(of: $0) }
        let updateDismissed = surfaces.handled.allSatisfy { !$0.window.isVisible && !existingWindows.contains($0.window.windowNumber) }
        let updateUnchanged = executableBefore != nil && executableBefore == executableAfter
        try await AppNativeMenuAcceptance.choose(["Help", "Reveal Diagnostics"], in: window, driver: driver)
        let finderDirectory = try await AppNativeMenuAcceptance.requireFinderSelection(MainThreadHangWatchdog.diagnosticsDirectory,
            label: "Finder selected actual diagnostics folder", record: "finder-diagnostic-selection", driver: driver)
        try await driver.wait("return from Diagnostics Finder") { window.isKeyWindow }
        let defaults = UserDefaults.standard, previousMode = defaults.object(forKey: "hangDiagnosticMode")
        let recordingBefore = HangDiagnosticRecorder.shared.isEnabled
        defer {
            if let previousMode { defaults.set(previousMode, forKey: "hangDiagnosticMode") }
            else { defaults.removeObject(forKey: "hangDiagnosticMode") }
        }
        let entriesBefore = Set((try? FileManager.default.contentsOfDirectory(atPath: HangDiagnosticRecorder.root.path)) ?? [])
        try await AppNativeMenuAcceptance.modalMenu(["Help", "Configure Hang Recording…"], in: window, driver: driver) { configure in
            try driver.capture("diagnostic-configure", target: configure)
            let choices = AppNativeMenuAcceptance.buttons(in: configure)
            let title = choices.contains(where: { $0.title == "Cancel" && $0.enabled }) ? "Cancel" : "Disable recording"
            try AppNativeMenuAcceptance.accessibilityClick(title, in: configure, driver: driver)
        }
        let configureKeptRecording = HangDiagnosticRecorder.shared.isEnabled == recordingBefore
        guard configureKeptRecording else { throw GateBlocked("Inspecting diagnostic settings changed recording activity.") }
        try await AppNativeMenuAcceptance.modalMenu(["Help", "Export Hang Recording…"], in: window, driver: driver) { export in
            try driver.capture("diagnostic-export-cancel", target: export)
            if let panel = export as? NSSavePanel { try driver.cancelWithSystemEscape(panel) }
            else {
                let choices = AppNativeMenuAcceptance.buttons(in: export)
                let title = choices.contains(where: { $0.title == "Cancel" && $0.enabled }) ? "Cancel" : "OK"
                try AppNativeMenuAcceptance.accessibilityClick(title, in: export, driver: driver)
            }
        }
        try await AppNativeMenuAcceptance.modalMenu(["Help", "Delete Hang Recordings…"], in: window, driver: driver) { deletion in
            try driver.capture("diagnostic-delete-cancel", target: deletion)
            try AppNativeMenuAcceptance.accessibilityClick("Cancel", in: deletion, driver: driver)
        }
        let entriesAfter = Set((try? FileManager.default.contentsOfDirectory(atPath: HangDiagnosticRecorder.root.path)) ?? [])
        let recordingsPreserved = entriesBefore.isSubset(of: entriesAfter)
        let recordingUnchanged = HangDiagnosticRecorder.shared.isEnabled == recordingBefore
        let timelinePreserved = editor.timeline == before
        guard recordingsPreserved, recordingUnchanged, timelinePreserved else {
            throw GateBlocked("Help or cancelled diagnostics changed the project or removed recordings.")
        }
        let helpMenus = helpContents.compactMap { $0["menu"] as? String }
        let helpVisible = helpMenus == ["Keyboard Shortcuts", "MCP Instructions"]
            && helpContents.allSatisfy { $0["expectedVisible"] as? Bool == true }
        let tutorialSkipped = ["fromNativeTheater", "backAndNext", "finishAndReopenSkip", "projectAndSelectionPreserved"]
            .allSatisfy { tutorial[$0] as? Bool == true }
        let result: [String: Any] = ["shortcutsAndMCP": helpVisible, "helpContents": helpContents, "tutorialOpenSkip": tutorialSkipped,
            "tutorialNavigation": tutorial,
            "feedbackOpenedSendDisabled": feedbackSendDisabled, "feedbackNotSent": feedbackFormRemained && submissionsAfterClose == submissionsBeforeFeedback,
            "feedbackSubmissions": ["beforeOpen": submissionsBeforeFeedback, "afterClose": submissionsAfterClose],
            "updateOpenedWithoutInstall": updateDismissed && updateUnchanged,
            "update": ["dismissedWith": dismiss ?? "window.close", "surfaces": surfaces.handled.map { $0.dismiss },
                "executableSHA256Before": executableBefore as Any? ?? NSNull(),
                "executableSHA256After": executableAfter as Any? ?? NSNull()] as [String: Any],
            "diagnosticFinderExactDirectory": finderDirectory,
            "diagnosticEntryDecisionsPreserveRecordings": configureKeptRecording && recordingsPreserved && recordingUnchanged,
            "recordingsBefore": entriesBefore.count, "recordingsAfter": entriesAfter.count,
            "recordingsPreserved": recordingsPreserved, "timelinePreserved": timelinePreserved]
        try driver.record("native-help-entrypoints", fields: result)
        return result
    }

    private static func runTutorial(editor: EditorViewModel, window: NSWindow,
                                    driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        let workspace = editor.workspaceFocus, selection = editor.selectedClipIds
        let inspected = editor.inspectedObject, frame = editor.currentFrame, timeline = editor.timeline
        let media = Set(editor.mediaAssets.map(\.id))
        if editor.theaterActive {
            try await AppNativeMenuAcceptance.choose(["View", "Theater"], in: window, driver: driver)
            try await driver.wait("leave existing Theater before native entry") { !editor.theaterActive }
        }
        try await AppNativeMenuAcceptance.choose(["View", "Theater"], in: window, driver: driver)
        try await driver.wait("native Theater before Tutorial") { editor.theaterActive }
        let enteredTheater = editor.theaterActive
        try driver.capture("tutorial-theater-entry", target: window)
        try await AppNativeMenuAcceptance.choose(["Help", "Tutorial"], in: window, driver: driver)
        try await tourBookend("Tutorial", kind: .intro, buttons: ["Next", "Skip"], editor: editor, window: window, driver: driver)
        let leftTheater = !editor.theaterActive && editor.tour.targetFrame == nil
        guard leftTheater else { throw GateBlocked("Tutorial did not leave Theater for its visible introduction.") }
        try driver.capture("tutorial-intro", target: window)
        try await driver.click("tour.next", in: window)
        try await driver.wait("native Tutorial reaches the media workspace") {
            editor.tour.currentStep?.title == "Media panel"
                && tourGeometry(.panel(.media), editor: editor, window: window) != nil
        }
        let smartSearchVisible = driver.shown("media.index.download", in: window) && driver.state("media.index.download", in: window) == true
        var required: [(String, TourTarget)] = [
            ("Media panel", .panel(.media)), ("Import footage", .element(.importButton)),
            ("Generate", .element(.generateButton)), ("Generation panel", .element(.generation)),
        ]
        if smartSearchVisible { required.append(("Smart search", .element(.smartSearch))) }
        required += [("Preview", .panel(.preview)), ("Screenshot a frame", .element(.screenshotButton)),
            ("Inspector", .panel(.inspector)), ("Timeline", .panel(.timeline)),
            ("Select a range", .element(.timelineRuler)), ("AI agent", .panel(.agent))]
        var observations: [[String: Any]] = []
        var backAndNext = false
        for (index, step) in required.enumerated() {
            if index > 0 { try await driver.click("tour.next", in: window) }
            observations.append(try await tourStep(step.0, target: step.1, index: index + 1, count: required.count,
                label: "tutorial-step-\(index + 1)", editor: editor, window: window, driver: driver))
            if index == 1 {
                try await driver.click("tour.back", in: window)
                let back = try await tourStep("Media panel", target: .panel(.media), index: 1, count: required.count,
                    label: "tutorial-back-media", editor: editor, window: window, driver: driver)
                try await driver.click("tour.next", in: window)
                let next = try await tourStep("Import footage", target: .element(.importButton), index: 2, count: required.count,
                    label: "tutorial-next-after-back", editor: editor, window: window, driver: driver)
                backAndNext = back["index"] as? Int == 1 && next["index"] as? Int == 2
            }
        }
        try await driver.click("tour.next", in: window)
        try await tourBookend("You're all set", kind: .outro,
            buttons: ["MCP Setup", "Keyboard Shortcuts", "Documentation", "Settings", "Start creating"],
            editor: editor, window: window, driver: driver)
        try driver.capture("tutorial-outro", target: window)
        try await driver.click("tour.finish", in: window)
        try await driver.wait("native Tutorial Finish removes the overlay") { editor.tour.stepIndex == nil && editor.tour.targetFrame == nil }
        let finished = editor.tour.stepIndex == nil && editor.tour.targetFrame == nil
        try driver.capture("tutorial-finished", target: window)
        try await AppNativeMenuAcceptance.choose(["Help", "Tutorial"], in: window, driver: driver)
        try await tourBookend("Tutorial", kind: .intro, buttons: ["Next", "Skip"], editor: editor, window: window, driver: driver)
        try driver.capture("tutorial", target: window)
        try await driver.click("tour.skip", in: window)
        try await driver.wait("native Tutorial Skip removes the overlay") { editor.tour.stepIndex == nil && editor.tour.targetFrame == nil }
        let skipped = editor.tour.stepIndex == nil && editor.tour.targetFrame == nil
        try driver.capture("tutorial-skipped", target: window)
        try await driver.click("editor.workspace." + workspace.rawValue, in: window, enabled: false)
        try await driver.wait("native return to the original workspace after Tutorial") { editor.workspaceFocus == workspace }
        let preserved = editor.timeline == timeline && Set(editor.mediaAssets.map(\.id)) == media
            && editor.selectedClipIds == selection && editor.inspectedObject == inspected && editor.currentFrame == frame
        guard preserved else {
            throw GateBlocked("Tutorial or returning to the original workspace changed the film, media or remembered selection.")
        }
        return ["fromNativeTheater": enteredTheater && leftTheater, "backAndNext": backAndNext,
            "finishAndReopenSkip": finished && skipped && observations.count == required.count,
            "smartSearchInitiallyVisible": smartSearchVisible, "steps": observations,
            "originalWorkspaceRestoredByNativeAction": workspace.rawValue, "projectAndSelectionPreserved": preserved]
    }

    private static func tourBookend(_ title: String, kind: TourStep.Kind, buttons: [String], editor: EditorViewModel,
                                    window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let controls = buttons.map { ["Next": "tour.next", "Skip": "tour.skip", "Start creating": "tour.finish"][$0] ?? "tour.link." + $0 }
        try await driver.wait("visible Tutorial " + title) {
            window.isKeyWindow && editor.tour.currentStep?.kind == kind
                && driver.text("tour.title", in: window)?.contains(title) == true
                && controls.allSatisfy { shownControl($0, in: window, driver: driver) }
        }
    }

    private static func tourStep(_ title: String, target: TourTarget, index: Int, count: Int, label: String,
                                 editor: EditorViewModel, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws -> [String: Any] {
        var observation: [String: Any]?
        try await driver.wait("visible Tutorial target " + title) {
            let visible = [driver.text("tour.title", in: window), driver.text("tour.progress", in: window)].compactMap { $0 }
            guard window.isKeyWindow, !editor.theaterActive, editor.tour.stepIndex == index,
                  editor.tour.currentStep?.kind == .spotlight(target), editor.tour.currentStep?.title == title,
                  visible == [title, "Step \(index) of \(count)"],
                  ["tour.next", "tour.back", "tour.skip"].allSatisfy({ shownControl($0, in: window, driver: driver) }),
                  let geometry = tourGeometry(target, editor: editor, window: window) else { return false }
            observation = ["title": title, "index": index, "total": count, "visibleText": visible,
                "workspace": editor.workspaceFocus.rawValue, "geometry": geometry]
            return true
        }
        guard let observation else { throw GateBlocked("The actual Tutorial target was not observed: " + title) }
        try driver.capture(label, target: window)
        try driver.record(label, fields: observation)
        return observation
    }

    // SwiftUI builds no in-process accessibility tree without an assistive client, so the tour is read from its probes.
    private static func shownControl(_ id: String, in window: NSWindow, driver: ProductionVisualSourcesDriver) -> Bool {
        driver.state(id, in: window) == true && driver.shown(id, in: window)
    }

    private static func tourGeometry(_ target: TourTarget, editor: EditorViewModel, window: NSWindow) -> [String: Any]? {
        guard let root = window.contentView,
              let split = AppNativeMenuAcceptance.views(root).compactMap({ $0.nextResponder as? EditorSplitViewController }).first,
              split.editor === editor,
              let spotlight = WorkspaceUIAcceptance.probeFrame(identifier: "tour.highlight", in: window) else { return nil }
        let source: NSView?
        switch target {
        case .panel(.agent): source = split.leafItem(for: .inspector)?.viewController.view
        case .panel(let panel): source = split.leafItem(for: panel)?.viewController.view
        case .element(let anchor): source = editor.tour.anchorViews[anchor]?.value
        }
        guard let source, source.window === window, !source.isHiddenOrHasHiddenAncestor,
              source.bounds.width > 1, source.bounds.height > 1 else { return nil }
        let actual = source.convert(source.bounds, to: root)
        guard root.bounds.contains(actual), source.visibleRect.contains(source.bounds) else { return nil }
        var expected = actual
        if target == .element(.timelineRuler) {
            expected.size.height = AppTheme.Layout.rulerHeight
            if !root.isFlipped { expected.origin.y = actual.maxY - expected.height }
        }
        guard [spotlight.minX, spotlight.minY, spotlight.width, spotlight.height].allSatisfy(\.isFinite),
              root.bounds.contains(spotlight),
              abs(spotlight.minX - expected.minX) <= 1, abs(spotlight.minY - expected.minY) <= 1,
              abs(spotlight.width - expected.width) <= 1, abs(spotlight.height - expected.height) <= 1 else { return nil }
        var result: [String: Any] = ["spotlight": rect(spotlight), "actualView": rect(actual)]
        let control: String?
        switch target {
        case .panel(.media), .element(.importButton): control = "media.action.Import"
        case .element(.generateButton): control = "media.action.Generate"
        case .element(.smartSearch): control = "media.index.download"
        case .element(.screenshotButton): control = "preview.capture-frame"
        default: control = nil
        }
        if let control {
            guard let observed = WorkspaceUIAcceptance.probeFrame(identifier: control, in: window),
                  observed.width > 1, observed.height > 1, actual.insetBy(dx: -1, dy: -1).contains(observed) else { return nil }
            result["actualControl"] = ["id": control, "frame": rect(observed)]
        }
        if target == .panel(.agent) {
            guard editor.productionActivityVisible,
                  let activity = WorkspaceUIAcceptance.probeFrame(identifier: "production.activity", in: window),
                  actual.insetBy(dx: -1, dy: -1).contains(activity), activity.midX > root.bounds.midX,
                  activity.width > 1, activity.height > 1 else { return nil }
            result["actualRightActivity"] = rect(activity)
        }
        return result
    }

    private static func rect(_ value: NSRect) -> [Double] {
        [value.minX, value.minY, value.width, value.height].map(Double.init)
    }

}
