import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Media search results layout", .serialized)
@MainActor
struct MediaSearchLayoutTests {
    @Test func alwaysVisibleScrollersTakeNoWidthFromTheResultGrid() throws {
        let editor = EditorViewModel(agentService: AgentService(refreshBackendStatusOnInit: false))
        editor.mediaAssets = (1...24).map {
            MediaAsset(id: "clip-\($0)", url: URL(fileURLWithPath: "/missing/clip-\($0).png"), type: .image, name: "Clip \($0)", duration: 5)
        }
        editor.mediaBrowserState(for: .edit).searchQuery = "clip"
        let size = NSSize(width: 280, height: 400)
        let host = NSHostingView(rootView: MediaTab(workspace: .edit).environment(editor).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let results = try #require(scrollViews(in: host).first {
            ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1
        })
        results.scrollerStyle = .legacy
        results.tile()
        #expect(results.contentView.frame.width == results.bounds.width)
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
    }
}
