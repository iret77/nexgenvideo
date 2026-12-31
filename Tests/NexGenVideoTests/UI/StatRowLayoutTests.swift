import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Stat row layout", .serialized)
@MainActor
struct StatRowLayoutTests {
    private let tiles = [
        StatTile(label: "Track", value: "claude-mouse.mp3"),
        StatTile(label: "Duration", value: "3:24"),
        StatTile(label: "Tempo", value: "112 BPM"),
        StatTile(label: "Key", value: "G# major"),
        StatTile(label: "Sections", value: "9"),
    ]
    private let scales = [AppTheme.Typography.standardScale, AppTheme.Typography.largestScale]

    @Test func aLongValueWidensItsTileOnOneLineWhileTheRowHasRoom() throws {
        for scale in scales {
            let (row, rendered, _) = try render(tiles, width: 1000, scale: scale)
            let problems = PackSurfaceStatRowAcceptance.defects(row: row, tiles: rendered, scale: scale)
            #expect(problems.isEmpty, "scale=\(scale): \(problems)")
            let track = try #require(rendered.first { $0.id == "Track" })
            #expect(rendered.allSatisfy { abs($0.frame.minY - track.frame.minY) < 0.5 }, "scale=\(scale): tiles wrapped")
            #expect(track.valueFrame.width >= PackSurfaceStatRowAcceptance.valueLine(track.value, scale: scale).width - 1,
                    "scale=\(scale): \(track.valueFrame)")
        }
    }

    @Test func onlyAValueWiderThanTheRowTruncatesAndStaysInsideIt() throws {
        let long = PackSurfaceStatRowAcceptance.longTrackName
        let width = AppTheme.Layout.previewMinWidth - 2 * AppTheme.Spacing.lg
        for scale in scales {
            let (row, rendered, host) = try render([StatTile(label: "Track", value: long)] + tiles.dropFirst(), width: width, scale: scale)
            let problems = PackSurfaceStatRowAcceptance.defects(row: row, tiles: rendered, scale: scale)
            #expect(problems.isEmpty, "scale=\(scale): \(problems)")
            let track = try #require(rendered.first { $0.id == "Track" })
            #expect(track.valueFrame.width < PackSurfaceStatRowAcceptance.valueLine(long, scale: scale).width - 1)
            #expect(try PackSurfaceStatRowAcceptance.cutNameDefect(track, in: host) == nil, "scale=\(scale)")
            #expect(track.frame.minX >= row.minX - 0.5 && track.frame.maxX <= row.maxX + 0.5, "scale=\(scale): \(track.frame)")
        }
    }

    @Test func aNameCutAtItsEndIsReported() {
        let name = PackSurfaceStatRowAcceptance.longTrackName
        #expect(PackSurfaceStatRowAcceptance.cutNameDefect(shown: "claude-mouse…master.mp3", value: name) == nil)
        #expect(PackSurfaceStatRowAcceptance.cutNameDefect(shown: "claude-mouse-owner-ses…", value: name) != nil)
        #expect(PackSurfaceStatRowAcceptance.cutNameDefect(shown: "…extended-final-master.mp3", value: name) != nil)
    }

    private func render(_ tiles: [StatTile], width: CGFloat, scale: Double)
        throws -> (CGRect, [PackSurfaceStatRowAcceptance.Tile], NSView) {
        let host = NSHostingView(rootView: StatRow(tiles: tiles)
            .environment(\.interfaceScale, scale)
            .environment(\.pipelineAcceptanceProbes, true)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .background(AppTheme.Background.surfaceColor))
        host.setFrameSize(.init(width: width, height: AppTheme.Window.projectMin.height))
        host.layoutSubtreeIfNeeded()
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rendered = PackSurfaceStatRowAcceptance.tiles(in: host)
        try #require(rendered.count == tiles.count)
        let row = try #require(PackSurfaceStatRowAcceptance.row(in: host))
        return (row, rendered, host)
    }
}
