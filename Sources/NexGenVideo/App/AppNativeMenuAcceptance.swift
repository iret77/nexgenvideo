import AppKit
import ApplicationServices
import NexGenEngine

@MainActor
enum AppNativeMenuAcceptance {
    static func isFrontKey(_ window: NSWindow) -> Bool {
        NSApp.isActive && NSApp.keyWindow === window && window.isVisible && window.isKeyWindow
            && window.occlusionState.contains(.visible)
    }

    static func choose(_ path: [String], in window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        guard path.count >= 2, window.isKeyWindow, let main = NSApp.mainMenu, let content = window.contentView,
              let entry = main.items.first(where: { $0.submenu?.title == path[0] }), let root = entry.submenu,
              entry.isEnabled, !entry.isHidden else {
            throw GateBlocked("The actual application menu is unavailable: " + path.joined(separator: " / "))
        }
        @MainActor final class Tracking { var selected: Bool? }
        let tracking = Tracking()
        let navigator = NativeMenuKeyboardPath(path: path.dropFirst().map { .title($0) }, accepts: { $0 === root }, level: { menu in
            menu.update()
            return menu.items.filter { !$0.isHidden && !$0.isSeparatorItem && $0.isEnabled }.map(\.title)
        }, press: { code, characters in try driver.pressKey(code, characters: characters, in: window) })
        defer { navigator.close() }
        let location = NSPoint(x: content.bounds.minX, y: content.isFlipped ? content.bounds.minY : content.bounds.maxY)
        // Own-process AX cannot locate the menu-bar title on the main thread; a run-loop perform tracks the same submenu instead.
        let presenter = MenuPopUpPresenter(menu: root, location: location, view: content) { tracking.selected = $0 }
        presenter.perform(#selector(MenuPopUpPresenter.present), with: nil, afterDelay: 0, inModes: [.common])
        do {
            try await driver.wait("actual application menu " + path.joined(separator: " / ")) { navigator.done }
            _ = try navigator.requireChoice()
        } catch {
            root.cancelTracking()
            let failed: [String: Any] = ["path": path, "menus": navigator.menus, "closed": navigator.closed,
                "trackingSelected": tracking.selected as Any? ?? NSNull()]
            try? driver.record("application-menu-failed", fields: failed.merging(navigator.evidence) { current, _ in current })
            throw error
        }
        let screen = window.convertPoint(toScreen: content.convert(location, to: nil))
        let fields: [String: Any] = ["path": path, "menus": navigator.menus,
            "presentation": "main-menu-submenu-in-key-window", "popupPoint": [screen.x, screen.y],
            "trackingSelected": tracking.selected as Any? ?? NSNull(), "window": window.windowNumber, "closed": navigator.closed]
        try driver.record("application-menu", fields: fields.merging(navigator.evidence) { current, _ in current })
    }

    static func modalMenu(_ path: [String], in parent: NSWindow, driver: ProductionVisualSourcesDriver,
                          action: @escaping @MainActor (NSWindow) throws -> Void) async throws {
        @MainActor final class State { var window: NSWindow?; var error: (any Error)? }
        let state = State()
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            let modal: NSWindow? = MainActor.assumeIsolated {
                guard state.window == nil, let modal = NSApp.modalWindow, modal !== parent, modal.isVisible, modal.isKeyWindow else { return nil }
                state.window = modal
                return modal
            }
            guard let modal else { return }
            timer.invalidate()
            MainActor.assumeIsolated {
                do { try action(modal) }
                catch {
                    state.error = error
                    if let panel = modal as? NSSavePanel { panel.cancel(nil) }
                    else { try? driver.pressKey(53, characters: "\u{1b}", in: modal) }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        try await choose(path, in: parent, driver: driver)
        if let error = state.error { throw error }
        try await driver.wait("native modal decision " + path.joined(separator: " / ")) {
            state.window.map { !$0.isVisible } == true && parent.isKeyWindow
        }
        if let error = state.error { throw error }
    }

    static func pointer(_ point: NSPoint, in view: NSView, window: NSWindow,
                        driver: ProductionVisualSourcesDriver, label: String, right: Bool = false) throws {
        guard window.isKeyWindow, view.window === window, !view.isHiddenOrHasHiddenAncestor,
              view.visibleRect.contains(point), let root = window.contentView?.superview ?? window.contentView,
              root.hitTest(view.convert(point, to: root.superview)) != nil else { throw GateBlocked("The actual pointer target is clipped: " + label) }
        for type in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1) else { throw GateBlocked("Native pointer event unavailable.") }
            NSApp.postEvent(event, atStart: false)
        }
        try driver.record("native-pointer", fields: ["target": label, "point": [point.x, point.y], "window": window.windowNumber])
    }

    static func drag(from: NSPoint, to: NSPoint, in view: NSView, window: NSWindow,
                     driver: ProductionVisualSourcesDriver, label: String) async throws {
        guard window.isKeyWindow, view.window === window, !view.isHiddenOrHasHiddenAncestor,
              view.visibleRect.contains(from), view.visibleRect.contains(to) else { throw GateBlocked("Native drag endpoints are clipped: " + label) }
        for step in 0...9 {
            let f = CGFloat(min(step, 8)) / 8
            let point = NSPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f)
            let type: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 9 ? .leftMouseUp : .leftMouseDragged
            guard let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: step, clickCount: 1, pressure: step == 9 ? 0 : 1) else { throw GateBlocked("Native drag event unavailable.") }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(30))
        }
        try driver.record("native-drag", fields: ["target": label, "from": [from.x, from.y], "to": [to.x, to.y], "window": window.windowNumber])
    }

    static func close(_ window: NSWindow, driver: ProductionVisualSourcesDriver) async throws {
        guard let button = window.standardWindowButton(.closeButton), button.isEnabled,
              !button.isHiddenOrHasHiddenAncestor else { throw GateBlocked("The real window Close control is unavailable.") }
        try pointer(NSPoint(x: button.bounds.midX, y: button.bounds.midY), in: button,
                    window: window, driver: driver, label: "window.close")
        try await driver.wait("native window close") { !window.isVisible }
    }

    static func accessibilityButtonFrames(_ title: String, in window: NSWindow) -> [NSRect] {
        guard let root = window.contentView else { return [] }
        var pending: [any NSAccessibilityProtocol] = [root], visited = Set<ObjectIdentifier>(), frames: [NSRect] = []
        while let element = pending.popLast(), visited.count < 2048 {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            let frame = element.accessibilityFrame()
            if element.accessibilityRole() == .button, element.isAccessibilityEnabled(),
               [element.accessibilityTitle(), element.accessibilityLabel()].contains(title),
               frame.width > 0, frame.height > 0, window.frame.contains(frame), !frames.contains(frame) { frames.append(frame) }
            pending += (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        }
        return frames
    }

    static func accessibilityClick(_ title: String, in window: NSWindow, driver: ProductionVisualSourcesDriver) throws {
        guard let root = window.contentView else { throw GateBlocked("The actual window content is missing.") }
        let frames = accessibilityButtonFrames(title, in: window)
        guard frames.count == 1, let frame = frames.first else { throw GateBlocked("The native button has no unique visible accessibility target: " + title) }
        let point = root.convert(window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), from: nil)
        try pointer(point, in: root, window: window, driver: driver, label: "button." + title)
    }

    @discardableResult
    static func requireFinderSelection(_ url: URL, label: String = "Finder selected actual project",
                                       record: String = "finder-project-selection",
                                       driver: ProductionVisualSourcesDriver) async throws -> Bool {
        let expected = url.standardizedFileURL.resolvingSymlinksInPath().path
        var observed: String?, reads: [String: Int] = [:], selectedURLs: [String] = []
        do {
            try await driver.wait(label, seconds: 15) {
                reads = [:]; selectedURLs = []
                guard let finder = NSWorkspace.shared.frontmostApplication, finder.bundleIdentifier == "com.apple.finder" else { return false }
                let app = AXUIElementCreateApplication(finder.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 0.1)
                let pollDeadline = ProcessInfo.processInfo.systemUptime + 1
                let windows = attribute(app, kAXWindowsAttribute, reads: &reads) as? [AXUIElement] ?? []
                // Windows are visited before the menu bar so the one-second poll reaches Finder's content first.
                var pending: [(AXUIElement, Bool)] = [(app, false)] + windows.reversed().map { ($0, false) }, visited: [(AXUIElement, Bool)] = []
                while let (element, inheritedSelection) = pending.popLast(), visited.count < 4096,
                      ProcessInfo.processInfo.systemUptime < pollDeadline {
                    guard !visited.contains(where: { CFEqual($0.0, element) && $0.1 == inheritedSelection }) else { continue }
                    visited.append((element, inheritedSelection))
                    let selected = inheritedSelection || attribute(element, kAXSelectedAttribute, reads: &reads) as? Bool == true
                    if selected, let raw = attribute(element, kAXURLAttribute, reads: &reads) {
                        if selectedURLs.count < 8 { selectedURLs.append(String(describing: raw)) }
                        if let path = filePath(raw), path == expected { observed = path; return true }
                    }
                    for child in attribute(element, kAXSelectedChildrenAttribute, reads: &reads) as? [AXUIElement] ?? [] { pending.append((child, true)) }
                    for child in attribute(element, kAXSelectedRowsAttribute, reads: &reads) as? [AXUIElement] ?? [] { pending.append((child, true)) }
                    for child in attribute(element, kAXChildrenAttribute, reads: &reads) as? [AXUIElement] ?? [] { pending.append((child, selected)) }
                }
                return false
            }
        } catch let blocked as GateBlocked {
            throw GateBlocked(blocked.message + "; " + finderState(reads: reads, selectedURLs: selectedURLs))
        }
        try driver.record(record, fields: ["filename": url.lastPathComponent,
            "selectedFilename": observed.map { URL(fileURLWithPath: $0).lastPathComponent } as Any? ?? NSNull(), "exactSelectedURL": observed == expected])
        try await returnFromFinder(driver: driver)
        return observed == expected
    }

    static func buttons(in window: NSWindow) -> [(title: String, enabled: Bool, frame: NSRect)] {
        guard let root = window.contentView else { return [] }
        var pending: [any NSAccessibilityProtocol] = [root], visited = Set<ObjectIdentifier>()
        var result: [(title: String, enabled: Bool, frame: NSRect)] = []
        while let element = pending.popLast(), visited.count < 2048 {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            let frame = element.accessibilityFrame()
            if element.accessibilityRole() == .button, frame.width > 0, frame.height > 0, window.frame.contains(frame),
               let title = element.accessibilityTitle() ?? element.accessibilityLabel(), !title.isEmpty,
               !result.contains(where: { $0.title == title && $0.frame == frame }) {
                result.append((title, element.isAccessibilityEnabled(), frame))
            }
            pending += (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        }
        return result
    }

    private static func returnFromFinder(driver: ProductionVisualSourcesDriver) async throws {
        for (code, down, flags) in [(CGKeyCode(55), true, CGEventFlags.maskCommand),
            (48, true, .maskCommand), (48, false, .maskCommand), (55, false, CGEventFlags())] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { throw GateBlocked("The native application-switch key is unavailable.") }
            event.flags = flags; event.post(tap: .cghidEventTap)
        }
        try await driver.wait("native application-switch returned to NexGenVideo") { NSRunningApplication.current.isActive }
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func attribute(_ element: AXUIElement, _ name: String, reads: inout [String: Int]) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard status == .success else { reads[name + ":" + String(status.rawValue), default: 0] += 1; return nil }
        return value
    }

    private static func filePath(_ raw: CFTypeRef) -> String? {
        let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:))
        // Finder may report a file reference URL (file:///.file/id=…); compare the resource's actual path.
        return url.flatMap { ($0 as NSURL).filePathURL }?.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func finderState(reads: [String: Int], selectedURLs: [String]) -> String {
        var parts = ["frontmost=" + (NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"),
                     "AXIsProcessTrusted=\(AXIsProcessTrusted())"]
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            let app = AXUIElementCreateApplication(finder.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.5)
            var windows: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
            parts.append("AXWindows=\(status.rawValue)")
            for (index, window) in (windows as? [AXUIElement] ?? []).prefix(8).enumerated() {
                AXUIElementSetMessagingTimeout(window, 0.5)
                parts.append("window\(index)=" + [kAXRoleAttribute, kAXTitleAttribute, kAXDocumentAttribute]
                    .map { $0 + ":" + attributeText(window, $0) }.joined(separator: "|"))
            }
        } else { parts.append("finder=not-running") }
        parts.append("failedReads=" + reads.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        parts.append("selectedURLs=\(selectedURLs)")
        return "Finder " + parts.joined(separator: ", ")
    }

    private static func attributeText(_ element: AXUIElement, _ name: String) -> String {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard status == .success, let value else { return "AXError(\(status.rawValue))" }
        return String(describing: value)
    }
}

@MainActor
final class AcceptanceClaims {
    private var values: [String: Bool] = [:]

    func note(_ key: String, _ value: Bool) { values[key] = (values[key] ?? true) && value }

    func wait(_ key: String, _ label: String, seconds: Double = 10, driver: ProductionVisualSourcesDriver,
              _ ready: () -> Bool) async throws {
        try await driver.wait(label, seconds: seconds, ready)
        note(key, ready())
    }

    subscript(_ key: String) -> Bool { values[key] == true }
}

@MainActor
final class MenuActionObserver: NSObject {
    private(set) var items: [NSMenuItem] = []

    override init() {
        super.init()
        // An action that runs a modal or nested run loop posts didSend only on return, possibly into a later menu's session.
        NotificationCenter.default.addObserver(self, selector: #selector(receive(_:)), name: NSMenu.willSendActionNotification, object: nil)
    }

    @objc private func receive(_ notification: Notification) {
        if let item = notification.userInfo?["MenuItem"] as? NSMenuItem { items.append(item) }
    }

    func close() { NotificationCenter.default.removeObserver(self) }
}

@MainActor
private final class MenuPopUpPresenter: NSObject {
    private let menu: NSMenu
    private let location: NSPoint
    private let view: NSView
    private let completion: @MainActor (Bool) -> Void

    init(menu: NSMenu, location: NSPoint, view: NSView, completion: @escaping @MainActor (Bool) -> Void) {
        self.menu = menu; self.location = location; self.view = view; self.completion = completion
    }

    @objc func present() { completion(menu.popUp(positioning: nil, at: location, in: view)) }
}
