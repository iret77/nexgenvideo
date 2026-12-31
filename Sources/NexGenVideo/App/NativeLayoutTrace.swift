import AppKit
import os

/// The latest updates and sizes of the acceptance probes. A stalled main thread that keeps adding entries shows which
/// view never settles; one that adds none loops inside the framework.
enum NativeLayoutTrace {
    struct Entry: Sendable {
        let uptime: TimeInterval
        let kind: String
        let id: String
        let size: CGSize?
    }

    struct Reading: Sendable {
        var total = 0
        var entries: [Entry] = []
        var views: [[String]] = []
    }

    private struct State: Sendable {
        var active = false
        var total = 0
        var ring: [Entry] = []
        var sinceServed = 0
        var views: [[String]] = []
    }

    private static let capacity = 512
    /// Far more measurements than one turn of the main queue needs.
    private static let runaway = 5_000
    private static let viewCaptures = 12
    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func start() { state.withLock { $0.active = true } }

    static func note(_ kind: String, id: String, size: CGSize? = nil) {
        let uptime = ProcessInfo.processInfo.systemUptime
        state.withLock { current in
            guard current.active else { return }
            let entry = Entry(uptime: uptime, kind: kind, id: id, size: size)
            if current.ring.count < capacity { current.ring.append(entry) } else { current.ring[current.total % capacity] = entry }
            current.total += 1
            current.sinceServed += 1
        }
    }

    /// The main queue served work, so the layout before it settled.
    static func served() { state.withLock { $0.sinceServed = 0 } }

    /// In a layout that never settles, records the scroll views and pending layout of consecutive measurements: what
    /// differs between them is what keeps it running.
    @MainActor
    static func captureRunawayViews() {
        guard state.withLock({ $0.active && $0.sinceServed > runaway && $0.views.count < viewCaptures }) else { return }
        let lines = NSApplication.shared.windows.filter { $0.isVisible }.flatMap { window -> [String] in
            let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            return ["window \(window.windowNumber) constraints=\(window.contentView?.needsUpdateConstraints ?? false) responder=\(responder)"]
                + (window.contentView.map { describe($0) } ?? [])
        }
        state.withLock { $0.views.append(lines) }
    }

    @MainActor
    private static func describe(_ view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        var lines: [String] = []
        if let scroll = view as? NSScrollView {
            let bar = scroll.verticalScroller.map { !$0.isHidden && $0.superview != nil } ?? false
            lines.append("scroll \(scroll.convert(scroll.bounds, to: nil)) clip=\(scroll.contentView.bounds.size) "
                + "document=\(scroll.documentView?.frame.size ?? .zero) legacy=\(scroll.scrollerStyle == .legacy) bar=\(bar)")
        }
        if view.needsLayout || view.needsUpdateConstraints {
            lines.append("pending \(type(of: view)) \(view.frame) layout=\(view.needsLayout) constraints=\(view.needsUpdateConstraints)")
        }
        return lines + view.subviews.flatMap { describe($0) }
    }

    /// Oldest entry first.
    static func read() -> Reading {
        state.withLock { current in
            let start = current.ring.count < capacity ? 0 : current.total % capacity
            return Reading(total: current.total, entries: Array(current.ring[start...] + current.ring[..<start]),
                           views: current.views)
        }
    }
}
