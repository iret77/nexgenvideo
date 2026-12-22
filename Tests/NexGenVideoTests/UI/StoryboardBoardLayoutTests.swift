import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Storyboard Board tile geometry", .serialized)
@MainActor
struct StoryboardBoardLayoutTests {
    private func tile(title: String, sketch: StoryboardBoardTile.Sketch = .notMade) -> StoryboardBoardTile {
        .init(shotID: "shot-1", shotNumber: 1, momentID: "moment-1", isFirstOfShot: true, title: title,
              meta: StoryboardBoardPresentation.meta(shotNumber: 1, seconds: 68.5), seconds: 68.5, sketch: sketch)
    }

    private func size(_ tile: StoryboardBoardTile, image: CGImage? = nil, scale: Double) -> CGSize {
        let host = NSHostingView(rootView: StoryboardSketchTileView(tile: tile, image: image, selected: false, accent: AppTheme.Accent.primary)
            .environment(\.interfaceScale, scale)
            .frame(width: AppTheme.MediaPanel.thumbnailXlarge))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test func aLongIntentNeverAddsLinesToTheTile() {
        let long = String(repeating: "The sheriff lowers his hat while the coach leaves town in a cloud of dust. ", count: 6)
        for scale in [AppTheme.Typography.standardScale, AppTheme.Typography.largeScale, AppTheme.Typography.largestScale] {
            let short = size(tile(title: "Mara"), scale: scale)
            let wrapped = size(tile(title: long), scale: scale)
            #expect(short.height > 0)
            #expect(abs(wrapped.height - short.height) <= AppTheme.BorderWidth.thin, "scale=\(scale), short=\(short), long=\(wrapped)")
        }
    }

    @Test func aPortraitSketchKeepsTheSixteenByNineTile() throws {
        let context = try #require(CGContext(data: nil, width: 1080, height: 1920, bitsPerComponent: 8, bytesPerRow: 1080 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
        let image = try #require(context.makeImage())
        let empty = size(tile(title: "Mara"), scale: AppTheme.Typography.standardScale)
        let sketched = size(tile(title: "Mara", sketch: .image), image: image, scale: AppTheme.Typography.standardScale)
        #expect(abs(sketched.height - empty.height) <= AppTheme.BorderWidth.thin, "empty=\(empty), sketched=\(sketched)")
    }
}
