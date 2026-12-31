import AppKit
import CryptoKit
import NexGenEngine

@MainActor
enum TimelineEditingOwnerAcceptance {
    static func run(output: URL, scale: Double) async throws -> [String: Any] {
        let name = "timeline-editing-\(Int(scale * 100))"
        let directory = output.appendingPathComponent(name, isDirectory: true)
        let package = directory.appendingPathComponent("Timeline editing.ngv", isDirectory: true)
        let media = package.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        let source = try await ProductionPlanningAcceptanceFixture.makeSourceVideo()
        let movie = media.appendingPathComponent("Moving picture and tone.mov")
        try FileManager.default.copyItem(at: source, to: movie)
        let asset = MediaAsset(id: "source", url: movie, type: .video, name: "Moving picture and tone", duration: 8)
        var initial = Timeline()
        initial.width = 160; initial.height = 90; initial.fps = 30; initial.settingsConfigured = true
        func clip(_ id: String, _ start: Int, _ duration: Int, audio: Bool = false, group: String? = nil) -> Clip {
            var value = Clip(id: id, mediaRef: asset.id, mediaType: audio ? .audio : .video,
                sourceClipType: .video, startFrame: start, durationFrames: duration)
            value.trimStartFrame = 30; value.trimEndFrame = 240 - 30 - duration; value.linkGroupId = group
            return value
        }
        initial.tracks = [
            Track(id: "picture", type: .video, clips: [clip("a", 30, 60, group: "pair-a"), clip("b", 150, 60, group: "pair-b"), clip("target", 300, 60)]),
            Track(id: "sound", type: .audio, clips: [clip("a-audio", 30, 60, audio: true, group: "pair-a"), clip("b-audio", 150, 60, audio: true, group: "pair-b")]),
            Track(id: "sync", type: .audio, clips: [clip("obstacle", 0, 120, audio: true), clip("follower", 150, 60, audio: true)])
        ]
        var manifest = MediaManifest(); manifest.entries = [asset.toManifestEntry(projectURL: package)]
        try JSONEncoder().encode(initial).write(to: package.appendingPathComponent(Project.timelineFilename))
        try JSONEncoder().encode(manifest).write(to: package.appendingPathComponent(Project.manifestFilename))
        try JSONEncoder().encode(GenerationLog()).write(to: package.appendingPathComponent(Project.generationLogFilename))
        let document = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers(); document.showWindows()
        guard let window = document.windowControllers.first?.window else { throw GateBlocked("The timeline editing window did not open.") }
        window.setContentSize(AppTheme.Window.projectMin); window.makeKeyAndOrderFront(nil)
        NSApp.mainMenu = MainMenuBuilder.buildMenu(); NSApp.activate(ignoringOtherApps: true)
        let editor = document.editorViewModel
        let driver = ProductionVisualSourcesDriver(window: window, output: output, name: name)
        var closed = false
        defer { if !closed { document.close() } }
        do {
            try await NativeEditingOwnerAcceptance.workspace(.edit, editor: editor, window: window, driver: driver)
            try await driver.wait("actual timeline owner layout") { window.contentView?.bounds.size == AppTheme.Window.projectMin }
            let bounds = window.contentView!.bounds
            let effectiveScale = AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey))
            guard effectiveScale == scale, editor.timeline == initial else { throw GateBlocked("The native timeline fixture or interface scale changed before input.") }
            // The first layout applies the fit-all zoom after the timeline appears.
            let view = try await GenericNLEAcceptance.settledTimeline(in: window, driver: driver)
            try await driver.wait("initial timeline zoom applied") { editor.timelineVisibleWidth > 0 }
            try await fitVisibleFrames(380...650, view: view, window: window, editor: editor, driver: driver)
            try snapshot("initial", editor: editor, directory: directory)
            let pairIDs: Set<String> = ["a", "b", "a-audio", "b-audio"]
            try await marquee(view: view, window: window, driver: driver)
            try await driver.wait("marquee expands only the two actual linked pairs") { editor.selectedClipIds == pairIDs }
            try driver.record("timeline-marquee-selection", fields: ["ids": editor.selectedClipIds.sorted()])
            let toggle = point(frame: 60, row: 0, view: view)
            for (label, expected) in [("shift-remove-pair-a", Set(["b", "b-audio"])), ("shift-add-pair-a", pairIDs)] {
                try await gesture(from: toggle, to: toggle, modifiers: .shift, view: view, window: window, driver: driver, label: label)
                try await driver.wait("native linked Shift selection") { editor.selectedClipIds == expected }
                try driver.record("timeline-shift-selection", fields: ["ids": editor.selectedClipIds.sorted()])
            }
            try driver.capture("marquee", target: window)
            try await move("a", delta: 30, editor: editor, view: view, window: window, driver: driver, label: "group-move")
            var moved = initial
            for ti in moved.tracks.indices { for ci in moved.tracks[ti].clips.indices where pairIDs.contains(moved.tracks[ti].clips[ci].id) { moved.tracks[ti].clips[ci].startFrame += 30 } }
            try await driver.wait("exact group movement retains all source ranges") { editor.timeline == moved }
            try snapshot("group-move", editor: editor, directory: directory); try driver.capture("group-move", target: window)
            try await undo(initial, editor: editor, window: window, driver: driver)
            try await undo(moved, redo: true, editor: editor, window: window, driver: driver)
            try await undo(initial, editor: editor, window: window, driver: driver)
            try await marquee(view: view, window: window, driver: driver)
            try await driver.wait("same four native participants before duplicate") { editor.selectedClipIds == pairIDs }
            try await move("a", delta: 60, modifiers: .option, editor: editor, view: view, window: window, driver: driver, label: "option-duplicate")
            try await driver.wait("four native duplicates") { editor.timeline.tracks.flatMap(\.clips).count == 11 }
            let duplicated = editor.timeline
            let clones = duplicated.tracks.flatMap(\.clips).filter { !Set(initial.tracks.flatMap(\.clips).map(\.id)).contains($0.id) }
            guard clones.count == 4, editor.selectedClipIds == Set(clones.map(\.id)), Set(clones.compactMap(\.linkGroupId)).count == 2,
                  Set(clones.compactMap(\.linkGroupId)).isDisjoint(with: ["pair-a", "pair-b"]),
                  duplicated.tracks[2] == initial.tracks[2], initial.tracks.flatMap(\.clips).allSatisfy({ old in duplicated.tracks.flatMap(\.clips).contains(old) }) else {
                throw GateBlocked("Option-drag changed originals or reused their link identities.")
            }
            try snapshot("duplicate", editor: editor, directory: directory); try driver.capture("duplicate", target: window)
            try await undo(initial, editor: editor, window: window, driver: driver)
            try await undo(duplicated, redo: true, editor: editor, window: window, driver: driver)
            try await undo(initial, editor: editor, window: window, driver: driver)
            try await clickClip("a", editor: editor, view: view, window: window, driver: driver)
            try await key(8, "c", window: window, driver: driver)
            guard editor.toolMode == .razor else { throw GateBlocked("The native Razor shortcut was not routed to the timeline.") }
            let cut = point(frame: 60, row: 0, view: view)
            try await gesture(from: cut, to: cut, view: view, window: window, driver: driver, label: "razor-60", hover: true)
            try await driver.wait("native linked Razor split") { editor.timeline.tracks.flatMap(\.clips).count == 9 }
            try snapshot("razor", editor: editor, directory: directory); try driver.capture("razor", target: window)
            try await key(9, "v", window: window, driver: driver)
            try await undo(initial, editor: editor, window: window, driver: driver)
            for edge in ["left", "right"] {
                let from = trimHandle(edge == "left" ? .left : .right, of: initial.tracks[0].clips[0], view: view)
                let to = point(frame: edge == "left" ? 45 : 75, row: 0, view: view)
                try await gesture(from: from, to: to, view: view, window: window, driver: driver, label: "trim-" + edge)
                try await driver.wait("native linked " + edge + " trim") { editor.clipFor(id: "a")?.durationFrames == 45 && editor.clipFor(id: "a-audio")?.durationFrames == 45 }
                try snapshot("trim-" + edge, editor: editor, directory: directory); try driver.capture("trim-" + edge, target: window)
                try await undo(initial, editor: editor, window: window, driver: driver)
            }
            try await clickClip("a", editor: editor, view: view, window: window, driver: driver)
            let action = editor.undoManager?.undoActionName
            try await key(51, "\u{7f}", modifiers: .shift, window: window, driver: driver)
            guard editor.timeline == initial, editor.undoManager?.undoActionName == action else { throw GateBlocked("Sync-locked ripple collision mutated the edit or its undo stack.") }
            try snapshot("ripple-refused", editor: editor, directory: directory); try driver.capture("ripple-refused", target: window)
            try await toggleSync(editor: editor, view: view, window: window, driver: driver)
            let unlocked = editor.timeline
            guard !unlocked.tracks[2].syncLocked else { throw GateBlocked("The actual Sync Lock control did not change the intended track.") }
            try await revealRow(0, view: view, window: window, driver: driver)
            try await gesture(from: trimHandle(.right, of: unlocked.tracks[0].clips[0], view: view), to: point(frame: 75, row: 0, view: view),
                modifiers: .shift, view: view, window: window, driver: driver, label: "ripple-trim-right")
            try await driver.wait("native ripple trim moves linked following edits") { editor.clipFor(id: "a")?.durationFrames == 45 && editor.clipFor(id: "b")?.startFrame == 135 }
            try snapshot("ripple-trim", editor: editor, directory: directory); try driver.capture("ripple-trim", target: window)
            try await undo(unlocked, editor: editor, window: window, driver: driver)
            try await clickClip("a", editor: editor, view: view, window: window, driver: driver)
            try await key(51, "\u{7f}", modifiers: .shift, window: window, driver: driver)
            try await driver.wait("native ripple deletes the selected linked pair") { editor.clipFor(id: "a") == nil && editor.clipFor(id: "a-audio") == nil }
            try snapshot("ripple-delete", editor: editor, directory: directory); try driver.capture("ripple-delete", target: window)
            try await undo(unlocked, editor: editor, window: window, driver: driver)
            let gap = point(frame: 120, row: 0, view: view)
            try await gesture(from: gap, to: gap, view: view, window: window, driver: driver, label: "select-gap-90-150")
            guard editor.selectedGap?.range.start == 90, editor.selectedGap?.range.end == 150 else { throw GateBlocked("The native gap selection does not match the visible empty interval.") }
            try await key(51, "\u{7f}", modifiers: .shift, window: window, driver: driver)
            try await driver.wait("native gap closure") { editor.clipFor(id: "b")?.startFrame == 90 && editor.clipFor(id: "b-audio")?.startFrame == 90 }
            try snapshot("gap-close", editor: editor, directory: directory); try driver.capture("gap-close", target: window)
            try await undo(unlocked, editor: editor, window: window, driver: driver)
            try await clickClip("a", editor: editor, view: view, window: window, driver: driver)
            try await move("a", delta: 209, editor: editor, view: view, window: window, driver: driver, label: "snap-raw-239-to-240")
            try await driver.wait("native edge snapping at target frame 300") { editor.clipFor(id: "a")?.startFrame == 240 && editor.clipFor(id: "a-audio")?.startFrame == 240 }
            try snapshot("snap", editor: editor, directory: directory); try driver.capture("snap", target: window)
            try await undo(unlocked, editor: editor, window: window, driver: driver)
            try await clickClip("target", editor: editor, view: view, window: window, driver: driver)
            try await key(51, "\u{7f}", window: window, driver: driver)
            try await driver.wait("remove only the snapping target before edge-drag") { editor.clipFor(id: "target") == nil }
            let beforeScroll = editor.timeline
            try snapshot("before-scroll", editor: editor, directory: directory)
            try await GenericNLEAcceptance.pointerOnRuler(frame: 0, window: window, driver: driver)
            try await driver.wait("zoom anchor at zero") { editor.currentFrame == 0 }
            try await fitVisibleFrames(110...150, view: view, window: window, editor: editor, driver: driver)
            try await clickClip("a", editor: editor, view: view, window: window, driver: driver)
            let scroll = try await heldEdgeMove(editor: editor, view: view, window: window, driver: driver, cancel: false)
            let final = editor.timeline
            try snapshot("scroll-move", editor: editor, directory: directory)
            guard let delta = scroll["deltaFrames"] as? Int, delta > 0 else { throw GateBlocked("No actual edge move was committed.") }
            var expected = beforeScroll
            for ti in expected.tracks.indices { for ci in expected.tracks[ti].clips.indices where ["a", "a-audio"].contains(expected.tracks[ti].clips[ci].id) { expected.tracks[ti].clips[ci].startFrame += delta } }
            // A track lists its clips in time order, and the moved pair now comes after pair b.
            for ti in expected.tracks.indices { expected.tracks[ti].clips.sort { $0.startFrame < $1.startFrame } }
            guard final == expected else { throw GateBlocked("Autoscroll changed unrelated clips or source trims.") }
            try driver.capture("scroll-move", target: window)
            try await undo(beforeScroll, editor: editor, window: window, driver: driver)
            try await revealFrame(45, view: view, window: window, driver: driver)
            try await clickClip("a", editor: editor, view: view, window: window, driver: driver)
            let cancelled = try await heldEdgeMove(editor: editor, view: view, window: window, driver: driver, cancel: true)
            guard editor.timeline == beforeScroll else { throw GateBlocked("Escape committed a pending edge drag.") }
            try snapshot("scroll-cancel", editor: editor, directory: directory); try driver.capture("scroll-cancel", target: window)
            try await undo(final, redo: true, editor: editor, window: window, driver: driver)
            try await key(1, "s", modifiers: .command, window: window, driver: driver)
            try await driver.wait("native timeline save", seconds: 30) { !document.isDocumentEdited }
            document.close(); closed = true
            let reopened = try await VideoProject.load(from: package, agentService: AgentService(refreshBackendStatusOnInit: false))
            NSDocumentController.shared.addDocument(reopened); reopened.makeWindowControllers()
            defer { reopened.close() }
            guard reopened.editorViewModel.timeline == final, let actual = reopened.editorViewModel.mediaResolver.resolveURL(for: asset.id),
                  try Data(contentsOf: actual) == Data(contentsOf: movie) else { throw GateBlocked("Reopening lost actual timeline edits or their media source.") }
            return ["directory": name, "project": package.lastPathComponent, "viewport": [bounds.width, bounds.height],
                "effectiveScale": effectiveScale, "sourceSHA256": SHA256.hash(data: try Data(contentsOf: movie)).map { String(format: "%02x", $0) }.joined(),
                "scroll": scroll, "cancelledScroll": cancelled, "interactions": driver.interactions, "screenshots": driver.screenshots]
        } catch { driver.failure(error); throw error }
    }

    private static func snapshot(_ name: String, editor: EditorViewModel, directory: URL) throws {
        try JSONEncoder().encode(editor.timeline).write(to: directory.appendingPathComponent(name + ".json"), options: .atomic)
    }

    private static func point(frame: Int, row: Int, view: TimelineView) -> NSPoint {
        NSPoint(x: view.geometry.xForFrame(frame) + view.geometry.pixelsPerFrame / 2,
            y: view.geometry.trackY(at: row) + view.geometry.trackHeight(at: row) / 2)
    }

    /// The fade knee covers the upper part of both clip edges; the trim handle is free below it.
    /// Just below it, because the lane's lower edge can be scrolled out of a small timeline.
    private static func trimHandle(_ edge: FadeEdge, of clip: Clip, view: TimelineView) -> NSPoint {
        let rect = view.geometry.clipRect(for: clip, trackIndex: 0)
        let knee = view.geometry.fadeKneeRect(clip: clip, edge: edge, in: rect)
        return NSPoint(x: edge == .left ? rect.minX + 1 : rect.maxX - 1, y: knee.maxY + 3)
    }

    private static func exposed(_ point: NSPoint, view: NSView, window: NSWindow) throws {
        let covering = window.contentView.flatMap { $0.hitTest(view.convert(point, to: $0.superview)) }
        guard window.isKeyWindow, view.window === window, !view.isHiddenOrHasHiddenAncestor, view.visibleRect.contains(point),
              let hit = covering, hit === view || hit.isDescendant(of: view) else {
            throw GateBlocked("The native timeline target is clipped or covered: point \(point), visible \(view.visibleRect), key \(window.isKeyWindow), hit \(covering.map { String(describing: type(of: $0)) } ?? "nothing").")
        }
    }

    private static func post(_ type: NSEvent.EventType, point: NSPoint, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) throws {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw GateBlocked("The native timeline pointer event is unavailable.") }
        NSApp.postEvent(event, atStart: false)
    }

    private static func gesture(from: NSPoint, to: NSPoint, modifiers: NSEvent.ModifierFlags = [], view: TimelineView,
                                window: NSWindow, driver: ProductionVisualSourcesDriver, label: String, hover: Bool = false) async throws {
        try exposed(from, view: view, window: window); try exposed(to, view: view, window: window)
        let first = view.convert(from, to: nil), last = view.convert(to, to: nil)
        if hover {
            // Only the system pointer reaches the tracking area, and a pointer travels: one jump from outside may only enter it.
            guard let screen = NSScreen.screens.first else { throw GateBlocked("The native screen is unavailable.") }
            var previews: [Int] = []
            for offset in [-9, -6, -3, 0] {
                let stop = NSPoint(x: from.x + Double(offset) * view.geometry.pixelsPerFrame, y: from.y)
                try exposed(stop, view: view, window: window)
                let global = window.convertPoint(toScreen: view.convert(stop, to: nil))
                try await ProductionNativeReadingAcceptance.movePointer(to: CGPoint(x: global.x, y: screen.frame.maxY - global.y),
                    window: window, driver: driver)
                try await Task.sleep(for: .milliseconds(30))
                previews.append(view.inputController.razorPreviewFrame ?? -1)
            }
            try driver.record("timeline-razor-hover", fields: ["previews": previews, "trackingAreas": view.trackingAreas.map { String(describing: $0) },
                "visible": [view.visibleRect.minX, view.visibleRect.minY, view.visibleRect.width, view.visibleRect.height]])
            try await driver.wait("actual Razor hover at frame 60") { view.inputController.razorPreviewFrame == 60 }
        }
        var released = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            let eventWindow = event.windowNumber
            MainActor.assumeIsolated { if eventWindow == window.windowNumber { released = true } }; return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        let steps = from == to ? [0, 9] : Array(0...9)
        for step in steps {
            let f = CGFloat(min(step, 8)) / 8
            try post(step == 0 ? .leftMouseDown : step == 9 ? .leftMouseUp : .leftMouseDragged,
                point: NSPoint(x: first.x + (last.x - first.x) * f, y: first.y + (last.y - first.y) * f), modifiers: modifiers, window: window)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await driver.wait("native mouse-up delivery: " + label) { released }
        try driver.record("timeline-gesture", fields: ["target": label, "from": [from.x, from.y], "to": [to.x, to.y],
            "modifiers": modifiers.rawValue, "window": window.windowNumber, "delivered": released])
    }

    private static func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        var delivered = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { event in
            let eventWindow = event.windowNumber, eventKeyCode = event.keyCode
            MainActor.assumeIsolated { if eventWindow == window.windowNumber, eventKeyCode == code { delivered = true } }; return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        try driver.pressKey(code, characters: characters, modifiers: modifiers, in: window)
        try await driver.wait("native key-up delivery") { delivered }
    }

    private static func undo(_ expected: Timeline, redo: Bool = false, editor: EditorViewModel, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        try await key(6, redo ? "Z" : "z", modifiers: redo ? [.command, .shift] : .command, window: window, driver: driver)
        try await driver.wait("exact timeline Undo/Redo") { editor.timeline == expected }
    }

    private static func clickClip(_ id: String, editor: EditorViewModel, view: TimelineView, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        guard let clip = editor.clipFor(id: id), let row = editor.timeline.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }) else { throw GateBlocked("The actual timeline clip is missing.") }
        try await key(53, "\u{1b}", window: window, driver: driver)
        let p = point(frame: clip.startFrame + clip.durationFrames / 2, row: row, view: view)
        try await gesture(from: p, to: p, view: view, window: window, driver: driver, label: "select-" + id)
        try await driver.wait("native linked clip selection") { editor.selectedClipIds == editor.expandToLinkGroup([id]) }
    }

    private static func marquee(view: TimelineView, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        let y = view.geometry.trackY(at: 0)
        // An always-visible horizontal scroller can cover the lower edge of the lane.
        let bottom = min(y + view.geometry.trackHeight(at: 0), view.visibleRect.maxY) - 4
        try await gesture(from: NSPoint(x: view.geometry.xForFrame(10), y: y + 4),
            to: NSPoint(x: view.geometry.xForFrame(220), y: bottom),
            view: view, window: window, driver: driver, label: "marquee-pairs")
    }

    private static func move(_ id: String, delta: Int, modifiers: NSEvent.ModifierFlags = [], editor: EditorViewModel,
                             view: TimelineView, window: NSWindow, driver: ProductionVisualSourcesDriver, label: String) async throws {
        guard let clip = editor.clipFor(id: id), let row = editor.timeline.tracks.firstIndex(where: { $0.clips.contains(where: { $0.id == id }) }) else { throw GateBlocked("The moved clip is missing.") }
        let from = point(frame: clip.startFrame + 15, row: row, view: view)
        try await gesture(from: from, to: NSPoint(x: from.x + Double(delta) * view.geometry.pixelsPerFrame, y: from.y),
            modifiers: modifiers, view: view, window: window, driver: driver, label: label)
    }

    private static func fitVisibleFrames(_ range: ClosedRange<Double>, view: TimelineView, window: NSWindow, editor: EditorViewModel,
                                         driver: ProductionVisualSourcesDriver) async throws {
        for _ in 0..<30 {
            let count = view.visibleRect.width / view.geometry.pixelsPerFrame
            if range.contains(count) { return }
            let before = editor.zoomScale
            try await driver.click(count > range.upperBound ? "timeline.zoom.in" : "timeline.zoom.out", in: window)
            try await driver.wait("actual timeline zoom") { editor.zoomScale != before }
        }
        throw GateBlocked("The required native timeline zoom could not be reached.")
    }

    private static func revealFrame(_ frame: Int, view: TimelineView, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        for _ in 0..<30 {
            let x = view.geometry.xForFrame(frame), visible = view.visibleRect
            if x > visible.minX + 20, x < visible.maxX - 20 { return }
            // At an edge (clip origins sit up to half a point off it) the margin cannot grow; a pan that cannot move never arrives.
            let towardStart = x < visible.midX
            if visible.insetBy(dx: 1, dy: 0).contains(NSPoint(x: x, y: visible.midY)),
               towardStart ? visible.minX < 1 : visible.maxX > view.bounds.maxX - 1 { return }
            try await GenericNLEAcceptance.timelineWheel(x < view.visibleRect.midX ? 60 : -60, .horizontal, view: view, window: window, driver: driver)
        }
        throw GateBlocked("The timeline frame cannot be reached by native wheel input.")
    }

    private static func revealRow(_ row: Int, view: TimelineView, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        for _ in 0..<30 {
            let y = view.geometry.trackY(at: row) + view.geometry.trackHeight(at: row) / 2, visible = view.visibleRect
            if y > visible.minY + view.geometry.rulerHeight + 4, y < visible.maxY - 4 { return }
            let towardTop = y < visible.midY
            if y > visible.minY + view.geometry.rulerHeight, y < visible.maxY,
               towardTop ? visible.minY < 1 : visible.maxY > view.bounds.maxY - 1 { return }
            try await GenericNLEAcceptance.timelineWheel(y < view.visibleRect.midY ? 60 : -60, .vertical, view: view, window: window, driver: driver)
        }
        throw GateBlocked("The timeline row cannot be reached by native wheel input.")
    }

    private static func toggleSync(editor: EditorViewModel, view: TimelineView, window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        try await revealRow(2, view: view, window: window, driver: driver)
        guard let root = window.contentView, let header = AppNativeMenuAcceptance.views(root).compactMap({ $0 as? TimelineHeaderView }).first(where: { !$0.isHiddenOrHasHiddenAncestor }) else { throw GateBlocked("The actual track header is missing.") }
        header.displayIfNeeded()
        guard let rect = header.syncLockButtonRects[2], header.visibleRect.contains(rect) else { throw GateBlocked("The actual Sync Lock control is clipped.") }
        try AppNativeMenuAcceptance.pointer(NSPoint(x: rect.midX, y: rect.midY), in: header, window: window, driver: driver, label: "sync-track-unlock")
        try await driver.wait("native Sync Lock change") { !editor.timeline.tracks[2].syncLocked }
    }

    private static func heldEdgeMove(editor: EditorViewModel, view: TimelineView, window: NSWindow,
                                     driver: ProductionVisualSourcesDriver, cancel: Bool) async throws -> [String: Any] {
        guard let clip = editor.clipFor(id: "a") else { throw GateBlocked("The edge-drag clip is missing.") }
        let from = point(frame: clip.startFrame + 15, row: 0, view: view)
        let to = NSPoint(x: view.visibleRect.maxX - 2, y: from.y)
        try exposed(from, view: view, window: window); try exposed(to, view: view, window: window)
        let initial = view.visibleRect, pixelsPerFrame = view.geometry.pixelsPerFrame
        let held = view.convert(to, to: nil), first = view.convert(from, to: nil)
        try post(.leftMouseDown, point: first, window: window)
        try post(.leftMouseDragged, point: held, window: window)
        try await driver.wait("edge drag enters the actual move controller") { if case .moveClip = view.inputController.dragState { true } else { false } }
        let firstOffset = view.visibleRect.minX
        try await driver.wait("stationary native pointer continues scrolling") {
            if case .moveClip(let drag) = view.inputController.dragState {
                return view.visibleRect.minX > firstOffset + 20 && drag.lead.originalFrame + drag.deltaFrames > 215
            }
            return false
        }
        var releasedDelta: Int?
        var released = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            let eventWindow = event.windowNumber
            MainActor.assumeIsolated {
                if eventWindow == window.windowNumber {
                    released = true
                    if case .moveClip(let drag) = view.inputController.dragState { releasedDelta = drag.deltaFrames }
                }
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        let heldOffset = view.visibleRect.minX
        if cancel { try await key(53, "\u{1b}", window: window, driver: driver) }
        try post(.leftMouseUp, point: held, window: window)
        try await driver.wait("native edge drag finishes") { if case .idle = view.inputController.dragState { released } else { false } }
        let stopped = view.visibleRect
        try await Task.sleep(for: .milliseconds(160))
        guard view.visibleRect == stopped, cancel || releasedDelta != nil else { throw GateBlocked("The timeline kept scrolling after the native gesture ended.") }
        let result: [String: Any] = ["initialX": initial.minX, "initialWidth": initial.width, "pixelsPerFrame": pixelsPerFrame,
            "firstX": firstOffset, "heldX": heldOffset, "stoppedX": stopped.minX, "afterStopX": view.visibleRect.minX,
            "deltaFrames": releasedDelta ?? 0, "cancelled": cancel, "dragEvents": 1,
            "fromWindow": [first.x, first.y], "heldWindow": [held.x, held.y]]
        try driver.record("timeline-held-edge", fields: result)
        return result
    }
}
