import AppKit
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Timeline lanes stay inside the timeline area")
struct TimelineColumnsLayoutTests {
    @Test func lanesEndAtTheTrailingEdgeAfterEveryResize() {
        let header = NSView(), lanes = NSScrollView(), divider = NSView()
        let columns = TimelineColumnsView(header: header, lanes: lanes, divider: divider)
        for size in [NSSize(width: 960, height: 200), NSSize(width: 700, height: 140), NSSize(width: 1400, height: 320)] {
            columns.setFrameSize(size)
            #expect(header.frame == NSRect(x: 0, y: 0, width: AppTheme.Layout.trackHeaderWidth, height: size.height))
            #expect(lanes.frame == NSRect(x: AppTheme.Layout.trackHeaderWidth, y: 0,
                                          width: size.width - AppTheme.Layout.trackHeaderWidth, height: size.height))
            #expect(divider.frame.maxX == lanes.frame.minX)
            #expect(divider.frame.height == size.height)
        }
    }

    @Test func fitAllZoomUsesTheWholeLaneWidth() {
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        editor.timeline = Fixtures.timeline(tracks: [Fixtures.audioTrack(clips: [Fixtures.clip(mediaType: .audio, start: 0, duration: 6_000)])])
        editor.timelineVisibleWidth = 842
        #expect(editor.minZoomScale == 842 / (6_000 * Zoom.fitAllBuffer))
    }
}
