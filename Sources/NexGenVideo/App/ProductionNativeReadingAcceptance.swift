import AppKit
import NexGenEngine

@MainActor
enum ProductionNativeReadingAcceptance {
    static func read(_ id: String, expected: String, driver: ProductionVisualSourcesDriver) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        let window = driver.window
        try await driver.wait("locate readable text " + id) { driver.text(id, in: window) == expected }
        guard let root = window.contentView, let view = WorkspaceUIAcceptance.findProbe(in: root, identifier: id) else {
            throw GateBlocked("The actual text view disappeared: " + id)
        }
        var ancestor = view.superview
        var scroll: NSScrollView?
        while let current = ancestor {
            if let candidate = current as? NSScrollView { scroll = candidate; break }
            ancestor = current.superview
        }
        guard let scroll else {
            try await driver.reveal(id, in: window, transaction: transaction)
            try driver.visible([id], in: window)
            try driver.capture("read-direction", target: window)
            try driver.record("complete compiled direction inspected", fields: ["id": id,
                "textSHA256": FileDigest.sha256(of: Data(expected.utf8)), "height": view.bounds.height,
                "coveredHeight": view.bounds.height, "visiblePages": 1])
            return
        }
        root.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        var ranges: [ClosedRange<CGFloat>] = []
        var didReachTop = false
        let expectedHeight = view.bounds.height
        let viewport = clip.bounds.intersection(root.convert(root.bounds, to: clip))
        let page = floor(viewport.height / 2)
        let documentHeight = scroll.documentView?.bounds.height ?? 0
        guard expectedHeight.isFinite, documentHeight.isFinite, page.isFinite,
              expectedHeight > 0, documentHeight >= expectedHeight, page >= 1, page <= CGFloat(Int32.max),
              view.bounds.width <= viewport.width else {
            throw GateBlocked("The compiled direction has no readable horizontal layout.")
        }
        // A synthetic wheel unit travels several points and keeps scrolling until the gesture ends, so each step is calibrated and settled.
        let steps = ceil(2 * (documentHeight + expectedHeight) / page) + 8
        guard steps < CGFloat(Int.max) else { throw GateBlocked("The compiled direction has invalid scroll geometry.") }
        var response: ProductionVisualSourcesDriver.WheelResponse?
        var wheelCap = Int32.max
        for step in 0..<Int(steps) {
            root.layoutSubtreeIfNeeded()
            guard driver.text(id, in: window) == expected, view.bounds.height == expectedHeight else {
                throw GateBlocked("The compiled direction changed while reading its visible pages.")
            }
            let frame = view.convert(view.bounds, to: clip)
            let windowClip = root.convert(root.bounds, to: clip)
            let visible = frame.intersection(clip.bounds).intersection(windowClip)
            var unreadAbove = false
            if !visible.isEmpty && visible.width >= frame.width - 1 {
                let portion = view.convert(visible, from: clip)
                let first = view.isFlipped ? portion.minY : expectedHeight - portion.maxY
                let last = view.isFlipped ? portion.maxY : expectedHeight - portion.minY
                if first <= 1 { didReachTop = true }
                if didReachTop {
                    ranges.append(max(0, first)...min(expectedHeight, last))
                    try driver.capture("direction-page-\(step)", target: window)
                    var covered: CGFloat = 0
                    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                        guard range.lowerBound <= covered + 1 else { break }
                        covered = max(covered, range.upperBound)
                    }
                    if covered >= expectedHeight - 1 {
                        try driver.record("complete compiled direction inspected", fields: ["id": id,
                            "textSHA256": FileDigest.sha256(of: Data(expected.utf8)), "height": expectedHeight,
                            "coveredHeight": covered, "visiblePages": ranges.count])
                        return
                    }
                    unreadAbove = first > covered + 1
                }
            }
            // A settled wheel step can still overshoot a viewport, so reading returns to the first unread line.
            let targetBelow = clip.isFlipped ? frame.minY >= clip.bounds.maxY : frame.maxY <= clip.bounds.minY
            let targetAbove = clip.isFlipped ? frame.maxY <= clip.bounds.minY : frame.minY >= clip.bounds.maxY
            let down = targetBelow || (didReachTop && !targetAbove && !unreadAbove)
            let calibrated = ProductionVisualSourcesDriver.revealWheelDelta(distance: clip.isFlipped == down ? page : -page,
                flipped: clip.isFlipped, viewport: viewport.height, prior: response)
            let delta = calibrated.signum() * min(abs(calibrated), wheelCap)
            guard let screen = NSScreen.screens.first else { throw GateBlocked("The native screen is unavailable.") }
            let local = NSPoint(x: scroll.visibleRect.midX, y: scroll.visibleRect.midY)
            guard window.isKeyWindow, scroll.window === window, !scroll.isHiddenOrHasHiddenAncestor,
                  !scroll.visibleRect.isEmpty, let hit = root.hitTest(scroll.convert(local, to: root.superview)),
                  hit === scroll || hit.isDescendant(of: scroll) else {
                throw GateBlocked("The compiled direction wheel target is clipped or covered.")
            }
            let point = window.convertPoint(toScreen: scroll.convert(local, to: nil))
            let location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
            try await movePointer(to: location, window: window, driver: driver, transaction: transaction)
            let before = clip.bounds.origin
            @MainActor final class ScrollCompletion { var armed = false; var ended = false }
            let completion = ScrollCompletion()
            let observer = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveScrollNotification,
                object: scroll, queue: .main) { _ in MainActor.assumeIsolated { if completion.armed { completion.ended = true } } }
            defer { NotificationCenter.default.removeObserver(observer) }
            completion.armed = true
            for event in try HangDiagnosticReplay.scrollGestureEvents(delta: delta,
                location: location) {
                guard let cg = event.cgEvent else { throw GateBlocked("The native text wheel event is unavailable.") }
                cg.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(20))
            }
            try await driver.wait("actual compiled direction wheel delivery") { clip.bounds.origin != before }
            var settled = clip.bounds.origin
            var stableSince = ProcessInfo.processInfo.systemUptime
            do {
                try await driver.wait("compiled direction wheel ended", seconds: 5) {
                    let now = ProcessInfo.processInfo.systemUptime
                    guard clip.bounds.origin == settled else {
                        settled = clip.bounds.origin
                        stableSince = now
                        return false
                    }
                    return completion.ended && now - stableSince >= 0.25
                }
            } catch {
                try? driver.record("compiled direction wheel did not settle", fields: ["id": id, "delta": delta,
                    "before": [before.x, before.y], "after": [clip.bounds.origin.x, clip.bounds.origin.y],
                    "nativeScrollEnded": completion.ended])
                throw error
            }
            // Wheel travel grows faster than its delta, so a fling past a viewport caps later steps at half its delta.
            if abs(clip.bounds.minY - before.y) > viewport.height { wheelCap = max(1, abs(delta) / 2) }
            response = ProductionVisualSourcesDriver.WheelResponse(delta: delta, displacement: clip.bounds.minY - before.y)
            try driver.record("compiled direction wheel", fields: ["id": id, "delta": delta,
                "before": [before.x, before.y], "after": [clip.bounds.origin.x, clip.bounds.origin.y],
                "nativeScrollEnded": completion.ended,
                "documentHeight": documentHeight, "viewportHeight": viewport.height, "targetHeight": expectedHeight])
        }
        throw GateBlocked("Native wheel input did not expose every line of the compiled direction: " + id)
    }

    static func movePointer(to location: CGPoint, window: NSWindow, driver: ProductionVisualSourcesDriver,
                            transaction: UUID? = nil) async throws {
        let token = try transaction ?? NativeAcceptancePointer.claim()
        defer { if transaction == nil { NativeAcceptancePointer.release(token) } }
        try await NativeAcceptancePointer.move(to: location, window: window, token: token, seconds: 10) { value in
            try driver.record("native wheel pointer", fields: value)
        }
    }
}
