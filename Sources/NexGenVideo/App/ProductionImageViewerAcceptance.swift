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
        let scroll = probe(control, window)?.enclosingScrollView
        let before = scroll?.contentView.bounds.origin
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
        if dockWasVisible { try driver.visible(["production.dock"], in: window) }
        try driver.capture(captureLabel, target: window)
        if checkPixels {
            try driver.pressKey(18, characters: "1", modifiers: .command, in: window)
            try await driver.wait("source pixels at one-to-one display scale") {
                (try? measure(window: window, bitmap: bitmap, oneToOne: true)) != nil
            }
            let actual = try measure(window: window, bitmap: bitmap, oneToOne: true)
            try driver.record("image viewer one-to-one pixels", fields: actual)
            try driver.capture("large-image-actual-pixels", target: window)
            try driver.pressKey(29, characters: "0", modifiers: .command, in: window)
            try await driver.wait("Command zero restores fitted pixels") { (try? measure(window: window, bitmap: bitmap, oneToOne: false)) != nil }
        }
        try await driver.click("production.image.back", in: window)
        try await driver.wait("Back restores the same grid and scroll") {
            guard driver.state("production.image.rendered", in: window) != true,
                  driver.shown(control, in: window) else { return false }
            guard let before, let after = scroll?.contentView.bounds.origin else { return true }
            return abs(before.x - after.x) <= 1 && abs(before.y - after.y) <= 1
        }
        try driver.record("image viewer real click and return", fields: ["control": control, "assetID": image.id,
            "sourceSHA256": FileDigest.sha256(of: source), "fit": fit, "scrollRestored": true])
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
