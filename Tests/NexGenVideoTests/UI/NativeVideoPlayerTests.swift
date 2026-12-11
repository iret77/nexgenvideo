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
    private func route(_ events: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)]) -> [Bool] {
        var routing = PlayerWheelRouting()
        return events.map { routing.scrollsPage(phase: $0.0, momentumPhase: $0.1, deltaX: $0.2, deltaY: $0.3) }
    }

    @Test func wheelStepsScrollThePageUnlessTheyAreHorizontal() {
        #expect(route([([], [], 0, -3), ([], [], 4, 1)]) == [true, false])
    }

    @Test func aTrackpadGestureKeepsTheAxisItStartedWith() {
        let vertical: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [
            (.mayBegin, [], 0, 0), (.began, [], 1, -6), (.changed, [], 5, -1), (.ended, [], 0, 0)]
        let horizontal: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [
            (.began, [], 6, 1), (.changed, [], 1, -5), (.ended, [], 0, 0)]
        let wheel: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [([], [], 0, -2)]
        #expect(route(vertical + horizontal + wheel) == [true, true, true, true, false, false, false, true])
    }

    @Test func momentumAfterHorizontalScrubbingKeepsScrubbing() {
        let horizontal: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [
            (.began, [], 6, 1), (.changed, [], 4, -1), (.ended, [], 0, 0)]
        let momentum: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [
            ([], .began, 1, -3), ([], .changed, 0, -2), ([], .ended, 0, 0)]
        let wheel: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [([], [], 0, -2)]
        #expect(route(horizontal + momentum + wheel) == [false, false, false, false, false, false, true])
    }

    @Test func momentumAfterVerticalScrollingKeepsScrollingThePage() {
        let vertical: [(NSEvent.Phase, NSEvent.Phase, CGFloat, CGFloat)] = [
            (.began, [], 0, -6), (.ended, [], 0, 0), ([], .began, 3, -1), ([], .ended, 0, 0)]
        #expect(route(vertical) == [true, true, true, true])
    }
}
