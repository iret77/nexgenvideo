import AppKit
import AVKit
import Testing
@testable import NexGenVideo

@Suite("Native video player teardown")
@MainActor
struct NativeVideoPlayerTests {
    private final class FocusableControl: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    @Test func teardownReleasesFocusWithoutClearingThePlayer() throws {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 320, height: 180),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let player = AVPlayer()
        let view = AVPlayerView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        view.player = player
        let control = FocusableControl(frame: NSRect(x: 10, y: 10, width: 40, height: 20))
        view.addSubview(control)
        window.contentView = view
        try #require(window.makeFirstResponder(control))
        NativeVideoPlayer.dismantleNSView(view, coordinator: ())
        #expect(window.firstResponder === window)
        #expect(view.player === player)
    }
}
