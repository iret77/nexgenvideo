import AVKit
import SwiftUI

struct NativeVideoPlayer: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = PageScrollingPlayerView(frame: .zero)
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard view.player !== player else { return }
        Self.releaseFocus(from: view)
        view.player = player
    }

    // Clearing the player here disables a focused AVKit control, and AppKit's key-view search then reads the dying SwiftUI graph.
    static func dismantleNSView(_ view: AVPlayerView, coordinator: Void) {
        releaseFocus(from: view)
    }

    // A player change disables AVKit controls; a focused one would start a key-view search inside a SwiftUI graph update.
    private static func releaseFocus(from view: AVPlayerView) {
        guard let window = view.window, let focused = window.firstResponder as? NSView, focused.isDescendant(of: view) else { return }
        window.makeFirstResponder(nil)
    }
}

// AVPlayerView takes wheel events for scrubbing, which stopped a scrolling page under the pointer.
final class PageScrollingPlayerView: AVPlayerView {
    private var wheelRouting = PlayerWheelRouting()

    override func scrollWheel(with event: NSEvent) {
        guard let page = enclosingScrollView,
              wheelRouting.scrollsPage(phase: event.phase, momentumPhase: event.momentumPhase,
                  deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
        else {
            super.scrollWheel(with: event)
            return
        }
        page.scrollWheel(with: event)
    }
}

/// Vertical wheel input scrolls the page; a trackpad gesture and its momentum keep the axis the gesture started with.
struct PlayerWheelRouting {
    private var gestureScrollsPage: Bool?

    mutating func scrollsPage(phase: NSEvent.Phase, momentumPhase: NSEvent.Phase, deltaX: CGFloat, deltaY: CGFloat) -> Bool {
        let vertical = abs(deltaY) >= abs(deltaX)
        if !momentumPhase.isEmpty {
            let scrollsPage = gestureScrollsPage ?? vertical
            if momentumPhase.contains(.ended) || momentumPhase.contains(.cancelled) { gestureScrollsPage = nil }
            return scrollsPage
        }
        guard !phase.isEmpty else { return vertical }
        if phase.contains(.mayBegin) || phase.contains(.began) { gestureScrollsPage = nil }
        if gestureScrollsPage == nil, deltaX != 0 || deltaY != 0 { gestureScrollsPage = vertical }
        let scrollsPage = gestureScrollsPage ?? true
        // An ended gesture keeps its axis for the momentum events that follow lift-off.
        if phase.contains(.cancelled) { gestureScrollsPage = nil }
        return scrollsPage
    }
}
