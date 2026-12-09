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

@Suite("Embedded player wheel routing")
struct PlayerWheelRoutingTests {
    private func route(_ events: [(NSEvent.Phase, CGFloat, CGFloat)]) -> [Bool] {
        var routing = PlayerWheelRouting()
        return events.map { routing.scrollsPage(phase: $0.0, deltaX: $0.1, deltaY: $0.2) }
    }

    @Test func wheelStepsScrollThePageUnlessTheyAreHorizontal() {
        #expect(route([([], 0, -3), ([], 4, 1)]) == [true, false])
    }

    @Test func aTrackpadGestureKeepsTheAxisItStartedWith() {
        let vertical: [(NSEvent.Phase, CGFloat, CGFloat)] = [(.mayBegin, 0, 0), (.began, 1, -6), (.changed, 5, -1), (.ended, 0, 0)]
        let horizontal: [(NSEvent.Phase, CGFloat, CGFloat)] = [(.began, 6, 1), (.changed, 1, -5), (.ended, 0, 0)]
        let momentum: [(NSEvent.Phase, CGFloat, CGFloat)] = [([], 0, -2)]
        #expect(route(vertical + horizontal + momentum) == [true, true, true, true, false, false, false, true])
    }
}
