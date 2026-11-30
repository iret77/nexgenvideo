import AVKit
import SwiftUI

struct NativeVideoPlayer: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(frame: .zero)
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    // Clearing the player here disables a focused AVKit control, and AppKit's key-view search then reads the dying SwiftUI graph.
    static func dismantleNSView(_ view: AVPlayerView, coordinator: Void) {
        guard let window = view.window, let focused = window.firstResponder as? NSView, focused.isDescendant(of: view) else { return }
        window.makeFirstResponder(nil)
    }
}
