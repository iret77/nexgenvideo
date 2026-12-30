import AppKit
import Testing
@testable import NexGenVideo

@Suite("Track header symbols")
@MainActor
struct TimelineHeaderSymbolTests {
    @Test(arguments: ["line.3.horizontal", "link", "personalhotspot.slash", "speaker.wave.2.fill", "speaker.slash.fill", "eye", "eye.slash"])
    func aSymbolIsTintedWithoutADrawingHandler(_ name: String) throws {
        let config = NSImage.SymbolConfiguration(pointSize: 40, weight: .bold)
        let image = try #require(TimelineHeaderView.symbolImage(name, tint: .red, config: config))
        #expect(!image.representations.contains { $0 is NSCustomImageRep })

        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 80, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        image.draw(in: NSRect(x: 0, y: 0, width: 80, height: 80))
        NSGraphicsContext.current?.flushGraphics()
        let drawn = (0..<80).flatMap { x in (0..<80).compactMap { y in bitmap.colorAt(x: x, y: y) } }.filter { $0.alphaComponent > 0.9 }
        #expect(!drawn.isEmpty)
        #expect(drawn.allSatisfy { $0.redComponent > 0.8 && $0.greenComponent < 0.3 && $0.blueComponent < 0.3 })
    }
}
