import AppKit
import NexGenEngine

@MainActor
enum ProductionMediaImageAcceptance {
    static func run(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver) async throws {
        let editor = context.editor, window = driver.window
        let url = driver.output.appendingPathComponent("Portrait reference.png")
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1072, pixelsHigh: 1920,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw GateBlocked("The portrait acceptance pixels could not be allocated.")
        }
        graphics.cgContext.setFillColor(CGColor(red: 0.6, green: 0.3, blue: 0.2, alpha: 1))
        graphics.cgContext.fill(CGRect(x: 0, y: 0, width: 1072, height: 1920))
        guard let bytes = bitmap.representation(using: .png, properties: [:]) else { throw GateBlocked("The portrait source could not be encoded.") }
        try bytes.write(to: url)
        let imported = await editor.importFinderItems([url], into: nil)
        guard imported.failure == nil, imported.assetIDs.count == 1, let id = imported.assetIDs.first,
              let asset = editor.mediaAssets.first(where: { $0.id == id }), let image = editor.mediaViewerImage(asset) else {
            throw GateBlocked("The portrait must be an actual imported library image.")
        }
        try await driver.click("editor.workspace.media", in: window, enabled: false)
        try await driver.wait("Media workspace for portrait inspection") { editor.workspaceFocus == .media }
        try await driver.reveal("media.asset." + id, in: window)
        try await driver.click("media.asset." + id, in: window)
        try await driver.wait("portrait preview at useful height") {
            guard driver.state("media.image.enlarge", in: window) == true,
                  let preview = ProductionImageViewerAcceptance.probe("media.image.preview", window) else { return false }
            return preview.bounds.height >= min(AppTheme.Layout.inputPreviewMaxHeight, preview.bounds.width * 1920 / 1072) - 1
        }
        try driver.capture("media-portrait-column-preview", target: window)
        try await ProductionImageViewerAcceptance.inspect(control: "media.image.preview", image: image,
            driver: driver, in: window, checkPixels: true)
        try await ProductionImageViewerAcceptance.inspect(control: "media.image.enlarge", image: image,
            driver: driver, in: window)
        try await driver.click("media.asset." + id, in: window)
        try driver.pressKey(49, characters: " ", in: window)
        // Escape reaches the viewer only once it shows the image it took focus for.
        try await driver.wait("Space opens the selected Media image") {
            driver.text("production.image.rendered", in: window)?.hasPrefix(id + "|") == true
                && driver.state("production.image.rendered", in: window) == true
        }
        try driver.pressKey(53, characters: "\u{1b}", in: window)
        try await driver.wait("Escape closes the viewer and restores Media selection") {
            driver.text("production.image.rendered", in: window) == nil && editor.selectedMediaAssetIds == [id]
        }
        guard let generated = editor.generatedImageQuestion?.outputs.first,
           let actual = editor.mediaAssets.first(where: { $0.id == generated.id }) else {
            throw GateBlocked("The assigned image has no corresponding Media asset for provenance inspection.")
        }
        try await driver.reveal("media.asset." + actual.id, in: window)
        try await driver.click("media.asset." + actual.id, in: window)
        try await driver.reveal("media.asset.chips", in: window)
        try await driver.wait("generated image useful facts") {
            let chips = driver.text("media.asset.chips", in: window) ?? ""
            return chips.contains("Model: ") && chips.contains("Size: ")
        }
        guard !driver.shown("media.asset.facts", in: window),
              !driver.shown("asset.\(actual.id).origin.Provider", in: window),
              !driver.shown("asset.\(actual.id).origin.Model ID", in: window),
              !driver.shown("asset.\(actual.id).origin.Prompt revision", in: window) else {
            throw GateBlocked("Technical identifiers leaked into the default Media details.")
        }
        let promptToggle = "media.asset.prompt.expand"
        try await driver.reveal(promptToggle, in: window)
        guard driver.text(promptToggle, in: window) == "collapsed" else {
            throw GateBlocked("The submitted prompt was not initially collapsed.")
        }
        try await driver.click(promptToggle, in: window)
        try await driver.wait("Prompt shows the complete submitted prompt") {
            driver.state(promptToggle, in: window) == true && driver.text(promptToggle, in: window) == "expanded"
                && driver.text("media.asset.prompt", in: window)?.isEmpty == false
        }
        try driver.capture("media-generated-image-details", target: window)
        try await driver.reveal("media.asset.technical", in: window)
        try await driver.click("media.asset.technical", in: window)
        try await driver.reveal("asset.\(actual.id).origin.Model ID", in: window)
        try driver.visible(["asset.\(actual.id).origin.Model ID"], in: window)
        guard driver.text("asset.\(actual.id).origin.Provider", in: window)?.isEmpty == false else {
            throw GateBlocked("Technical details do not name the provider.")
        }
        try driver.record("native Media portrait and shared viewer", fields: ["assetID": id,
            "sourceSHA256": FileDigest.sha256(of: bytes), "pixelWidth": 1072, "pixelHeight": 1920,
            "previewClick": true, "headerEnlarge": true, "spaceAndEscape": true,
            "technicalDetailsInitiallyCollapsed": true])
        try await driver.click("editor.workspace.production", in: window, enabled: false)
        try await driver.wait("Production restored after Media inspection") { editor.workspaceFocus == .production }
    }
}
