import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

@Suite("Steady scroll content width", .serialized)
@MainActor
struct SteadyWidthScrollViewTests {
    // At 300 pt the picture is 169 pt high, so only the lower view needs its scroll bar.
    @Test func aScrollBarThatTakesSpaceDoesNotResizeThePicture() throws {
        let scrolling = try pictureWidth(viewportHeight: 120)
        let fitting = try pictureWidth(viewportHeight: 240)
        #expect(scrolling.barTakesSpace)
        #expect(!fitting.barTakesSpace)
        #expect(scrolling.width > 0)
        #expect(scrolling.width == fitting.width)
    }

    private func pictureWidth(viewportHeight: CGFloat) throws -> (width: CGFloat, barTakesSpace: Bool) {
        let size = NSSize(width: 300, height: viewportHeight)
        let host = NSHostingView(rootView: SteadyWidthScrollView {
            WidthMarker().aspectRatio(AppTheme.MediaPanel.thumbnailAspect, contentMode: .fit)
        }.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        settle(host)
        let scroll = try #require(all(NSScrollView.self, in: host).first)
        scroll.scrollerStyle = .legacy
        scroll.tile()
        settle(host)
        let marker = try #require(all(MarkerView.self, in: host).first)
        return (marker.frame.width, scroll.contentView.frame.width < scroll.bounds.width)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
    }

    private func all<Found: NSView>(_ type: Found.Type, in view: NSView) -> [Found] {
        view.subviews.flatMap { (($0 as? Found).map { [$0] } ?? []) + all(type, in: $0) }
    }

    private final class MarkerView: NSView {}

    private struct WidthMarker: NSViewRepresentable {
        func makeNSView(context: Context) -> MarkerView { MarkerView() }
        func updateNSView(_ nsView: MarkerView, context: Context) {}
    }
}
