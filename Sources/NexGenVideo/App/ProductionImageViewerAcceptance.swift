import AppKit
import NexGenEngine

@MainActor
enum ProductionImageViewerAcceptance {
    static func inspect(control: String, image: ProductionImage, driver: ProductionVisualSourcesDriver,
                        in window: NSWindow, checkPixels: Bool = false, captureLabel: String = "large-image-fit") async throws {
        try await driver.reveal(control, in: window)
        let source = try Data(contentsOf: ProjectLocalFile.resolve(image.path, dataRoot: image.root))
        guard image.sha256 == nil || FileDigest.sha256(of: source) == image.sha256,
              let bitmap = NSBitmapImageRep(data: source), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else {
            throw GateBlocked("The image acceptance needs independently readable source pixels.")
        }
        let dockWasVisible = driver.shown("production.dock", in: window)
        // The grid position Back must restore is read only once the tile and its clipping scroll stopped moving.
        try await driver.waitForPresentation(of: window, control: control)
        guard let scroll = probe(control, window)?.enclosingScrollView else {
            throw GateBlocked("The image's grid has no scroll view, so Back cannot be held to its position: " + control)
        }
        let before = scroll.contentView.bounds.origin
        try await driver.click(control, in: window)
        try await driver.wait("image rendered on the visible surface") {
            driver.state("production.image.rendered", in: window) == true
                && driver.text("production.image.rendered", in: window)?.hasPrefix(image.id + "|") == true
        }
        try driver.visible(["production.image.rendered", "production.image.back"], in: window)
        // The rendered state flips before the image has its fitted size; read the size once it has it, as for one-to-one pixels.
        try await driver.wait("rendered image fills the viewport") {
            (try? measure(window: window, bitmap: bitmap, oneToOne: false)) != nil
        }
        let fit = try measure(window: window, bitmap: bitmap, oneToOne: false)
        // Both in one call: the image and the dock must be whole and must not overlap.
        if dockWasVisible { try driver.visible(["production.image.rendered", "production.dock"], in: window) }
        try driver.capture(captureLabel, target: window)
        if checkPixels {
            try driver.pressKey(18, characters: "1", modifiers: .command, in: window)
            try await driver.wait("source pixels at one-to-one display scale") {
                (try? measure(window: window, bitmap: bitmap, oneToOne: true)) != nil
            }
            let actual = try measure(window: window, bitmap: bitmap, oneToOne: true)
            try driver.record("image viewer one-to-one pixels", fields: actual)
            try driver.capture("large-image-actual-pixels", target: window)
            try await requireSpokenControls(driver: driver, in: window)
            try driver.pressKey(29, characters: "0", modifiers: .command, in: window)
            try await driver.wait("Command zero restores fitted pixels") { (try? measure(window: window, bitmap: bitmap, oneToOne: false)) != nil }
        }
        try await driver.click("production.image.back", in: window)
        try await driver.wait("Back restores the same grid and scroll") {
            guard driver.state("production.image.rendered", in: window) != true,
                  driver.shown(control, in: window) else { return false }
            let after = scroll.contentView.bounds.origin
            return abs(before.x - after.x) <= 1 && abs(before.y - after.y) <= 1
        }
        try driver.record("image viewer real click and return", fields: ["control": control, "assetID": image.id,
            "sourceSHA256": FileDigest.sha256(of: source), "fit": fit, "scrollRestored": true])
    }

    /// A glyph button names itself only to assistive clients. A sheet is absent from AXWindows, so its names are read in process.
    static func requireSpokenControls(driver: ProductionVisualSourcesDriver, in window: NSWindow) async throws {
        let controls: [(ImageViewerControl, String)] = [(.previous, "production.image.previous"), (.next, "production.image.next"),
            (.fit, "production.image.fit"), (.actualSize, "production.image.actual")]
        let deadline = ProcessInfo.processInfo.systemUptime + 10 * NativeAcceptancePatience.factor
        let inSheet = window.sheetParent != nil
        var spoken: [String: [String]] = [:], failure = ""
        repeat {
            try Task.checkCancellation()
            var named: [(name: String, frame: NSRect)]?
            if inSheet {
                named = buttonNames(in: window)
            } else {
                let read = await driver.publicAccessibility(of: window)
                failure = read.snapshot?.failure ?? read.evidence["failure"] as? String ?? ""
                if let snapshot = read.snapshot, NativeButtonAccessibility.qualified(snapshot) { named = buttonNames(in: snapshot) }
            }
            if let named {
                spoken = Dictionary(uniqueKeysWithValues: controls.map { control in
                    (control.1, names(of: control.1, among: named, driver: driver, window: window))
                })
                if controls.allSatisfy({ spoken[$0.1] == [$0.0.title] }) {
                    try driver.record("image viewer spoken controls", fields: ["names": spoken, "sheet": inSheet])
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ProcessInfo.processInfo.systemUptime < deadline
        try? driver.observe("image viewer spoken controls at timeout", fields: ["names": spoken, "sheet": inSheet, "failure": failure])
        throw GateBlocked("The image viewer's buttons do not name themselves to assistive clients.")
    }

    /// The names of the buttons public accessibility reports inside a control's probe.
    static func labels(of control: String, in snapshot: NativeButtonAccessibility.Snapshot,
                       driver: ProductionVisualSourcesDriver, window: NSWindow) -> [String] {
        names(of: control, among: buttonNames(in: snapshot), driver: driver, window: window)
    }

    private static func names(of control: String, among buttons: [(name: String, frame: NSRect)],
                              driver: ProductionVisualSourcesDriver, window: NSWindow) -> [String] {
        buttons.compactMap { driver.probeFraction(ofScreenRect: $0.frame, control, in: window) == nil ? nil : $0.name }
    }

    /// The buttons public accessibility reports, with their AppKit screen frames.
    private static func buttonNames(in snapshot: NativeButtonAccessibility.Snapshot) -> [(name: String, frame: NSRect)] {
        guard let screen = NSScreen.screens.first else { return [] }
        return snapshot.nodes.compactMap { node in
            guard node.role == kAXButtonRole, let frame = node.frame, frame.valid else { return nil }
            let rect = NSRect(x: frame.x, y: screen.frame.maxY - frame.y - frame.height, width: frame.width, height: frame.height)
            return ([node.label, node.title].compactMap { $0 }.first { !$0.isEmpty } ?? "", rect)
        }
    }

    /// The buttons a sheet's own accessibility elements report.
    private static func buttonNames(in sheet: NSWindow) -> [(name: String, frame: NSRect)] {
        guard let root = sheet.contentView else { return [] }
        var pending: [any NSAccessibilityProtocol] = [root], visited = Set<ObjectIdentifier>()
        var buttons: [(name: String, frame: NSRect)] = []
        while let element = pending.popLast(), visited.count < 2048 {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            let frame = element.accessibilityFrame()
            if element.accessibilityRole() == .button, frame.width > 0, frame.height > 0 {
                let name = [element.accessibilityLabel(), element.accessibilityTitle()].compactMap { $0 }.first { !$0.isEmpty }
                buttons.append((name ?? "", frame))
            }
            pending += (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        }
        return buttons
    }

    static func measure(window: NSWindow, bitmap: NSBitmapImageRep, oneToOne: Bool) throws -> [String: Any] {
        guard let rendered = probe("production.image.rendered", window), let viewport = probe("production.image.viewport", window),
              !rendered.isHiddenOrHasHiddenAncestor, !viewport.isHiddenOrHasHiddenAncestor,
              rendered.bounds.width > 0, viewport.bounds.width > 0, viewport.bounds.height > 0 else {
            throw GateBlocked("A tab or an unloaded image does not establish a visible image viewer.")
        }
        let scale = window.backingScaleFactor
        let factor = oneToOne ? 1 / scale : min(viewport.bounds.width / CGFloat(bitmap.pixelsWide), viewport.bounds.height / CGFloat(bitmap.pixelsHigh))
        let expected = NSSize(width: CGFloat(bitmap.pixelsWide) * factor, height: CGFloat(bitmap.pixelsHigh) * factor)
        let actual = rendered.bounds.size
        guard abs(actual.width - expected.width) <= 1, abs(actual.height - expected.height) <= 1,
              oneToOne || abs(actual.width - viewport.bounds.width) <= 1 || abs(actual.height - viewport.bounds.height) <= 1 else {
            throw GateBlocked("The rendered image does not fill the available viewport or use one-to-one source pixels.")
        }
        return ["imageWidthPt": actual.width, "imageHeightPt": actual.height,
            "viewportWidthPt": viewport.bounds.width, "viewportHeightPt": viewport.bounds.height,
            "sourcePixelWidth": bitmap.pixelsWide, "sourcePixelHeight": bitmap.pixelsHigh,
            "displayBackingScale": scale, "oneToOne": oneToOne]
    }

    static func probe(_ id: String, _ window: NSWindow) -> NSView? {
        window.contentView.flatMap { WorkspaceUIAcceptance.findProbe(in: $0, identifier: id) }
    }
}
