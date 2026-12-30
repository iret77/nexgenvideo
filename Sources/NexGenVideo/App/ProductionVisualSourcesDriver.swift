import AppKit
import ApplicationServices
import AVKit
import NexGenEngine
import SwiftUI

@MainActor
final class ProductionVisualSourcesDriver {
    enum LocalButtonTarget: Equatable {
        case button
        case buttonOrGestureSurface
        case hoveredButton
        case hoveredPublicButton
        case hoveredGestureSurface
    }

    private(set) var window: NSWindow
    let output: URL
    let name: String
    private(set) var interactions: [[String: Any]] = []
    private(set) var screenshots: [String] = []
    private(set) var stage = "start" {
        didSet { NativeAcceptanceStallGuard.enter(stage: stage) }
    }
    private var latestField: [String: Any] = [:]
    private var accessibilityFailure: String?
    var settleLimit = NativeInputSettling.limitSeconds
    // Bounds all re-approaches of one click together, including the settles and waits between them.
    var reapproachLimit = NativeAcceptancePointer.reapproachLimitSeconds
    // A window may render from an injected defaults store instead of the standard one.
    var interfaceScale: @MainActor () -> Double = {
        AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey))
    }

    init(window: NSWindow, output: URL, name: String) {
        self.window = window; self.output = output; self.name = name
    }

    /// Continues the same evidence in the window of the reopened project.
    func follow(_ reopened: NSWindow) { window = reopened }

    func wait(_ label: String, seconds: Double = 10, _ ready: () -> Bool) async throws {
        stage = label
        try persist()
        let start = ProcessInfo.processInfo.systemUptime, deadline = start + seconds * NativeAcceptancePatience.factor
        // Long waits are logged so case durations can be attributed per step.
        defer {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if elapsed >= 2 { FileHandle.standardError.write(Data("[acceptance-wait] \(String(format: "%.1f", elapsed))s \(label)\n".utf8)) }
        }
        while ProcessInfo.processInfo.systemUptime < deadline {
            let polled = ProcessInfo.processInfo.systemUptime
            if ready() { return }
            try await Self.pollPause(after: ProcessInfo.processInfo.systemUptime - polled)
        }
        guard ready() else { throw GateBlocked("Native visual sources: " + label + "; " + diagnostic()) }
    }

    // The next poll follows after at least as long as the last one took, and never later than the former fixed 50 ms.
    private static func pollPause(after cost: TimeInterval) async throws {
        try await Task.sleep(for: .milliseconds(Int((min(0.05, max(0.015, cost)) * 1000).rounded(.up))))
    }

    func waitForPresentation(of window: NSWindow, control id: String? = nil, requiredViewport: NSSize? = nil,
                             ready: () -> Bool = { true }) async throws {
        var previous: [NSRect] = []
        var previousRoot: NSView?, previousControl: NSView?
        var previousClips: [NativeAcceptancePointer.ClipGeometry] = []
        var previousNumber = -1, samples = 0
        var stableSince = 0.0, stableFor = 0.0
        try await wait(requiredViewport == nil ? "native window presentation" : "minimum scene viewport") {
            guard ready(), window.isVisible, let root = window.contentView, root.window === window,
                  requiredViewport.map({ $0 == root.bounds.size }) ?? true,
                  let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]] else {
                samples = 0
                return false
            }
            let number = window.windowNumber
            let owned = rows.filter {
                ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == number
                    && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ProcessInfo.processInfo.processIdentifier
            }
            guard owned.count == 1, let raw = owned[0][kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else {
                samples = 0
                return false
            }
            let control = id.flatMap { self.probe($0, in: window) }
            var geometry = [window.frame, root.bounds, bounds]
            if id != nil {
                guard let control, control.window === window, !control.isHiddenOrHasHiddenAncestor else {
                    samples = 0
                    return false
                }
                geometry.append(control.convert(control.bounds, to: root))
            }
            guard geometry.allSatisfy({ frame in
                [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) && frame.width > 0 && frame.height > 0
            }) else {
                samples = 0
                return false
            }
            let clips = control.map { NativeAcceptancePointer.ClipGeometry.ancestors(of: $0) } ?? []
            let now = ProcessInfo.processInfo.systemUptime
            if samples == 0 || clips != previousClips || previousNumber != number || previousRoot !== root || previousControl !== control || previous != geometry {
                previous = geometry
                previousNumber = number
                previousRoot = root
                previousControl = control
                previousClips = clips
                stableSince = now
                samples = 1
                return false
            }
            samples += 1
            stableFor = now - stableSince
            return stableFor >= 0.25
        }
        var fields: [String: Any] = ["window": previousNumber, "windowFrame": rect(previous[0]),
            "viewport": rect(previous[1]), "cgWindowBounds": rect(previous[2]), "stableSeconds": stableFor, "samples": samples]
        if let id {
            fields["control"] = id
            fields["controlFrame"] = rect(previous[3])
            fields["clippingAncestors"] = previousClips.map(\.evidence)
        }
        try record(requiredViewport == nil ? "native window presentation stable" : "native scene viewport stable", fields: fields)
    }

    /// Waits until this app's windows over the target, the window at the input point and the target's layout are settled.
    /// Permanent covers, inactive windows and lasting clipping end the wait and are left to the binding guards.
    @discardableResult
    func settle(_ id: String?, in target: NSWindow, fraction: NSPoint = NSPoint(x: 0.5, y: 0.5), at point: NSPoint? = nil,
                transaction: UUID? = nil, prepare: () throws -> Void = {}, ready: (() -> Bool)? = nil) async throws -> [String: Any] {
        let label = id ?? "window " + String(target.windowNumber)
        let outer = stage
        stage = "settle " + label
        try persist()
        try prepare()
        let began = ProcessInfo.processInfo.systemUptime
        var deadline = began + settleLimit
        var settling = NativeInputSettling()
        var reveals: [[String: Any]] = []
        // Time spent sampling, so the settle can be attributed to the driver or to the app.
        var sampleSeconds = 0.0
        func sampled() -> NativeInputSettling.Sample {
            let start = ProcessInfo.processInfo.systemUptime
            defer { sampleSeconds += ProcessInfo.processInfo.systemUptime - start }
            return settleSample(id, in: target, fraction: fraction, at: point)
        }
        var polled = ProcessInfo.processInfo.systemUptime
        var sample = sampled()
        var verdict = "", lastWait = ""
        func evidence() -> [String: Any] {
            var value: [String: Any] = ["id": label, "window": target.windowNumber, "verdict": verdict, "lastWait": lastWait,
                "waitedSeconds": ProcessInfo.processInfo.systemUptime - began, "samples": settling.samples,
                "sampleSeconds": sampleSeconds,
                "stableSeconds": settling.stableFor, "changes": settling.changes, "reveals": reveals]
            if verdict != "settled" || settling.changes > 0 || !reveals.isEmpty {
                value["transitions"] = settling.transitions
                value["final"] = sample.evidence
            }
            return value
        }
        while verdict.isEmpty {
            let now = ProcessInfo.processInfo.systemUptime
            switch settling.observe(sample, at: now) {
            case .settled:
                if ready?() ?? true { verdict = "settled" } else if now >= deadline { verdict = "unready" } else { lastWait = "target readiness" }
            case .reveal:
                if let id, reveals.count < NativeInputSettling.revealLimit {
                    reveals.append(["uptime": now, "sample": sample.evidence])
                    try await reveal(id, in: target, transaction: transaction)
                    // Scrolling is input, not waiting; the wait budget resumes after it.
                    deadline += ProcessInfo.processInfo.systemUptime - now
                    stage = "settle " + label
                    try prepare()
                    settling.reset()
                    polled = ProcessInfo.processInfo.systemUptime
                    sample = sampled()
                    continue
                }
                verdict = "clipped"
            case .covered: verdict = "covered"
            case .inactive: verdict = "inactive"
            case .missing: verdict = "missing"
            case .wait(let reason):
                lastWait = reason
                if now >= deadline {
                    guard reason == NativeInputSettling.leavingCover else {
                        try record("native input target did not settle", fields: evidence())
                        throw GateBlocked("The native input target did not settle: " + label)
                    }
                    verdict = "covered"
                }
            }
            if verdict.isEmpty {
                try await Self.pollPause(after: ProcessInfo.processInfo.systemUptime - polled)
                polled = ProcessInfo.processInfo.systemUptime
                sample = sampled()
            }
        }
        stage = outer
        return evidence()
    }

    private func refused<T>(_ settled: [String: Any], _ id: String, _ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            try? record("native input target refused", fields: ["id": id, "error": String(describing: error), "settle": settled])
            throw error
        }
    }

    private func settleSample(_ id: String?, in target: NSWindow, fraction: NSPoint, at fixed: NSPoint?) -> NativeInputSettling.Sample {
        var sample = NativeInputSettling.Sample()
        sample.targetWindow = target.windowNumber
        sample.targetFrame = target.frame
        sample.targetActive = NSApp.isActive && target.isVisible && target.isKeyWindow
        sample.probeExpected = id != nil
        var point = fixed
        if let id, let root = target.contentView {
            root.layoutSubtreeIfNeeded()
            if let view = probe(id, in: target), view.window === target {
                sample.probe = ObjectIdentifier(view)
                sample.geometry = [root.bounds, view.convert(view.bounds, to: root)]
                    + NativeAcceptancePointer.ClipGeometry.ancestors(of: view).flatMap { [$0.bounds, $0.probeFrame, $0.documentFrame ?? .null] }
                sample.clipped = !fullyVisible(view, root: root)
                if point == nil {
                    let local = NSPoint(x: view.bounds.minX + view.bounds.width * fraction.x,
                                        y: view.bounds.minY + view.bounds.height * fraction.y)
                    point = target.convertPoint(toScreen: view.convert(local, to: nil))
                }
            }
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        let own = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
        func number(_ row: [String: Any]) -> Int? { (row[kCGWindowNumber as String] as? NSNumber)?.intValue }
        func bounds(_ row: [String: Any]) -> CGRect? {
            (row[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        }
        if let point, [point.x, point.y].allSatisfy(\.isFinite) {
            let covering = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            sample.pointWindow = covering
            sample.pointWindowOwned = own.contains { number($0) == covering }
        }
        if let targetBounds = own.first(where: { number($0) == target.windowNumber }).flatMap(bounds) {
            sample.windows = own.compactMap { row -> NativeInputSettling.Window? in
                guard let listed = number(row), let frame = bounds(row), frame.intersects(targetBounds) else { return nil }
                let window = NSApp.window(withWindowNumber: listed)
                // A dismissed sheet stays on screen, detached from its parent, until its animation ends.
                let leaving = listed != target.windowNumber && window.map {
                    !$0.isVisible || ($0.isSheet && $0.sheetParent?.attachedSheet !== $0)
                } == true
                return NativeInputSettling.Window(number: listed, bounds: frame, alpha: (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? -1,
                             leaving: leaving)
            }
        }
        return sample
    }

    func text(_ id: String, in target: NSWindow) -> String? { WorkspaceUIAcceptance.probeText(identifier: id, in: target) }
    func state(_ id: String, in target: NSWindow) -> Bool? {
        (probe(id, in: target) as? AppRelaunchClickProbeView)?.acceptanceState
    }

    func requireUnconflictedShotPlanningRow(_ shotID: String, in target: NSWindow) async throws {
        let reload = "shot-planning.reload." + shotID
        try await wait("Shot Planning row settled " + shotID, seconds: 30) {
            self.state("shot-planning.source-mode." + shotID, in: target) == true || self.probe(reload, in: target) != nil
        }
        guard probe(reload, in: target) == nil else {
            throw GateBlocked("Shot Planning asks to reload a shot that has no local edits: " + shotID)
        }
    }

    enum ShotPlanningSection: String { case camera, references }

    /// Opens the section of a Shot Planning row that holds `control`; choosing footage may already have opened it.
    func openShotPlanningSection(_ section: ShotPlanningSection, control: String, shotID: String, in target: NSWindow) async throws {
        let id = "shot-planning.\(section.rawValue).disclosure." + shotID
        try await wait("Shot Planning section " + id) { self.text(id, in: target) != nil }
        guard text(id, in: target) == "collapsed" else { return }
        try await ProductionNativeDisclosureAcceptance.toggle(id, content: control + shotID, expanded: true, driver: self, in: target)
    }

    func sheet(_ id: String, parent: NSWindow? = nil, waitForControl: Bool = false) async throws -> NSWindow {
        let parent = parent ?? window
        try await wait("open sheet " + id) {
            guard let sheet = parent.attachedSheet else { return false }
            return sheet.isKeyWindow && self.probe(id, in: sheet) != nil
        }
        guard let result = parent.attachedSheet else { throw GateBlocked("The native sheet disappeared.") }
        // Pointer targets bind the window-server bounds, which keep moving until the sheet animation ends.
        try await waitForPresentation(of: result, control: waitForControl ? id : nil) {
            parent.attachedSheet === result && result.isKeyWindow
        }
        guard parent.attachedSheet === result, result.isKeyWindow else { throw GateBlocked("The native sheet changed during presentation.") }
        return result
    }

    func visible(_ ids: [String], in target: NSWindow) throws {
        guard target.isVisible, target.isKeyWindow, let root = target.contentView else {
            throw GateBlocked("The native window is not active.")
        }
        var frames: [NSRect] = []
        for id in ids {
            guard let view = probe(id, in: target), fullyVisible(view, root: root) else {
                throw GateBlocked("The complete control is clipped or missing: " + id)
            }
            let frame = view.convert(view.bounds, to: root)
            guard frames.allSatisfy({ !$0.intersects(frame) }) else { throw GateBlocked("Native controls overlap: " + id) }
            frames.append(frame)
        }
        interactions.append(["kind": "visible-group", "ids": ids, "window": target.windowNumber,
            "frames": frames.map(rect), "viewport": rect(root.bounds)])
        try persist()
    }

    struct WheelResponse {
        let delta: Int32
        let displacement: CGFloat
    }

    static func ownsWheelHit(_ hit: NSView, scroll: NSScrollView) -> Bool {
        // An embedded player consumes wheel events instead of passing them to the page scroll.
        var view: NSView? = hit
        while let current = view, current !== scroll {
            if current is AVPlayerView { return false }
            view = current.superview
        }
        return (hit as? NSScrollView ?? hit.enclosingScrollView) === scroll
    }

    private func ownsWheel(at point: NSPoint, clip: NSClipView, scroll: NSScrollView, root: NSView, window: NSWindow) -> Bool {
        guard window.isKeyWindow, clip.bounds.contains(point), clip.visibleRect.contains(point),
              let hit = root.hitTest(clip.convert(point, to: root.superview)) else { return false }
        return Self.ownsWheelHit(hit, scroll: scroll)
    }

    // An embedded player takes the wheel once scrolling carries it under the pointer, so a point whose path misses every player wins.
    private func exposedWheelPoint(in clip: NSClipView, scroll: NSScrollView, root: NSView, window: NSWindow,
                                   travel: CGFloat = 0, horizontal: Bool = false) -> NSPoint? {
        let owned = wheelCandidates(in: clip).lazy.filter { self.ownsWheel(at: $0, clip: clip, scroll: scroll, root: root, window: window) }
        func marginPoint() -> NSPoint? {
            wheelMarginCandidates(in: clip).first { ownsWheel(at: $0, clip: clip, scroll: scroll, root: root, window: window) }
        }
        guard travel != 0 else { return owned.first ?? marginPoint() }
        let players = playerFrames(in: scroll, clip: clip)
        let sign: CGFloat = travel > 0 ? 1 : -1
        let reach = travel + sign * (horizontal ? clip.bounds.width : clip.bounds.height)
        func clear(_ point: NSPoint) -> Bool {
            let start = horizontal ? point.x : point.y
            let path = min(start, start + reach)...max(start, start + reach)
            // Only a player in line with the pointer can pass under it.
            return players.allSatisfy { frame in
                let inLine = horizontal ? (frame.minY...frame.maxY).contains(point.y) : (frame.minX...frame.maxX).contains(point.x)
                return !inLine || !path.overlaps(horizontal ? frame.minX...frame.maxX : frame.minY...frame.maxY)
            }
        }
        let beside = playerGapCandidates(in: clip, players: players, horizontal: horizontal).lazy
            .filter { self.ownsWheel(at: $0, clip: clip, scroll: scroll, root: root, window: window) }
        return owned.first(where: clear) ?? beside.first(where: clear) ?? owned.first ?? marginPoint()
    }

    // A player spanning every grid column still leaves the strips beside it as a path the player never crosses.
    private func playerGapCandidates(in clip: NSClipView, players: [NSRect], horizontal: Bool) -> [NSPoint] {
        let visible = clip.visibleRect
        let lower = horizontal ? visible.minY : visible.minX, upper = horizontal ? visible.maxY : visible.maxX
        var cursor = lower, gaps: [CGFloat] = []
        for (start, end) in players.map({ horizontal ? ($0.minY, $0.maxY) : ($0.minX, $0.maxX) }).sorted(by: { $0.0 < $1.0 })
        where cursor < upper {
            let stop = min(start, upper)
            if stop - cursor >= 2 { gaps.append((cursor + stop) / 2) }
            cursor = max(cursor, end)
        }
        if upper - cursor >= 2 { gaps.append((cursor + upper) / 2) }
        return Self.wheelRows.flatMap { fraction in gaps.map { gap in
            horizontal ? NSPoint(x: visible.minX + visible.width * fraction, y: gap)
                : NSPoint(x: gap, y: visible.minY + visible.height * fraction)
        } }
    }

    private func playerFrames(in scroll: NSScrollView, clip: NSClipView) -> [NSRect] {
        views(scroll).filter { $0 is AVPlayerView && !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: clip) }.filter {
            [$0.minX, $0.minY, $0.width, $0.height].allSatisfy(\.isFinite) && $0.width > 0 && $0.height > 0
        }
    }

    // Finer rows follow the coarse grid so a narrow strip beside a large embedded player is still found.
    private static let wheelColumns: [CGFloat] = [0.5, 0.25, 0.75, 0.1, 0.9]
    private static let wheelRows: [CGFloat] = wheelColumns + (1..<32).map { CGFloat($0) / 32 }.filter { !wheelColumns.contains($0) }

    private func wheelCandidates(in clip: NSClipView) -> [NSPoint] {
        let visible = clip.visibleRect
        return Self.wheelRows.flatMap { y in
            Self.wheelColumns.map { x in NSPoint(x: visible.minX + visible.width * x, y: visible.minY + visible.height * y) }
        }
    }

    // A nested horizontal strip may leave only the dialog's side padding for vertical scrolling.
    private func wheelMarginCandidates(in clip: NSClipView) -> [NSPoint] {
        let visible = clip.visibleRect
        let inset = AppTheme.Spacing.md / 2
        guard visible.width > 2 * inset else { return [] }
        return Self.wheelRows.flatMap { y in
            [visible.minX + inset, visible.maxX - inset].map { x in
                NSPoint(x: x, y: visible.minY + visible.height * y)
            }
        }
    }

    private func wheelCandidateEvidence(in clip: NSClipView, scroll: NSScrollView, root: NSView, window: NSWindow) -> [[String: Any]] {
        (wheelCandidates(in: clip) + wheelMarginCandidates(in: clip)).map { point in
            var fields: [String: Any] = ["point": [Double(point.x), Double(point.y)], "inBounds": clip.bounds.contains(point)]
            guard let hit = root.hitTest(clip.convert(point, to: root.superview)) else { fields["hit"] = NSNull(); return fields }
            var player = false
            var view: NSView? = hit
            while let current = view, current !== scroll { player = player || current is AVPlayerView; view = current.superview }
            let nearest = hit as? NSScrollView ?? hit.enclosingScrollView
            fields["hit"] = String(reflecting: type(of: hit))
            fields["hitFrame"] = rect(hit.convert(hit.bounds, to: root))
            fields["insideScroll"] = hit === scroll || hit.isDescendant(of: scroll)
            fields["scrollInsideHit"] = scroll.isDescendant(of: hit)
            fields["nearestScroll"] = nearest.map { ($0 === scroll ? "target" : String(reflecting: type(of: $0))) as Any } ?? NSNull()
            fields["playerAncestor"] = player
            fields["owns"] = Self.ownsWheelHit(hit, scroll: scroll)
            return fields
        }
    }

    static func revealWheelDelta(distance: CGFloat, flipped: Bool, viewport: CGFloat, prior: WheelResponse?) -> Int32 {
        let direction: Int32 = (distance > 0) == flipped ? -1 : 1
        // A synthetic wheel unit travels several points, so an uncalibrated step stays a fraction of the viewport.
        var limit = max(1, viewport / 8)
        var pointsPerUnit: CGFloat = 1
        if let prior {
            limit = 100
            pointsPerUnit = max(1, abs(prior.displacement / CGFloat(prior.delta)))
            if prior.delta.signum() != direction {
                limit = max(1, CGFloat(abs(prior.delta)) / 2)
            }
        }
        let magnitude = max(1, min(limit, abs(distance) / pointsPerUnit))
        return direction * Int32(magnitude.rounded(.down))
    }

    // Below, or further right in the same row of a grid.
    static func reads(_ first: NSRect, before second: NSRect, flipped: Bool) -> Bool {
        let shared = min(first.maxY, second.maxY) - max(first.minY, second.minY)
        if shared > min(first.height, second.height) / 2 { return first.minX < second.minX }
        return flipped ? first.minY < second.minY : first.maxY > second.maxY
    }

    private typealias ListRow = (position: Int, scroll: NSScrollView, frame: NSRect, visible: Bool)

    // Lazy rows need a wheel approach from a visible neighbour before reveal can measure the target.
    func realizeLazyControl(_ id: String, order: [String], in target: NSWindow, verifyOrder: Bool = false) async throws {
        guard let index = order.firstIndex(of: id), Set(order).count == order.count else {
            throw GateBlocked("Unknown or ambiguous list control: " + id)
        }
        // A wheel step keeps the clip moving after the row appears; callers measure only a settled list.
        func presented() async throws {
            try await waitForPresentation(of: target, control: id)
        }
        func realizedRows(_ root: NSView) -> [ListRow] {
            order.indices.compactMap { position -> ListRow? in
                guard let row = shownProbe(order[position], root: root, window: target),
                      let scroll = row.enclosingScrollView else { return nil }
                let frame = row.convert(row.bounds, to: scroll.contentView)
                return (position, scroll, frame, frame.intersects(scroll.contentView.visibleRect))
            }
        }
        func requireOrder(_ visible: [ListRow]) throws {
            guard verifyOrder, let flipped = visible.first?.scroll.contentView.isFlipped else { return }
            guard zip(visible, visible.dropFirst()).allSatisfy({ Self.reads($0.0.frame, before: $0.1.frame, flipped: flipped) }) else {
                try record("native list order differs", fields: ["id": id, "visible": visible.map { order[$0.position] },
                    "frames": visible.map { rect($0.frame) }, "flipped": flipped])
                throw GateBlocked("The native list shows its rows in a different order than expected: " + id)
            }
        }
        func arrived() async throws {
            try await presented()
            guard let root = target.contentView, let list = settledProbe(id, in: target)?.enclosingScrollView else { return }
            try requireOrder(realizedRows(root).filter { $0.visible && $0.scroll === list })
        }
        // Rows without a listed probe can fill the viewport; the last anchor's list and direction still lead to the target.
        var lastAnchor: (scroll: NSScrollView, forward: Bool, id: String)?
        // Each step must move the list towards the target, so a finite list ends the loop without a step budget;
        // the overall limit only guards against a hang.
        let hangLimit = ProcessInfo.processInfo.systemUptime + 60 * NativeAcceptancePatience.factor
        while true {
            if settledProbe(id, in: target) != nil { try await arrived(); return }
            guard ProcessInfo.processInfo.systemUptime < hangLimit else { throw GateBlocked("Native scrolling did not reach " + id) }
            try await waitForPresentation(of: target)
            if settledProbe(id, in: target) != nil { try await arrived(); return }
            guard let root = target.contentView, let screen = NSScreen.screens.first else {
                throw GateBlocked("The native list window closed: " + id)
            }
            let realized = realizedRows(root)
            let visible = realized.filter { $0.visible }
            let rows = visible.isEmpty ? realized : visible
            let scroll: NSScrollView, forward: Bool, anchor: String, carried: Bool
            if let first = rows.first, let last = rows.last {
                guard realized.allSatisfy({ $0.scroll === first.scroll }), index < first.position || index > last.position else {
                    throw GateBlocked("No unambiguous visible neighbour for native scrolling: " + id)
                }
                try requireOrder(visible)
                forward = index > last.position
                scroll = first.scroll
                anchor = order[forward ? last.position : first.position]
                carried = false
                lastAnchor = (scroll, forward, anchor)
            } else if let previous = lastAnchor, previous.scroll.window === target {
                scroll = previous.scroll
                forward = previous.forward
                anchor = previous.id
                carried = true
            } else {
                throw GateBlocked("No unambiguous visible neighbour for native scrolling: " + id)
            }
            guard let wheelPoint = exposedWheelPoint(in: scroll.contentView, scroll: scroll, root: root, window: target) else {
                throw GateBlocked("No unambiguous visible neighbour for native scrolling: " + id)
            }
            let clip = scroll.contentView, before = clip.bounds.minY
            // A small list moves by all but its tallest visible row, so no step can skip a row.
            let height = clip.visibleRect.height, rest = visible.map { height - $0.frame.height }.min() ?? 0
            let amount = Int32(min(72, max(1, height / 8, rest)))
            let point = target.convertPoint(toScreen: clip.convert(wheelPoint, to: nil))
            try await postWheel(delta: forward ? -amount : amount,
                at: CGPoint(x: point.x, y: screen.frame.maxY - point.y), in: target)
            try await wait("wheel towards " + id, seconds: 3) {
                let movement = clip.bounds.minY - before
                return self.settledProbe(id, in: target)?.enclosingScrollView === scroll
                    || (forward == clip.isFlipped ? movement : -movement) > 0
            }
            try record("native list scroll", fields: ["id": id, "forward": forward,
                "before": before, "after": clip.bounds.minY, "anchor": anchor, "anchorCarried": carried])
        }
    }

    func reveal(_ id: String, in target: NSWindow, transaction: UUID? = nil) async throws {
        try await wait("locate " + id) { self.probe(id, in: target) != nil }
        guard let root = target.contentView else { throw GateBlocked("The native content view disappeared.") }
        var previousClip: NSClipView?
        var previousDocument: NSView?
        var previousHorizontal = false
        var response: WheelResponse?
        // A lazy stack drops a row a step scrolled past; its last document frame stays the target of the next step.
        var lost: (scroll: NSScrollView, document: NSView, frame: NSRect)?
        var windowSettle: [String: Any]?, unreportedSettle: [String: Any]?
        var awaitedLayout = false, awaitedRow = false
        for _ in 0..<45 {
            root.layoutSubtreeIfNeeded()
            let view = probe(id, in: target)
            if let view, fullyVisible(view, root: root) { return }
            let scroll: NSScrollView, frame: NSRect
            if let view {
                guard let clipping = clippingScroll(of: view) else {
                    if !awaitedLayout, try await revealableAfterLayout(id, in: target, root: root) {
                        awaitedLayout = true
                        continue
                    }
                    throw GateBlocked("Control is outside the native window without a scroll path: " + id)
                }
                scroll = clipping
                frame = view.convert(view.bounds, to: clipping.contentView)
                lost = nil
            } else if let missing = lost, missing.scroll.window === target, missing.scroll.documentView === missing.document {
                scroll = missing.scroll
                frame = missing.document.convert(missing.frame, to: missing.scroll.contentView)
            } else {
                throw GateBlocked("Control disappeared while scrolling: " + id)
            }
            guard let screen = NSScreen.screens.first else {
                throw GateBlocked("Control is outside the native window without a scroll path: " + id)
            }
            let clip = scroll.contentView
            guard frame.height <= clip.bounds.height, frame.width <= clip.bounds.width else {
                throw GateBlocked("Control exceeds its scroll viewport: " + id)
            }
            guard let document = scroll.documentView else { throw GateBlocked("The native scroll document disappeared: " + id) }
            let vertical = frame.maxY > clip.bounds.maxY || frame.minY < clip.bounds.minY
            let horizontal = !vertical && (frame.maxX > clip.bounds.maxX || frame.minX < clip.bounds.minX)
            let distance = vertical ? frame.midY - clip.bounds.midY : frame.midX - clip.bounds.midX
            // The lazy stack dropped the row while its last frame already lies in the viewport: wait until it lays the row out again.
            if view == nil, !vertical, !horizontal, !awaitedRow {
                awaitedRow = true
                try await wait("lay out the revealed row of " + id) { self.probe(id, in: target) != nil }
                continue
            }
            guard distance.isFinite, vertical || horizontal else {
                let targetInWindow: [Double] = view.map { rect($0.convert($0.bounds, to: nil)) } ?? []
                try record("unreachable scroll target", fields: ["id": id, "window": target.windowNumber,
                    "targetInClip": rect(frame), "clipBounds": rect(clip.bounds), "documentFrame": rect(document.frame),
                    "targetInWindow": targetInWindow, "controlLost": view == nil,
                    "controlHidden": view?.isHiddenOrHasHiddenAncestor == true,
                    "backingScale": target.backingScaleFactor])
                throw GateBlocked("The control cannot be revealed by scrolling: " + id)
            }
            let targetInDocument = clip.convert(frame, to: document)
            let prior = previousClip === clip && previousDocument === document && previousHorizontal == horizontal ? response : nil
            // Clip origins grow rightwards, so the horizontal axis behaves like a flipped vertical one.
            let delta = Self.revealWheelDelta(distance: distance, flipped: horizontal || clip.isFlipped,
                                              viewport: horizontal ? clip.bounds.width : clip.bounds.height, prior: prior)
            let visibleArea = clip.visibleRect
            guard let wheelPoint = exposedWheelPoint(in: clip, scroll: scroll, root: root, window: target,
                                                     travel: distance, horizontal: horizontal) else {
                try record("scroll viewport has no exposed input point", fields: ["id": id, "viewport": rect(visibleArea),
                    "window": target.windowNumber, "key": target.isKeyWindow, "scroll": String(describing: ObjectIdentifier(scroll)),
                    "clipBounds": rect(clip.bounds), "clipInRoot": rect(clip.convert(clip.bounds, to: root)), "flipped": clip.isFlipped,
                    "players": views(scroll).filter { $0 is AVPlayerView }.map { rect($0.convert($0.bounds, to: root)) },
                    "candidates": wheelCandidateEvidence(in: clip, scroll: scroll, root: root, window: target)])
                throw GateBlocked("The scroll viewport has no exposed wheel target: " + id)
            }
            let point = target.convertPoint(toScreen: clip.convert(wheelPoint, to: nil))
            let before = clip.bounds.origin
            let originalDocumentFrame = document.frame
            @MainActor final class ScrollCompletion {
                var armed = false
                var ended = false
            }
            let completion = ScrollCompletion()
            let observer = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveScrollNotification,
                                                                  object: scroll, queue: .main) { _ in
                MainActor.assumeIsolated { if completion.armed { completion.ended = true } }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let originalBounds = clip.bounds
            if windowSettle == nil {
                windowSettle = try await settle(nil, in: target, at: point, transaction: transaction)
                unreportedSettle = windowSettle
            }
            let posted: Bool
            do {
                posted = try await postWheel(delta: delta, at: CGPoint(x: point.x, y: screen.frame.height - point.y),
                                             in: target, transaction: transaction, horizontal: horizontal) {
                    guard target.contentView === root, target.isKeyWindow else { throw GateBlocked("The scroll window changed: " + id) }
                    root.layoutSubtreeIfNeeded()
                    if let view {
                        guard self.probe(id, in: target) === view, !self.fullyVisible(view, root: root),
                              view.convert(view.bounds, to: clip) == frame else { return false }
                    } else if self.probe(id, in: target) != nil {
                        return false
                    }
                    guard scroll.contentView === clip, scroll.documentView === document,
                          scroll.window === target, document.frame == originalDocumentFrame, clip.bounds == originalBounds,
                          clip.visibleRect == visibleArea, target.convertPoint(toScreen: clip.convert(wheelPoint, to: nil)) == point,
                          ownsWheel(at: wheelPoint, clip: clip, scroll: scroll, root: root, window: target) else { return false }
                    completion.armed = true
                    return true
                }
            } catch {
                try? record("native input target refused", fields: ["id": id, "error": String(describing: error),
                    "settle": windowSettle ?? [:]])
                throw error
            }
            if !posted {
                try await waitForPresentation(of: target, control: settledProbe(id, in: target) == nil ? nil : id)
                previousClip = nil
                response = nil
                continue
            }
            do {
                try await wait("native scroll applied " + id, seconds: 2) { clip.bounds.origin != before }
            } catch {
                let targetAfter: [Double] = view.map { rect($0.convert($0.bounds, to: clip)) } ?? []
                try record("native scroll displacement missing", fields: ["id": id, "delta": delta, "window": target.windowNumber,
                    "before": rect(originalBounds), "after": rect(clip.bounds), "targetBefore": rect(frame),
                    "targetAfter": targetAfter, "documentFrame": rect(document.frame),
                    "sameControl": self.probe(id, in: target) === view, "sameDocument": scroll.documentView === document,
                    "sameScrollWindow": scroll.window === target, "nativeScrollEnded": completion.ended])
                throw error
            }
            var previousGeometry: [NSRect] = []
            var settledControl: NSView?
            var stableSince: TimeInterval?
            var stableSamples = 0
            do {
                // Lazy content may replace or drop the control's view while it scrolls; the settled view is the one found now.
                try await wait("native scroll ended with settled target geometry " + id, seconds: 2) {
                    root.layoutSubtreeIfNeeded()
                    let control = self.settledProbe(id, in: target)
                    // A lazy stack may hide or drop a row scrolled out of view; either way no shown control remains.
                    let absent = control == nil && self.shownProbes(id, in: target).isEmpty
                    guard completion.ended, target.contentView === root, control != nil || absent,
                          control.map({ $0.window === target }) ?? true, scroll.window === target, scroll.contentView === clip,
                          scroll.documentView === document else {
                        previousGeometry = []
                        settledControl = nil
                        stableSince = nil
                        stableSamples = 0
                        return false
                    }
                    var geometry = [clip.bounds, clip.frame, document.frame]
                    if let control { geometry.append(control.convert(control.bounds, to: root)) }
                    guard geometry.allSatisfy({ frame in
                        [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
                            && frame.width > 0 && frame.height > 0
                    }) else {
                        previousGeometry = []
                        settledControl = nil
                        stableSince = nil
                        stableSamples = 0
                        return false
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    if geometry != previousGeometry || control !== settledControl {
                        previousGeometry = geometry
                        settledControl = control
                        stableSince = now
                        stableSamples = 1
                        return false
                    }
                    stableSamples += 1
                    return now - (stableSince ?? now) >= 0.25
                }
            } catch {
                let targetFrame: String = view.map { NSStringFromRect($0.convert($0.bounds, to: root)) } ?? ""
                try record("native scroll did not settle", fields: ["id": id, "window": target.windowNumber,
                    "nativeScrollEnded": completion.ended, "sameRoot": target.contentView === root,
                    "sameControl": self.probe(id, in: target) === view, "controlFound": self.probe(id, in: target) != nil,
                    "uniqueShownControl": self.settledProbe(id, in: target) != nil, "sameControlWindow": view?.window === target,
                    "controlLostBefore": view == nil, "targetInDocument": NSStringFromRect(targetInDocument),
                    "sameScrollWindow": scroll.window === target, "sameClip": scroll.contentView === clip,
                    "sameDocument": scroll.documentView === document, "before": NSStringFromRect(originalBounds),
                    "after": NSStringFromRect(clip.bounds), "documentFrame": NSStringFromRect(document.frame),
                    "targetFrame": targetFrame, "stableSamples": stableSamples,
                    "stableSeconds": stableSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0,
                    "wheelPoint": [Double(wheelPoint.x), Double(wheelPoint.y)], "delta": delta,
                    "players": playerFrames(in: scroll, clip: clip).map(rect),
                    "probes": views(root).filter { $0 is AppRelaunchClickProbeView && $0.identifier?.rawValue == id }.map { probe in
                        ["hidden": probe.isHiddenOrHasHiddenAncestor, "bounds": rect(probe.bounds),
                         "inRoot": rect(probe.convert(probe.bounds, to: root)), "sameWindow": probe.window === target,
                         "sameScroll": probe.enclosingScrollView === scroll, "original": probe === view] as [String: Any]
                    }])
                throw error
            }
            previousClip = clip
            previousDocument = document
            previousHorizontal = horizontal
            response = WheelResponse(delta: delta, displacement: horizontal ? clip.bounds.minX - before.x : clip.bounds.minY - before.y)
            if settledControl == nil { lost = (scroll: scroll, document: document, frame: targetInDocument) }
            interactions.append(["kind": "wheel", "id": id, "delta": delta, "axis": horizontal ? "horizontal" : "vertical",
                "wheelPoint": [Double(wheelPoint.x), Double(wheelPoint.y)], "players": playerFrames(in: scroll, clip: clip).map(rect),
                "windowSettle": unreportedSettle ?? [:],
                "before": [before.x, before.y], "after": [clip.bounds.origin.x, clip.bounds.origin.y],
                "nativeScrollEnded": completion.ended, "settledGeometry": previousGeometry.map(rect),
                "controlReplaced": settledControl !== view, "controlLost": settledControl == nil,
                "targetInDocument": rect(targetInDocument),
                "settledGeometrySamples": stableSamples,
                "settledGeometrySeconds": ProcessInfo.processInfo.systemUptime - (stableSince ?? ProcessInfo.processInfo.systemUptime)])
            unreportedSettle = nil
        }
        try record("wheel input exhausted", fields: ["id": id, "probes": views(root).filter {
            $0 is AppRelaunchClickProbeView && $0.identifier?.rawValue == id
        }.map { ["hidden": $0.isHiddenOrHasHiddenAncestor, "inRoot": rect($0.convert($0.bounds, to: root))] as [String: Any] }])
        throw GateBlocked("Wheel input did not reveal the complete control: " + id)
    }

    private func clippingScroll(of view: NSView) -> NSScrollView? {
        var ancestor = view.superview
        while let current = ancestor {
            if let candidate = current as? NSScrollView,
               !candidate.contentView.bounds.contains(view.convert(view.bounds, to: candidate.contentView)) { return candidate }
            ancestor = current.superview
        }
        return nil
    }

    // A control in a just-presented workspace can report a provisional frame until its layout settles.
    private func revealableAfterLayout(_ id: String, in target: NSWindow, root: NSView) async throws -> Bool {
        let began = ProcessInfo.processInfo.systemUptime
        var observed: [String: Any] = [:]
        while ProcessInfo.processInfo.systemUptime - began < settleLimit {
            try await Task.sleep(for: .milliseconds(50))
            root.layoutSubtreeIfNeeded()
            guard let view = probe(id, in: target) else { return true }
            if fullyVisible(view, root: root) || clippingScroll(of: view) != nil { return true }
            var clips: [[Double]] = []
            var ancestor = view.superview
            while let current = ancestor {
                if let clip = current as? NSClipView { clips.append(rect(clip.convert(clip.bounds, to: root))) }
                ancestor = current.superview
            }
            let probes = views(root).filter { $0 is AppRelaunchClickProbeView && $0.identifier?.rawValue == id }
            observed = ["frame": rect(view.convert(view.bounds, to: root)), "rootBounds": rect(root.bounds),
                "hidden": view.isHiddenOrHasHiddenAncestor, "clipViews": clips, "window": target.windowNumber,
                "probes": probes.map { ["frame": rect($0.convert($0.bounds, to: root)), "hidden": $0.isHiddenOrHasHiddenAncestor] }]
        }
        try record("control outside the window without a scroll path", fields: ["id": id,
            "waitedSeconds": ProcessInfo.processInfo.systemUptime - began, "last": observed])
        return false
    }

    func postWheel(delta: Int32, at location: CGPoint, in target: NSWindow, transaction: UUID? = nil) async throws {
        guard let screen = NSScreen.screens.first else { throw GateBlocked("The native wheel screen is unavailable.") }
        let settled = try await settle(nil, in: target, at: NSPoint(x: location.x, y: screen.frame.maxY - location.y))
        do {
            _ = try await postWheel(delta: delta, at: location, in: target, transaction: transaction) { true }
        } catch {
            try? record("native input target refused", fields: ["error": String(describing: error), "settle": settled])
            throw error
        }
    }

    private func postWheel(delta: Int32, at location: CGPoint, in target: NSWindow, transaction: UUID?,
                           horizontal: Bool = false, ifNeeded: () throws -> Bool) async throws -> Bool {
        let token = try transaction ?? NativeAcceptancePointer.claim()
        defer { if transaction == nil { NativeAcceptancePointer.release(token) } }
        guard CGPreflightPostEventAccess() else { throw GateBlocked("Native wheel input needs event-posting permission.") }
        try await ProductionNativeReadingAcceptance.movePointer(to: location, window: target, driver: self, transaction: token)
        guard try ifNeeded() else { return false }
        // Each phase gets time to be processed before the next; callers await the scroll's effect after the last one.
        for (index, event) in try HangDiagnosticReplay.scrollGestureEvents(delta: delta, location: location, horizontal: horizontal).enumerated() {
            guard let input = event.cgEvent else { throw GateBlocked("The native wheel event is unavailable.") }
            if index > 0 { try await Task.sleep(for: .milliseconds(30)) }
            input.post(tap: .cghidEventTap)
        }
        return true
    }

    func measureFont(_ id: String, in target: NSWindow, scale: Double) async throws -> Double {
        try await reveal(id, in: target)
        // Text entry resolves the same owner, so the measured font is the one the user types in.
        var owner: NSView?
        var size: CGFloat?
        do {
            try await wait("typography owner " + id) {
                owner = editableOwner(id, in: target).flatMap { $0.visibleRect.isEmpty ? nil : $0 }
                size = (owner as? NSTextField)?.font?.pointSize ?? (owner as? NSTextView)?.font?.pointSize
                return size != nil
            }
        } catch is GateBlocked {
            throw typographyRefusal("The typography control is unavailable: " + id, id: id, owner: owner, scale: scale, in: target)
        }
        guard let measured = owner, let points = size, abs(points - AppTheme.Typography.ui * scale) < 0.5 else {
            throw typographyRefusal("The rendered typography does not match the requested scale: " + id,
                                    id: id, owner: owner, scale: scale, in: target)
        }
        try record("rendered typography", fields: ["id": id, "pointSize": points, "baseSize": AppTheme.Typography.ui, "scale": scale,
            "controlKind": measured is NSTextField ? "text-field" : "text-view", "window": target.windowNumber])
        return Double(points)
    }

    private func typographyRefusal(_ message: String, id: String, owner: NSView?, scale: Double, in target: NSWindow) -> GateBlocked {
        func finite(_ value: NSRect) -> Any {
            [value.minX, value.minY, value.width, value.height].allSatisfy(\.isFinite) ? rect(value) : NSNull()
        }
        if let root = target.contentView, let frame = WorkspaceUIAcceptance.probeFrame(identifier: id, in: target) {
            let candidates = views(root).compactMap { view -> [String: Any]? in
                let field = view as? NSTextField, text = view as? NSTextView
                guard field != nil || text != nil else { return nil }
                let container = NativeAcceptancePointer.editingContainer(of: view)
                let bounds = container.convert(container.bounds, to: root)
                guard bounds.intersects(frame) else { return nil }
                return ["class": String(describing: type(of: view)), "editable": field?.isEditable ?? text?.isEditable ?? false,
                    "fieldEditor": text?.isFieldEditor ?? false, "containerFrame": finite(bounds),
                    "inside": frame.insetBy(dx: -1, dy: -1).contains(bounds),
                    "coversCentre": bounds.contains(NSPoint(x: frame.midX, y: frame.midY)),
                    "visible": finite(view.convert(view.visibleRect, to: root)), "hidden": view.isHiddenOrHasHiddenAncestor,
                    "pointSize": (field?.font?.pointSize ?? text?.font?.pointSize).map { Double($0) } as Any? ?? NSNull()]
            }
            try? record("rendered typography refused", fields: ["id": id, "probe": finite(frame), "scale": scale,
                "owner": owner.map { String(describing: type(of: $0)) } ?? "none", "candidates": candidates,
                "firstResponder": target.firstResponder.map { String(describing: type(of: $0)) } ?? "none"])
        }
        return GateBlocked(message)
    }

    /// With `resettle`, a click whose `preDown` state was not ready before Down (no button input posted) waits through
    /// `resettle` and approaches the control again, within an overall limit.
    func click(_ id: String, in target: NSWindow, enabled: Bool = true, fraction: NSPoint = .init(x: 0.5, y: 0.5),
               preDown: (() -> Bool)? = nil, resettle: (() async throws -> Void)? = nil) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        try await click(id, in: target, enabled: enabled, fraction: fraction, transaction: transaction, preDown: preDown,
                        resettle: resettle)
    }

    func clickField(_ id: String, in target: NSWindow) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        try await click(id, in: target, transaction: transaction, editingText: true)
    }

    private func click(_ id: String, in target: NSWindow, enabled: Bool = true,
                       fraction: NSPoint = .init(x: 0.5, y: 0.5), transaction: UUID,
                       localButton: (title: String, target: LocalButtonTarget)? = nil, editingText: Bool = false,
                       preDown: (() -> Bool)? = nil, resettle: (() async throws -> Void)? = nil) async throws {
        // Late asynchronous layout can move a settled control before any button input reaches the app; nothing was
        // pressed, so approach it again. Moves and unready actions count separately and share one overall limit.
        var refused: [[String: Any]] = []
        var moved = 0, unready = 0
        let began = ProcessInfo.processInfo.systemUptime
        func counts() -> [String: Any] { ["refusedApproaches": refused, "movedApproaches": moved, "readinessApproaches": unready] }
        while true {
            let start = interactions.count
            do {
                try await clickAttempt(id, in: target, enabled: enabled, fraction: fraction, transaction: transaction,
                                       localButton: localButton, editingText: editingText, preDown: preDown)
                if !refused.isEmpty, let index = interactions[start...].lastIndex(where: {
                    $0["kind"] as? String == "pointer" && $0["id"] as? String == id
                }) {
                    amended(index)
                    interactions[index].merge(counts()) { _, new in new }
                    try persist()
                }
                return
            } catch let error as NativeAcceptancePointer.MovedBeforeDown {
                moved += 1
                refused.append(["attempt": refused.count + 1, "refusal": "moved", "stage": error.stage,
                                "uptime": ProcessInfo.processInfo.systemUptime, "interactions": Array(interactions[start...])])
                amended(start)
                interactions.removeSubrange(start...)
                guard moved < NativeAcceptancePointer.movedApproachLimit,
                      ProcessInfo.processInfo.systemUptime - began < reapproachLimit else {
                    interactions.append(refusal(id, counts()))
                    try persist()
                    throw GateBlocked("The actual system pointer or original control changed before Down.")
                }
                try persist()
            } catch let error as GateBlocked where resettle != nil && error == NativeAcceptancePointer.actionNotReady {
                unready += 1
                refused.append(["attempt": refused.count + 1, "refusal": "actionReady",
                                "uptime": ProcessInfo.processInfo.systemUptime, "interactions": Array(interactions[start...])])
                amended(start)
                interactions.removeSubrange(start...)
                guard ProcessInfo.processInfo.systemUptime - began < reapproachLimit else {
                    interactions.append(refusal(id, counts()))
                    try persist()
                    throw error
                }
                try persist()
                try await resettle?()
            }
        }
    }

    private func refusal(_ id: String, _ counts: [String: Any]) -> [String: Any] {
        let value: [String: Any] = ["kind": "pointer-refused", "id": id]
        return value.merging(counts) { _, new in new }
    }

    private func clickAttempt(_ id: String, in target: NSWindow, enabled: Bool,
                              fraction: NSPoint, transaction: UUID,
                              localButton: (title: String, target: LocalButtonTarget)?, editingText: Bool,
                              preDown: (() -> Bool)?) async throws {
        guard [fraction.x, fraction.y].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw GateBlocked("The native pointer fraction is invalid: " + id)
        }
        stage = "click " + id
        let sheetParent = editingText ? target.sheetParent : nil
        try await reveal(id, in: target, transaction: transaction)
        var editing: NativeAcceptancePointer.FieldTarget = editingText ? .unfocused : .ordinary
        var marker: NSView?
        var presentation = NativeAcceptancePointer.FieldPresentation(sheetParent: sheetParent)
        let settled: [String: Any]
        do {
            settled = try await settle(id, in: target, fraction: fraction, transaction: transaction, prepare: {
                guard editingText else { return }
                guard let current = self.probe(id, in: target) else { throw GateBlocked("The native text field disappeared: " + id) }
                marker = current
                if let field = self.editableOwner(id, in: target) as? NSTextField {
                    editing = .field(field, requiredEditor: nil)
                } else {
                    editing = .unfocused
                }
                presentation = NativeAcceptancePointer.FieldPresentation(sheetParent: sheetParent)
            }, ready: editingText ? {
                guard let marker, self.probe(id, in: target) === marker else { return false }
                return presentation.observe(marker, in: target, fraction: fraction, editing: editing)
            } : nil)
        } catch {
            if editingText { try record("text field presentation failed", fields: ["id": id, "lastObservation": presentation.evidence]) }
            throw error
        }
        var fieldPresentation: NativeAcceptancePointer.FieldPresentation?
        if editingText {
            if settled["verdict"] as? String == "settled" {
                try record("text field presentation", fields: ["id": id, "target": presentation.evidence, "settle": settled])
            } else {
                try record("text field presentation failed", fields: ["id": id, "lastObservation": presentation.evidence, "settle": settled])
                throw GateBlocked("Native visual sources: text field presentation " + id + " (" + (settled["verdict"] as? String ?? "") + "); " + diagnostic())
            }
            fieldPresentation = presentation
        }
        stage = "click " + id
        let readiness: NativeAcceptancePointer.LocalButtonReadiness?
        let hovered = localButton.map { [.hoveredButton, .hoveredPublicButton, .hoveredGestureSurface].contains($0.target) } == true
        let observation = hovered ? NativeAcceptancePointer.HoverObservation() : nil
        defer { observation?.close() }
        let view: NSView, frame: NSRect, point: NSPoint, hit: NSView?, windowPoint: NSPoint
        do {
            if let localButton, let observation {
                let surface = localButton.target == .hoveredGestureSurface
                readiness = try await hoverAndSettleButton(id, title: localButton.title, in: target, fraction: fraction,
                    allowsGestureSurface: surface, prehover: surface, transaction: transaction, observation: observation)
            } else if let localButton {
                readiness = try await settleButton(id, title: localButton.title, in: target, fraction: fraction,
                                                   localTarget: localButton.target)
            } else {
                readiness = nil
            }
            try visible([id], in: target)
            NativeAcceptanceStallGuard.step("pointer control check")
            guard !enabled || state(id, in: target) == true,
                  let root = target.contentView else { throw GateBlocked("Control is disabled: " + id) }
            guard let found = probe(id, in: target) else { throw GateBlocked("The native pointer probe disappeared: " + id) }
            view = found
            frame = view.convert(view.bounds, to: root)
            point = view.convert(NSPoint(x: view.bounds.minX + view.bounds.width * fraction.x,
                                         y: view.bounds.minY + view.bounds.height * fraction.y), to: root)
            hit = root.hitTest(root.convert(point, to: root.superview))
            windowPoint = root.convert(point, to: nil)
            guard hit != nil else {
                throw GateBlocked("The actual pointer target is unavailable: " + id)
            }
        } catch {
            try? record("native input target refused", fields: ["id": id, "error": String(describing: error), "settle": settled])
            throw error
        }
        let index = interactions.count
        interactions.append(["kind": "pointer", "id": id, "window": target.windowNumber,
            "frame": rect(frame), "point": [point.x, point.y], "hitClass": String(describing: type(of: hit!)),
            "windowPoint": [windowPoint.x, windowPoint.y], "settle": settled])
        do {
            try await NativeAcceptancePointer.click(view, window: target, fraction: fraction, token: transaction,
                                                    buttonReadiness: readiness, editing: editing, fieldPresentation: fieldPresentation, preDown: preDown) { evidence in
                self.amended(index)
                self.interactions[index]["nativeInput"] = evidence
                self.interactions[index]["localMonitorEvents"] = (evidence["received"] as? [[String: Any]])?.filter {
                    [NSEvent.EventType.leftMouseDown.rawValue, NSEvent.EventType.leftMouseUp.rawValue].contains($0["type"] as? UInt ?? 0)
                }
                self.interactions[index]["localMonitorDownObserved"] = evidence["localMonitorDownObserved"]
                self.interactions[index]["localMonitorUpObserved"] = evidence["localMonitorUpObserved"]
                try self.persist()
            }
        } catch {
            if interactions[index]["nativeInput"] == nil {
                amended(index)
                interactions[index]["nativeInput"] = ["status": "refused: " + String(describing: error),
                    "posted": [], "received": [], "ownedDownPosted": false, "ownedUpPosted": false]
            }
            try persist()
            throw error
        }
        try persist()
    }

    func clickButton(_ id: String, title: String, in target: NSWindow, settledTarget: LocalButtonTarget? = nil) async throws {
        let transaction = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(transaction) }
        let fraction: NSPoint
        if settledTarget != nil {
            if settledTarget == .hoveredPublicButton {
                _ = try await publicButtonFraction(id, title: title, in: target, transaction: transaction)
            }
            fraction = NSPoint(x: 0.5, y: 0.5)
        } else {
            fraction = try await publicButtonFraction(id, title: title, in: target, transaction: transaction)
        }
        let before = interactions.count
        try await click(id, in: target, fraction: fraction, transaction: transaction,
                        localButton: settledTarget.map { (title: title, target: $0) })
        let pointer = interactions.dropFirst(before).last { ($0["kind"] as? String) == "pointer" && ($0["id"] as? String) == id }
        let native = pointer?["nativeInput"] as? [String: Any]
        guard pointer?["localMonitorDownObserved"] as? Bool == true,
              native?["buttonDownObserved"] as? Bool == true,
              native?["buttonReleased"] as? Bool == true else {
            throw GateBlocked("The actual button lacks a verified native pointer lifecycle: " + title)
        }
    }

    private func hoverAndSettleButton(_ id: String, title: String, in window: NSWindow, fraction: NSPoint,
                                      allowsGestureSurface: Bool, prehover: Bool, transaction: UUID,
                                      observation: NativeAcceptancePointer.HoverObservation) async throws
        -> NativeAcceptancePointer.LocalButtonReadiness {
        try await wait("enabled " + title) { self.state(id, in: window) == true }
        guard var view = probe(id, in: window), let screen = NSScreen.screens.first else {
            throw GateBlocked("The button disappeared before hover: " + title)
        }
        let point = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        var location = window.convertPoint(toScreen: view.convert(point, to: nil))
        var quartz = CGPoint(x: location.x, y: screen.frame.maxY - location.y)
        var local = NativeAcceptancePointer.LocalButtonReadiness(id: id, title: title, allowsGestureSurface: allowsGestureSurface,
                                                                 allowsLazyContainer: prehover)
        do {
            if prehover {
                // The surface scales on hover; observe the one hover only at its settled click point.
                try await NativeAcceptancePointer.move(to: quartz, window: window, token: transaction) { evidence in
                    try self.record("surface prehover", fields: evidence)
                }
                try await wait("prehover settled " + title) {
                    let enabled = self.state(id, in: window) == true
                    return local.observe(enabled ? self.probe(id, in: window) : nil, window: window, fraction: fraction)
                }
                guard let settled = local.settledQuartzPoint, let current = probe(id, in: window) else {
                    throw GateBlocked("The hovered surface did not settle: " + title)
                }
                view = current
                quartz = settled
                location = NSPoint(x: settled.x, y: screen.frame.maxY - settled.y)
            }
            try observation.start(window: window, at: location)
            let arrival = try await NativeAcceptancePointer.move(to: quartz, window: window, token: transaction,
                                                                 tag: observation.tag, hover: observation) { evidence in
                try self.record("button hover", fields: evidence)
            }
            local.hover = (view, arrival, observation)
            try await wait("settled " + title) {
                let enabled = self.state(id, in: window) == true
                return local.observe(enabled ? self.probe(id, in: window) : nil, window: window, fraction: fraction)
            }
            if prehover, local.settledQuartzPoint != arrival.point {
                // Only hover reached the app; the surface is approached again at its new point.
                throw NativeAcceptancePointer.MovedBeforeDown(stage: "hovered surface")
            }
        } catch {
            try record("local button readiness failed", fields: local.evidence)
            throw error
        }
        try record("local button readiness", fields: local.evidence)
        return local
    }

    private func settleButton(_ id: String, title: String, in target: NSWindow,
                              fraction: NSPoint, localTarget: LocalButtonTarget) async throws
        -> NativeAcceptancePointer.LocalButtonReadiness {
        stage = "settled local button " + title
        try persist()
        let deadline = ProcessInfo.processInfo.systemUptime + 10 * NativeAcceptancePatience.factor
        var local = NativeAcceptancePointer.LocalButtonReadiness(id: id, title: title,
                                                                  allowsGestureSurface: localTarget == .buttonOrGestureSurface)
        var publicEvidence: [String: Any] = [:]
        do {
            while ProcessInfo.processInfo.systemUptime < deadline {
                try Task.checkCancellation()
                let match = await buttonFrames(id, title: title, in: target, deadline: deadline)
                try Task.checkCancellation()
                publicEvidence = match.evidence
                var matchingProbe: NSView?
                if state(id, in: target) == true, let view = probe(id, in: target),
                   match.frames.count == 1, let frame = match.frames.first {
                    let point = NSPoint(x: view.bounds.minX + view.bounds.width * fraction.x,
                                        y: view.bounds.minY + view.bounds.height * fraction.y)
                    if frame.contains(point) { matchingProbe = view }
                }
                publicEvidence["containsProbePoint"] = matchingProbe != nil
                let settled = local.observe(matchingProbe, window: target, fraction: fraction)
                guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                if settled {
                    try record("local button readiness", fields: local.evidence.merging(["publicButton": publicEvidence]) { _, new in new })
                    return local
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw GateBlocked("The public and local button targets did not settle at the same pointer point: " + title)
        } catch {
            try record("local button readiness failed", fields: local.evidence.merging(["publicButton": publicEvidence]) { _, new in new })
            throw error
        }
    }

    private func publicButtonFraction(_ id: String, title: String, in target: NSWindow, transaction: UUID) async throws -> NSPoint {
        try await reveal(id, in: target, transaction: transaction)
        let settled = try await settle(id, in: target, transaction: transaction)
        var match: (frames: [NSRect], evidence: [String: Any]) = ([], [:])
        stage = "actual enabled button " + title
        try persist()
        let deadline = ProcessInfo.processInfo.systemUptime + 10 * NativeAcceptancePatience.factor
        do {
            while ProcessInfo.processInfo.systemUptime < deadline {
                try Task.checkCancellation()
                match = await buttonFrames(id, title: title, in: target)
                if state(id, in: target) == true && match.frames.count == 1 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard state(id, in: target) == true && match.frames.count == 1 else {
                throw GateBlocked("Native visual sources: actual enabled button " + title + "; " + diagnostic())
            }
        } catch {
            interactions.append(match.evidence.merging(["settle": settled]) { _, new in new })
            try persist()
            throw error
        }
        match = await buttonFrames(id, title: title, in: target)
        try Task.checkCancellation()
        interactions.append(match.evidence.merging(["settle": settled]) { _, new in new })
        try persist()
        guard match.frames.count == 1, let frame = match.frames.first, let view = probe(id, in: target) else {
            throw GateBlocked("The actual button has no unique enabled accessibility frame: " + title)
        }
        return NSPoint(x: (frame.midX - view.bounds.minX) / view.bounds.width,
                       y: (frame.midY - view.bounds.minY) / view.bounds.height)
    }

    func probeFraction(ofScreenRect screenRect: NSRect, _ id: String, in target: NSWindow) -> NSPoint? {
        guard let view = probe(id, in: target), view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let local = view.convert(target.convertFromScreen(screenRect), from: nil)
        guard view.bounds.insetBy(dx: -1, dy: -1).contains(local) else { return nil }
        return NSPoint(x: (local.midX - view.bounds.minX) / view.bounds.width,
                       y: (local.midY - view.bounds.minY) / view.bounds.height)
    }

    private func buttonFrames(_ id: String, title: String, in target: NSWindow,
                              deadline: TimeInterval? = nil) async -> (frames: [NSRect], evidence: [String: Any]) {
        var evidence: [String: Any] = ["kind": "button-accessibility", "id": id, "item": title, "window": target.windowNumber]
        guard target.isKeyWindow, let root = target.contentView, let view = probe(id, in: target),
              view.window === target, fullyVisible(view, root: root), let screen = NSScreen.screens.first else { return ([], evidence) }
        let (request, windowFrame, contentScreen) = publicAccessibilityRequest(target, root: root, screen: screen)
        let snapshot: NativeButtonAccessibility.Snapshot
        do {
            let result = try await NativeAXPeer.withSession { session in
                let seconds = deadline.map { min(2, $0 - ProcessInfo.processInfo.systemUptime) } ?? 2
                return await NativeButtonAccessibility.read(request, using: session, seconds: seconds)
            }
            snapshot = result.0
            evidence["readerLifecycle"] = result.1.evidence
        } catch {
            evidence["readerFailure"] = String(describing: error)
            return ([], evidence)
        }
        evidence["publicAX"] = snapshot.evidence
        evidence["visited"] = snapshot.nodes.count
        evidence["truncated"] = !snapshot.complete
        guard target.isKeyWindow, target.frame == windowFrame, target.contentView === root,
              target.convertToScreen(root.convert(root.bounds, to: nil)) == contentScreen, view.window === target,
              probe(id, in: target) === view, fullyVisible(view, root: root) else { return ([], evidence) }
        let probeScreen = target.convertToScreen(view.convert(view.bounds, to: nil))
        let publicProbe = NSRect(x: probeScreen.minX, y: screen.frame.maxY - probeScreen.maxY,
                                 width: probeScreen.width, height: probeScreen.height)
        let nodes = NativeButtonAccessibility.buttons(snapshot, title: title, inside: .init(publicProbe))
        var frames: [NSRect] = [], observed: [[String: Any]] = []
        for node in nodes {
            guard let frame = node.frame else { continue }
            let screenFrame = NSRect(x: frame.x, y: screen.frame.maxY - frame.y - frame.height,
                                     width: frame.width, height: frame.height)
            let local = view.convert(target.convertFromScreen(screenFrame), from: nil)
            let within = view.bounds.insetBy(dx: -1, dy: -1).contains(local)
                && view.bounds.contains(NSPoint(x: local.midX, y: local.midY))
            var item = node.evidence
            item["screenFrame"] = rect(screenFrame)
            item["frameInProbe"] = rect(local)
            item["withinProbe"] = within
            observed.append(item)
            if within { frames.append(local) }
        }
        evidence["elements"] = observed
        evidence["probeBounds"] = rect(view.bounds)
        return (snapshot.complete ? frames : [], evidence)
    }

    private func publicAccessibilityRequest(_ target: NSWindow, root: NSView, screen: NSScreen)
        -> (request: NativeButtonAccessibility.Request, windowFrame: NSRect, contentScreen: NSRect) {
        let windowFrame = target.frame
        let publicWindow = NSRect(x: windowFrame.minX, y: screen.frame.maxY - windowFrame.maxY,
                                  width: windowFrame.width, height: windowFrame.height)
        let contentScreen = target.convertToScreen(root.convert(root.bounds, to: nil))
        let publicContent = NSRect(x: contentScreen.minX, y: screen.frame.maxY - contentScreen.maxY,
                                   width: contentScreen.width, height: contentScreen.height)
        let request = NativeButtonAccessibility.Request(pid: getpid(), windowNumber: target.windowNumber,
            windowFrame: .init(publicWindow), contentFrame: .init(publicContent))
        return (request, windowFrame, contentScreen)
    }

    /// Reads the window's public accessibility tree out of process, starting from its AX window element.
    /// The snapshot is nil when the reader failed or the window moved or changed its content view during the read.
    func publicAccessibility(of target: NSWindow) async -> (snapshot: NativeButtonAccessibility.Snapshot?, evidence: [String: Any]) {
        var evidence: [String: Any] = ["kind": "public-accessibility", "window": target.windowNumber]
        guard target.isVisible, let root = target.contentView, let screen = NSScreen.screens.first else {
            evidence["failure"] = "window-unavailable"
            return (nil, evidence)
        }
        let (request, windowFrame, contentScreen) = publicAccessibilityRequest(target, root: root, screen: screen)
        let snapshot: NativeButtonAccessibility.Snapshot
        do {
            let result = try await NativeAXPeer.withSession { session in
                await NativeButtonAccessibility.read(request, using: session)
            }
            snapshot = result.0
            evidence["readerLifecycle"] = result.1.evidence
        } catch {
            evidence["readerFailure"] = String(describing: error)
            return (nil, evidence)
        }
        evidence["publicAX"] = snapshot.evidence
        evidence["visited"] = snapshot.nodes.count
        evidence["truncated"] = !snapshot.complete
        evidence["failure"] = snapshot.failure as Any? ?? NSNull()
        guard target.isVisible, target.frame == windowFrame, target.contentView === root,
              target.convertToScreen(root.convert(root.bounds, to: nil)) == contentScreen else {
            evidence["failure"] = "window-changed-during-read"
            return (nil, evidence)
        }
        return (snapshot, evidence)
    }

    func drag(_ id: String, from start: NSPoint, to end: NSPoint, in target: NSWindow) async throws {
        try await reveal(id, in: target)
        let settled = try await settle(id, in: target, fraction: start)
        try await refused(settled, id) { try visible([id], in: target) }
        guard target.isKeyWindow, state(id, in: target) == true,
              let view = probe(id, in: target), let root = target.contentView else {
            throw GateBlocked("The drag control is unavailable: " + id)
        }
        for fraction in [start, end] {
            guard (0...1).contains(fraction.x), (0...1).contains(fraction.y),
                  root.hitTest(view.convert(NSPoint(x: view.bounds.minX + fraction.x * view.bounds.width,
                                                    y: view.bounds.minY + fraction.y * view.bounds.height), to: root.superview)) != nil else {
                throw GateBlocked("The native drag endpoint is outside its control: " + id)
            }
        }
        for step in 0...9 {
            let fraction = CGFloat(min(step, 8)) / 8
            let point = NSPoint(x: start.x + (end.x - start.x) * fraction,
                                y: start.y + (end.y - start.y) * fraction)
            let location = view.convert(NSPoint(x: view.bounds.minX + point.x * view.bounds.width,
                                                y: view.bounds.minY + point.y * view.bounds.height), to: nil)
            let type: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 9 ? .leftMouseUp : .leftMouseDragged
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                context: nil, eventNumber: step, clickCount: 1, pressure: step == 9 ? 0 : 1) else {
                throw GateBlocked("Could not create a native drag event.")
            }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(30))
        }
        interactions.append(["kind": "drag", "id": id, "window": target.windowNumber,
            "start": [start.x, start.y], "end": [end.x, end.y], "settle": settled])
        try persist()
    }

    func modifiedClick(_ id: String, modifiers: NSEvent.ModifierFlags, in target: NSWindow) async throws {
        try await reveal(id, in: target)
        let settled = try await settle(id, in: target)
        try await refused(settled, id) { try visible([id], in: target) }
        guard state(id, in: target) == true, let view = probe(id, in: target), let root = target.contentView else {
            throw GateBlocked("The modified pointer control is unavailable: " + id)
        }
        let location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard root.hitTest(root.convert(root.convert(location, from: nil), to: root.superview)) != nil else { throw GateBlocked("The pointer is outside the window.") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw GateBlocked("The pointer event could not be created.") }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(30))
        }
        interactions.append(["kind": "modified-pointer", "id": id, "modifiers": modifiers.rawValue,
                             "command": modifiers.contains(.command), "shift": modifiers.contains(.shift), "settle": settled])
        try persist()
    }

    func dragBetween(_ id: String, sourcePoint: NSPoint? = nil, destination: NSView,
                     point: NSPoint, label: String, in target: NSWindow) async throws {
        try await reveal(id, in: target)
        let settled = try await settle(id, in: target)
        guard target.isKeyWindow, destination.window === target, let source = probe(id, in: target),
              let root = target.contentView, !destination.isHiddenOrHasHiddenAncestor else {
            throw GateBlocked("The native drag source or destination is unavailable.")
        }
        let localStart = sourcePoint ?? NSPoint(x: source.bounds.midX, y: source.bounds.midY)
        guard source.bounds.contains(localStart), destination.visibleRect.contains(point) else {
            throw GateBlocked("The native drag endpoints are clipped.")
        }
        let start = source.convert(localStart, to: nil), end = destination.convert(point, to: nil)
        for endpoint in [start, end] {
            let location = root.convert(endpoint, from: nil)
            guard root.bounds.contains(location), root.hitTest(root.convert(location, to: root.superview)) != nil else { throw GateBlocked("The drag endpoint cannot receive pointer input.") }
        }
        for step in 0...13 {
            let fraction = CGFloat(min(step, 12)) / 12
            let location = NSPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            let type: NSEvent.EventType = step == 0 ? .leftMouseDown : step == 13 ? .leftMouseUp : .leftMouseDragged
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                eventNumber: step, clickCount: 1, pressure: step == 13 ? 0 : 1) else { throw GateBlocked("The drag event could not be created.") }
            NSApp.postEvent(event, atStart: false)
            try await Task.sleep(for: .milliseconds(30))
        }
        interactions.append(["kind": "cross-view-drag", "id": id, "destination": label,
            "sourcePoint": [start.x, start.y], "destinationPoint": [end.x, end.y], "queuedEvents": 14, "settle": settled])
        try persist()
    }

    func fill(_ id: String, value: String, in target: NSWindow, requireFocusExit: Bool = false,
              commitByClicking: String? = nil, commitByTyping: Bool = false) async throws {
        _ = try await editField(id, value: value, in: target, requireFocusExit: requireFocusExit,
                                commitByClicking: commitByClicking, commitByTyping: commitByTyping, observeTab: false, arrival: nil)
    }

    func fillFields(_ fields: [(id: String, value: String)], in target: NSWindow) async throws {
        var arrival: TabArrival?
        for field in fields {
            arrival = try await editField(field.id, value: field.value, in: target, requireFocusExit: true,
                                          commitByClicking: nil, commitByTyping: false, observeTab: true, arrival: arrival)
        }
    }

    private struct TabArrival {
        let source: String
        let window: NSWindow
        let field: NSTextField
        let editor: NSTextView
    }

    private func editableOwner(_ id: String, in target: NSWindow) -> NSView? {
        guard let root = target.contentView, let frame = WorkspaceUIAcceptance.probeFrame(identifier: id, in: target) else { return nil }
        let candidates = views(root).filter { view in
            let text = view as? NSTextView
            let editable = (view as? NSTextField)?.isEditable == true || (text?.isEditable == true && text?.isFieldEditor == false)
            let container = NativeAcceptancePointer.editingContainer(of: view)
            let bounds = container.convert(container.bounds, to: root)
            return editable && !view.isHiddenOrHasHiddenAncestor && frame.insetBy(dx: -1, dy: -1).contains(bounds)
                && bounds.contains(NSPoint(x: frame.midX, y: frame.midY))
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private func focusedField(_ id: String, in target: NSWindow) -> (owner: NSView, editor: NSTextView)? {
        guard let owner = editableOwner(id, in: target), let first = target.firstResponder as? NSTextView, first.isEditable,
              (owner as? NSTextField)?.currentEditor() === first || owner === first else { return nil }
        return (owner, first)
    }

    private func tabFocus(_ arrival: TabArrival, for id: String, in target: NSWindow) async throws -> [String: Any]? {
        try await reveal(id, in: target)
        guard arrival.window === target, let active = focusedField(id, in: target),
              active.owner === arrival.field, active.editor === arrival.editor else { return nil }
        let settled = try await settle(id, in: target)
        return try await refused(settled, id) {
            guard state(id, in: target) == true, let marker = probe(id, in: target) else {
                throw GateBlocked("The field reached by Tab is disabled or missing: " + id)
            }
            var evidence = try NativeAcceptancePointer.tabTarget(marker, field: arrival.field, editor: arrival.editor, window: target)
            try visible([id], in: target)
            evidence["settle"] = settled
            return evidence
        }
    }

    private func editField(_ id: String, value: String, in target: NSWindow, requireFocusExit: Bool,
                           commitByClicking: String?, commitByTyping: Bool, observeTab: Bool,
                           arrival: TabArrival?) async throws -> TabArrival? {
        var focusTarget: [String: Any]?
        if let arrival { focusTarget = try await tabFocus(arrival, for: id, in: target) }
        if focusTarget == nil {
            let transaction = try NativeAcceptancePointer.claim()
            defer { NativeAcceptancePointer.release(transaction) }
            try await click(id, in: target, transaction: transaction, editingText: true)
        }
        var owner: NSView?
        var editor: NSTextView?
        @MainActor final class EditingTrace { var end: [String: Any]? }
        let trace = EditingTrace()
        func ownership() -> Bool {
            guard let owner, let editor, target.firstResponder === editor, editor.isEditable else { return false }
            if let field = owner as? NSTextField { return field.currentEditor() === editor }
            return owner === editor
        }
        func evidence(_ step: String) {
            let font = (owner as? NSTextField)?.font ?? (owner as? NSTextView)?.font
            latestField = ["id": id, "stage": step, "expected": value, "actual": text(id, in: target) ?? "<missing>",
                "editorText": editor?.string ?? "<missing>", "owner": owner.map { String(describing: type(of: $0)) } ?? "none",
                "ownsEditor": ownership(), "window": target.windowNumber,
                "fontPointSize": font?.pointSize as Any? ?? NSNull(),
                "firstResponder": target.firstResponder.map { String(describing: type(of: $0)) } ?? "none"]
            if let end = trace.end { latestField["endEditing"] = end }
        }
        try await wait("focus exact field " + id) {
            let active = self.focusedField(id, in: target)
            owner = active?.owner
            editor = active?.editor
            if focusTarget != nil, owner !== arrival?.field || editor !== arrival?.editor {
                evidence("focus")
                return false
            }
            evidence("focus")
            let font = (owner as? NSTextField)?.font ?? (owner as? NSTextView)?.font
            let scale = self.interfaceScale()
            return ownership() && font.map { abs($0.pointSize - AppTheme.Typography.ui * scale) < 0.5 } == true
        }
        var observer: NSObjectProtocol?
        if let field = owner as? NSTextField {
            observer = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification,
                object: field, queue: .main) { note in
                let movement = note.userInfo?["NSTextMovement"] as? Int
                MainActor.assumeIsolated {
                    trace.end = ["uptime": ProcessInfo.processInfo.systemUptime, "fieldEnabled": field.isEnabled,
                        "attached": field.window === target, "keyWindow": target.isKeyWindow,
                        "movement": movement as Any? ?? NSNull(),
                        "sceneReady": self.state("spatial.scene", in: target) as Any? ?? NSNull()]
                }
            }
        }
        defer { if let observer { NotificationCenter.default.removeObserver(observer) } }
        try key(0, "a", modifiers: .command, in: target)
        try await wait("select all " + id) {
            evidence("select-all")
            return ownership() && editor?.selectedRange() == NSRange(location: 0, length: (editor!.string as NSString).length)
        }
        try key(51, "\u{7f}", in: target)
        try await wait("clear " + id) { evidence("clear"); return ownership() && editor?.string == "" }
        for character in value {
            if character == "\n", owner is NSTextField {
                try key(36, "\r", in: target)
            } else {
                try key(0, String(character), in: target)
            }
        }
        try await wait("type " + id) { evidence("type"); return ownership() && editor?.string == value }
        // A text editor (Tab would type into it) or a caller-declared live field is committed by typing alone.
        let textArea = (owner as? NSTextView).map { !$0.isFieldEditor } == true
        let typed = textArea || (commitByTyping && !observeTab)
        if typed, requireFocusExit, commitByClicking == nil {
            throw GateBlocked("A typed commit keeps focus in the field; name the control whose click leaves it: " + id)
        }
        var tabDelivery: [String: Double]?
        if let commitByClicking {
            try await click(commitByClicking, in: target, enabled: false)
        } else if observeTab {
            tabDelivery = try await postTab(from: id, in: target, ownsEditor: ownership)
        } else if !typed {
            try key(48, "\t", in: target)
        }
        try await wait("field value after commit input " + id) {
            evidence("commit-requested")
            return self.text(id, in: target) == value && (!ownership() || (!requireFocusExit && editor?.string == value))
        }
        latestField["commitInput"] = commitByClicking.map { "Pointer:" + $0 } ?? (typed && !observeTab ? "Typing" : "Tab")
        latestField["requiresFocusExit"] = requireFocusExit
        latestField["focusLeftTarget"] = !ownership()
        if let tabDelivery {
            latestField["tabDelivery"] = tabDelivery
            latestField["focusInput"] = focusTarget == nil ? "Pointer" : "Tab:" + (arrival?.source ?? "")
            latestField["tabTarget"] = focusTarget
        }
        interactions.append(["kind": "text", "field": latestField])
        try persist()
        guard observeTab, let root = target.contentView, let next = target.firstResponder as? NSTextView,
              next.isFieldEditor else { return nil }
        let fields = views(root).compactMap { $0 as? NSTextField }.filter { $0.currentEditor() === next }
        guard fields.count == 1, let field = fields.first else { return nil }
        return TabArrival(source: id, window: target, field: field, editor: next)
    }

    private func postTab(from id: String, in target: NSWindow, ownsEditor: @escaping @MainActor () -> Bool) async throws -> [String: Double] {
        @MainActor final class Receipt {
            var posted: [NSEvent] = []
            var down: TimeInterval?
            var up: TimeInterval?
        }
        let receipt = Receipt(), number = target.windowNumber
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            let type = event.type.rawValue, code = event.keyCode, window = event.windowNumber, stamp = event.timestamp
            MainActor.assumeIsolated {
                guard window == number, code == 48,
                      target.isKeyWindow, receipt.posted.contains(where: { posted in
                          // AppKit can truncate the queued timestamp to nanoseconds.
                          posted.type.rawValue == type && abs(posted.timestamp - stamp) <= max(1e-9, stamp.ulp)
                      }) else { return }
                if type == NSEvent.EventType.keyDown.rawValue, receipt.down == nil, ownsEditor() { receipt.down = stamp }
                if type == NSEvent.EventType.keyUp.rawValue, receipt.down != nil { receipt.up = stamp }
            }
            return event
        }
        guard let monitor else { throw GateBlocked("The native Tab input cannot be observed.") }
        defer { NSEvent.removeMonitor(monitor) }
        receipt.posted = try key(48, "\t", in: target)
        try await wait("Tab delivery from " + id) { receipt.up != nil }
        guard let down = receipt.down, let up = receipt.up else { throw GateBlocked("Tab did not complete in the original window.") }
        return ["keyDown": down, "keyUp": up]
    }

    func menu(_ id: String, title: String, in target: NSWindow, preDown: (() -> Bool)? = nil) async throws {
        try await selectMenu(id, path: [title], context: false, in: target, preDown: preDown)
    }

    func menu(_ id: String, path: [String], in target: NSWindow) async throws {
        try await selectMenu(id, path: path, context: false, in: target)
    }

    func contextMenu(_ id: String, path: [String], in target: NSWindow, preDown: (() -> Bool)? = nil) async throws {
        try await selectMenu(id, path: path, context: true, in: target, preDown: preDown)
    }

    func contextMenu(path: [String], in target: NSWindow, open: @escaping () throws -> Void) async throws {
        try await selectMenu("timeline.context", path: path, context: true, in: target, open: open)
    }

    private func selectMenu(_ id: String, path: [String], context: Bool, in target: NSWindow,
                            preDown: (() -> Bool)? = nil, open: (() throws -> Void)? = nil) async throws {
        guard !path.isEmpty else { throw GateBlocked("A native menu choice needs an item.") }
        let navigator = NativeMenuKeyboardPath(path: path.map { .title($0) }, press: { code, characters in
            _ = try self.key(code, characters, in: target)
        })
        defer { navigator.close() }
        var settled: [String: Any]?
        if let open { try open() }
        else if context {
            try await reveal(id, in: target)
            let current = try await settle(id, in: target)
            settled = current
            try await refused(current, id) { try visible([id], in: target) }
            guard target.isKeyWindow, let view = probe(id, in: target) else { throw GateBlocked("No native context-menu target.") }
            if let preDown, !preDown() { throw NativeAcceptancePointer.actionNotReady }
            let location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .rightMouseDown ? 1 : 0) else {
                    throw GateBlocked("Could not create the native context-menu pointer event.")
                }
                NSApp.postEvent(event, atStart: false)
            }
        } else { try await click(id, in: target, preDown: preDown) }
        var failure: (any Error)?
        do {
            try await wait("native menu " + path.joined(separator: " / ")) { navigator.done }
            _ = try navigator.requireChoice()
        } catch { navigator.root?.cancelTracking(); failure = error }
        let kind = failure != nil ? "menu-attempt-failed" : context ? "context-menu" : "menu"
        let row: [String: Any] = ["kind": kind, "id": id, "item": path.last!, "path": path,
            "titles": navigator.menus.first ?? [], "menus": navigator.menus, "closed": navigator.closed, "settle": settled ?? [:]]
        interactions.append(row.merging(navigator.evidence) { current, _ in current })
        try persist()
        if let failure { throw failure }
    }

    struct BoardPosition {
        let scroll: NSScrollView
        let clip: NSClipView
        let origin: NSPoint
        let targetOrigin: NSPoint
        let read: Int
        let scale: CGFloat

        func preserves(_ previous: Self) -> Bool {
            guard previous.scroll === scroll, previous.clip === clip, previous.scale == scale, read > previous.read else { return false }
            let limit = 1 / scale
            return abs(origin.x - previous.origin.x) <= limit && abs(origin.y - previous.origin.y) <= limit
                && abs(targetOrigin.x - previous.targetOrigin.x) <= limit && abs(targetOrigin.y - previous.targetOrigin.y) <= limit
        }

        var evidence: [String: Any] {
            ["scroll": String(describing: ObjectIdentifier(scroll)), "clip": String(describing: ObjectIdentifier(clip)),
             "origin": [origin.x, origin.y], "targetOrigin": [targetOrigin.x, targetOrigin.y], "read": read, "backingScale": scale]
        }
    }

    func storyboardPosition(_ control: String) -> BoardPosition? {
        guard let root = window.contentView, let target = probe(control, in: window), let scroll = target.enclosingScrollView,
              fullyVisible(target, root: root), scroll === probe("storyboard.board.content", in: window)?.enclosingScrollView,
              state("storyboard.board.read", in: window) == true,
              let read = Int(text("storyboard.board.read", in: window) ?? ""), read > 0,
              window.backingScaleFactor.isFinite, window.backingScaleFactor > 0 else { return nil }
        let clip = scroll.contentView
        return BoardPosition(scroll: scroll, clip: clip, origin: clip.bounds.origin, targetOrigin: target.convert(target.bounds, to: root).origin,
                             read: read, scale: window.backingScaleFactor)
    }

    /// The anchors of all Board tiles in reading order: every moment, or the shot itself while it has none.
    static func storyboardTiles(_ shots: [StoryboardTimingV1.PlannedShot]) -> [String] {
        shots.flatMap { shot in shot.moments.isEmpty ? ["storyboard.plan." + shot.id] : shot.moments.map { "storyboard.moment." + $0.id } }
    }

    func revealStoryboardMoment(_ control: String, momentID: String, tiles: [String], fingerprint: String) async throws {
        let contentID = "storyboard.board.content"
        guard let targetIndex = tiles.firstIndex(of: "storyboard.moment." + momentID) else { throw GateBlocked("The target moment is absent from the saved Board.") }
        let token = try NativeAcceptancePointer.claim()
        defer { NativeAcceptancePointer.release(token) }
        func current() -> Bool {
            window.isKeyWindow && window.attachedSheet == nil && text("storyboard.v2.workspace", in: window) == fingerprint
                && (probe(contentID, in: window) as? AppRelaunchClickProbeView)?.acceptanceText == fingerprint
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 60 * NativeAcceptancePatience.factor
        var last: [String: Any] = ["momentID": momentID, "control": control, "expectedFingerprint": fingerprint]
        var windowSettle: [String: Any]?
        do {
            try await waitForPresentation(of: window, control: contentID, ready: current)
            while ProcessInfo.processInfo.systemUptime < deadline {
                guard current(), let marker = probe(contentID, in: window), let root = window.contentView,
                      let scroll = marker.enclosingScrollView, let document = scroll.documentView,
                      let screen = NSScreen.screens.first else { throw GateBlocked("The saved Board scroll view changed.") }
                if let target = probe(control, in: window), target.enclosingScrollView === scroll { return }
                let clip = scroll.contentView
                let viewport = clip.bounds
                func visibleTilesNow() -> [Int] {
                    let rows = self.views(document).compactMap { $0 as? AppRelaunchClickProbeView }.filter {
                        $0.enclosingScrollView === scroll && !$0.isHiddenOrHasHiddenAncestor
                            && $0.bounds.width > 0 && $0.bounds.height > 0 && $0.convert($0.bounds, to: clip).intersects(clip.visibleRect)
                    }
                    let ids = Set(rows.compactMap { $0.identifier?.rawValue })
                    return tiles.indices.filter { ids.contains(tiles[$0]) }
                }
                let visibleTiles = visibleTilesNow()
                last["visibleTiles"] = visibleTiles.map { tiles[$0] }
                last["viewport"] = rect(viewport)
                if visibleTiles.contains(targetIndex) {
                    try await wait("sketch menu in visible moment " + momentID, seconds: 3) {
                        current() && (self.probe(control, in: self.window) != nil || !visibleTilesNow().contains(targetIndex))
                    }
                    continue
                }
                guard let first = visibleTiles.first, let final = visibleTiles.last,
                      targetIndex < first || targetIndex > final,
                      let wheelPoint = exposedWheelPoint(in: clip, scroll: scroll, root: root, window: window) else {
                    throw GateBlocked("The saved moment cannot be located relative to the visible Board.")
                }
                let forward = targetIndex > final
                let amount = Int32(min(72, max(1, viewport.height / 6)))
                let delta = forward ? -amount : amount
                let point = window.convertPoint(toScreen: clip.convert(wheelPoint, to: nil))
                let quartz = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
                let documentFrame = document.frame
                @MainActor final class Delivery { var armed = false; var ended = false }
                let delivery = Delivery()
                let observer = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveScrollNotification,
                    object: scroll, queue: .main) { _ in MainActor.assumeIsolated { if delivery.armed { delivery.ended = true } } }
                defer { NotificationCenter.default.removeObserver(observer) }
                if windowSettle == nil {
                    windowSettle = try await settle(nil, in: window, at: point, transaction: token)
                    last["windowSettle"] = windowSettle
                }
                let sent = try await postWheel(delta: delta, at: quartz, in: window, transaction: token) {
                    guard current(), self.window.contentView === root, self.probe(contentID, in: self.window) === marker,
                          marker.enclosingScrollView === scroll, scroll.contentView === clip, scroll.documentView === document else {
                        throw GateBlocked("The Board changed before wheel input.")
                    }
                    guard self.probe(control, in: self.window) == nil, visibleTilesNow() == visibleTiles,
                          clip.bounds == viewport, document.frame == documentFrame,
                          self.window.convertPoint(toScreen: clip.convert(wheelPoint, to: nil)) == point,
                          self.ownsWheel(at: wheelPoint, clip: clip, scroll: scroll, root: root, window: self.window) else { return false }
                    delivery.armed = true
                    return true
                }
                if !sent {
                    try await waitForPresentation(of: window, control: contentID, ready: current)
                    continue
                }
                var geometry: [NSRect] = []
                var since = 0.0
                do {
                    try await wait("native Board scroll towards " + momentID, seconds: 3) {
                        guard current(), self.probe(contentID, in: self.window) === marker, scroll.contentView === clip,
                              scroll.documentView === document else { return false }
                        // The lazy Board re-anchors its coordinates as rows load, so a realized target counts as arrival.
                        let arrived = self.probe(control, in: self.window)?.enclosingScrollView === scroll
                        let movement = clip.bounds.minY - viewport.minY
                        guard arrived || (delivery.ended && (forward == clip.isFlipped ? movement : -movement) > 0) else { return false }
                        let observed = [clip.bounds, clip.frame, document.frame]
                        let now = ProcessInfo.processInfo.systemUptime
                        if geometry != observed { geometry = observed; since = now; return false }
                        return now - since >= 0.25
                    }
                } catch {
                    let stalled: [String: Any] = ["delta": delta, "ended": delivery.ended, "flipped": clip.isFlipped, "after": rect(clip.bounds),
                        "current": current(), "sameMarker": probe(contentID, in: window) === marker,
                        "sameClip": scroll.contentView === clip, "sameDocument": scroll.documentView === document,
                        "documentBefore": rect(documentFrame), "documentAfter": rect(document.frame),
                        "targetInScroll": probe(control, in: window)?.enclosingScrollView === scroll,
                        "visibleAfter": visibleTilesNow().map { tiles[$0] }]
                    last["stalledScroll"] = stalled
                    throw error
                }
                let arrived = probe(control, in: window)?.enclosingScrollView === scroll
                try record("native Board scroll towards saved moment", fields: ["momentID": momentID, "control": control,
                    "fingerprint": fingerprint, "delta": delta, "before": rect(viewport), "after": rect(clip.bounds),
                    "ended": delivery.ended, "arrived": arrived,
                    "documentBefore": rect(documentFrame), "documentAfter": rect(document.frame),
                    "windowSettle": last.removeValue(forKey: "windowSettle") ?? [String: Any]()])
            }
            throw GateBlocked("The saved Storyboard moment did not appear after native scrolling.")
        } catch {
            last["displayedFingerprint"] = text("storyboard.v2.workspace", in: window) ?? ""
            last["contentFingerprint"] = text(contentID, in: window) ?? ""
            last["windowKey"] = window.isKeyWindow
            last["sheetPresent"] = window.attachedSheet != nil
            last["controlFound"] = probe(control, in: window) != nil
            last["controlEnabled"] = state(control, in: window) == true
            try record("saved Storyboard moment unavailable", fields: last)
            throw error
        }
    }

    func waitForSpatialLocations(_ scene: SpatialSceneHead, prefix: String, in sheet: NSWindow) async throws {
        let locations = prefix + "locations"
        try await wait("read saved locations for " + prefix) {
            self.state(locations, in: sheet) == true || self.text(prefix + "failure", in: sheet) != nil
        }
        if let failure = text(prefix + "failure", in: sheet) { throw GateBlocked(failure) }
        guard text(locations, in: sheet)?.components(separatedBy: "\n").contains(scene.selectionIdentity) == true else {
            throw GateBlocked("The saved location revision is missing from the picker: " + scene.name)
        }
    }

    func chooseSpatialCamera(scene: SpatialSceneHead, cameraID: String, cameraTitle: String,
                             prefix: String, locationControl: String, in sheet: NSWindow) async throws {
        let location = prefix + locationControl
        func choose(_ control: String, title: String, selected: String, options: String, identity: String,
                    locationSelected: Bool) async throws {
            func ready() -> Bool {
                sheet.sheetParent === window && window.attachedSheet === sheet && sheet.isKeyWindow
                    && state(control, in: sheet) == true
                    && text(prefix + options, in: sheet)?.components(separatedBy: "\n").contains(identity) == true
                    && (!locationSelected || text(location, in: sheet) == scene.id.uuidString)
            }
            try await wait("saved choices available for " + control) {
                ready() || self.text(prefix + "failure", in: sheet) != nil
            }
            if !ready(), let failure = text(prefix + "failure", in: sheet) { throw GateBlocked(failure) }
            try await waitForPresentation(of: sheet, control: control, ready: ready)
            try await menu(control, title: title, in: sheet, preDown: ready)
            try await wait("picker binding " + control) { self.text(control, in: sheet) == selected }
        }
        try await choose(location, title: scene.name, selected: scene.id.uuidString, options: "locations",
                         identity: scene.selectionIdentity, locationSelected: false)
        try await choose(prefix + "camera", title: cameraTitle, selected: cameraID, options: "cameras",
                         identity: cameraID, locationSelected: true)
    }

    func picker(_ id: String, title: String, expected: String, in target: NSWindow) async throws {
        try await menu(id, title: title, in: target)
        try await wait("picker binding " + id) { self.text(id, in: target) == expected }
    }

    // An adaptive choice shows segments when they fit and a pop-up menu otherwise.
    func choice(_ id: String, title: String, titles: [String], in target: NSWindow) async throws {
        try await reveal(id, in: target)
        guard let view = probe(id, in: target), let root = target.contentView else {
            throw GateBlocked("The native choice control is unavailable: " + id)
        }
        let frame = view.convert(view.bounds, to: root)
        let segmented = views(root).contains { candidate in
            guard let control = candidate as? NSSegmentedControl, !control.isHiddenOrHasHiddenAncestor else { return false }
            return frame.insetBy(dx: -1, dy: -1).contains(control.convert(control.bounds, to: root))
        }
        if segmented {
            try await segment(id, title: title, titles: titles, in: target)
        } else {
            try await picker(id, title: title, expected: title, in: target)
        }
        try record("adaptive choice", fields: ["id": id, "title": title, "style": segmented ? "segmented" : "menu"])
    }

    func segment(_ id: String, title: String, titles: [String], expected: String? = nil, in target: NSWindow) async throws {
        try await reveal(id, in: target)
        let settled = try await settle(id, in: target)
        try await refused(settled, id) { try visible([id], in: target) }
        guard let segmentIndex = titles.firstIndex(of: title), let view = probe(id, in: target), let root = target.contentView else {
            throw GateBlocked("The native segmented control is unavailable: " + id)
        }
        let frame = view.convert(view.bounds, to: root)
        let controls = views(root).compactMap { $0 as? NSSegmentedControl }.filter { control in
            !control.isHiddenOrHasHiddenAncestor && frame.insetBy(dx: -1, dy: -1).contains(control.convert(control.bounds, to: root))
                && control.segmentCount == titles.count
                && (0..<control.segmentCount).map { control.label(forSegment: $0) } == titles.map(Optional.some)
        }
        guard controls.count == 1, let control = controls.first, control.isEnabled, control.isEnabled(forSegment: segmentIndex) else {
            throw GateBlocked("The actual segmented control does not match its visible labels: " + id)
        }
        var pending: [any NSAccessibilityProtocol] = [control]
        var visited = Set<ObjectIdentifier>()
        var matches: [NSRect] = []
        var observed: [[String: Any]] = []
        while let element = pending.popLast(), visited.count < 64 {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            let label = element.accessibilityLabel() ?? "", itemTitle = element.accessibilityTitle() ?? ""
            let screenFrame = element.accessibilityFrame()
            let enabled = element.isAccessibilityEnabled()
            let geometry = segmentInteractionGeometry(screenFrame, control: control, segmentIndex: segmentIndex, probe: view, in: target)
            var observation = geometry.evidence
            observation["label"] = label
            observation["title"] = itemTitle
            observation["accessibilityEnabled"] = enabled
            observed.append(observation)
            if ObjectIdentifier(element) != ObjectIdentifier(control), [label, itemTitle].contains(title),
               screenFrame.width > 0 && screenFrame.height > 0 && enabled,
               let candidate = geometry.frame, !matches.contains(candidate) { matches.append(candidate) }
            pending += (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        }
        interactions.append(["kind": "segment-accessibility", "id": id, "item": title, "elements": observed])
        try persist()
        guard matches.count == 1, let selected = matches.first else {
            throw GateBlocked("The actual segment has no unique visible accessibility frame: " + title)
        }
        let fraction = NSPoint(x: (selected.midX - view.bounds.minX) / view.bounds.width,
                               y: (selected.midY - view.bounds.minY) / view.bounds.height)
        // The segment, not the control centre, is where the user would press.
        let segmentSettle = try await settle(id, in: target, fraction: fraction)
        let segmentPoint = view.convert(NSPoint(x: selected.midX, y: selected.midY), to: nil)
        let hit = try await refused(segmentSettle, id) { () throws -> NSView in
            guard probe(id, in: target) === view, view.convert(view.bounds, to: root) == frame else {
                throw GateBlocked("The actual segment moved while it settled: " + title)
            }
            guard state(id, in: target) == true, fullyVisible(control, root: root),
                  NSWindow.windowNumber(at: target.convertPoint(toScreen: segmentPoint), belowWindowWithWindowNumber: 0) == target.windowNumber,
                  let segmentHit = root.hitTest(root.convert(root.convert(segmentPoint, from: nil), to: root.superview)),
                  segmentHit === control || segmentHit.isDescendant(of: control),
                  WorkspaceUIAcceptance.click(identifier: id, in: target, fraction: fraction) == nil else {
                throw GateBlocked("The actual segment cannot receive pointer input: " + title)
            }
            return segmentHit
        }
        let point = root.convert(segmentPoint, from: nil)
        interactions.append(["kind": "pointer", "id": id, "window": target.windowNumber,
            "frame": rect(frame), "point": [point.x, point.y], "hitClass": String(describing: type(of: hit)), "settle": settled,
            "segmentSettle": segmentSettle])
        try persist()
        try await wait("native segment selected " + title) {
            control.selectedSegment == segmentIndex && self.text(id, in: target) == (expected ?? title)
        }
    }

    func segmentInteractionGeometry(_ screenFrame: NSRect, control: NSSegmentedControl, segmentIndex: Int,
                                    probe: NSView, in target: NSWindow) -> (frame: NSRect?, evidence: [String: Any]) {
        var evidence: [String: Any] = ["screenFrame": rect(screenFrame).map { $0.isFinite ? $0 as Any : String(describing: $0) }, "probeBounds": rect(probe.bounds),
            "controlBounds": rect(control.bounds), "controlVisibleRect": rect(control.visibleRect),
            "controlFrameInProbe": rect(control.convert(control.bounds, to: probe)), "controlEnabled": control.isEnabled]
        func rejected(_ reason: String) -> (frame: NSRect?, evidence: [String: Any]) {
            evidence["rejection"] = reason
            return (nil, evidence)
        }
        guard control.window === target, probe.window === target, let root = target.contentView else {
            return rejected("different-window")
        }
        guard (0..<control.segmentCount).contains(segmentIndex) else { return rejected("invalid-segment") }
        evidence["segmentEnabled"] = control.isEnabled(forSegment: segmentIndex)
        guard control.isEnabled, control.isEnabled(forSegment: segmentIndex) else { return rejected("disabled-control-or-segment") }
        guard [screenFrame.minX, screenFrame.minY, screenFrame.width, screenFrame.height].allSatisfy(\.isFinite),
              screenFrame.width > 0, screenFrame.height > 0 else { return rejected("invalid-accessibility-frame") }
        let native = control.convert(target.convertFromScreen(screenFrame), from: nil)
        // AX frames include native decoration beyond the control's pointer bounds.
        let interaction = native.intersection(control.bounds)
        evidence["nativeAccessibilityFrame"] = rect(native)
        evidence["localFrame"] = rect(probe.convert(native, from: control))
        guard !interaction.isNull, interaction.width > 0, interaction.height > 0 else { return rejected("no-native-intersection") }
        let local = probe.convert(interaction, from: control)
        evidence["nativeInteractionFrame"] = rect(interaction)
        evidence["interactionFrame"] = rect(local)
        guard fullyVisible(control, root: root), control.visibleRect.contains(control.bounds) else {
            return rejected("clipped-or-hidden-native-control")
        }
        guard control.bounds.contains(NSPoint(x: native.midX, y: native.midY)) else { return rejected("accessibility-center-outside-control") }
        guard control.visibleRect.contains(interaction), probe.bounds.contains(local) else { return rejected("interaction-outside-probe") }
        let hit = root.hitTest(control.convert(NSPoint(x: interaction.midX, y: interaction.midY), to: root.superview))
        evidence["hitClass"] = hit.map { String(describing: type(of: $0)) } ?? "none"
        guard let hit, hit === control || hit.isDescendant(of: control) else { return rejected("covered-pointer-target") }
        evidence["rejection"] = ""
        return (local, evidence)
    }

    private static var dialogTestIndex = 0

    private func waitForPanelDismissal(_ panel: NSSavePanel, number: Int,
                                       parent: NSWindow, returnsToParent: Bool) async throws {
        guard number > 0 else { throw GateBlocked("The native file panel has no window number.") }
        try await wait("native file panel dismissed", seconds: 30) {
            guard !panel.isVisible, !returnsToParent || parent.isKeyWindow,
                  let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]], !rows.isEmpty else { return false }
            return rows.allSatisfy { row in
                guard let listed = row[kCGWindowNumber as String] as? NSNumber else { return false }
                return listed.intValue != number
            }
        }
    }

    private func observeTestPanel(_ panel: NSSavePanel, selection: URL?, parent: NSWindow,
                                     returnsToParent: Bool) async throws -> Bool {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["NGV_FILE_DIALOG_EVIDENCE"] else { return false }
        let scenario = environment["NGV_FILE_DIALOG_TEST_CASE"]
        // The owner films run as sections, each with its own scenario "<case>.<section>".
        let section = ["corefilmreview.", "filmreview.", "performance."].contains { scenario?.hasPrefix($0) == true }
        guard ["musicvideo-intake", "private-audio", "bpy", "bpy-storage-isolation", "aienhanced", "analysis", "animatedstill", "appnle",
               "framecontinuation", "frames", "genericnle", "hoststates", "medialibrary", "nativeextension", "performanceroles", "settings"].contains(scenario ?? "") || section else {
            throw GateBlocked("Unknown native dialog test case.")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        Self.dialogTestIndex += 1
        let index = Self.dialogTestIndex
        let prefix = "file-panel-\(index)-"
        let isOpen = panel is NSOpenPanel
        let action = selection == nil ? "cancel" : (isOpen ? "open" : "save")
        let marker = root.appendingPathComponent(prefix + "visible.json")
        let panels = NSApp.windows.compactMap { $0 as? NSSavePanel }.filter(\.isVisible)
        guard panels.count == 1, panels.first === panel else { throw GateBlocked("The UI test has no unique visible file panel.") }
        let number = panel.windowNumber
        let identity: [String: Any] = ["step": index, "pid": ProcessInfo.processInfo.processIdentifier,
            "window": number, "action": action]
        try JSONSerialization.data(withJSONObject: identity).write(to: marker, options: .atomic)
        let input = root.appendingPathComponent(prefix + "input.json")
        try await wait("external file panel input", seconds: 90) { FileManager.default.fileExists(atPath: input.path) }
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: input)) as? [String: Any]
        guard receipt?["step"] as? Int == index, receipt?["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier),
              receipt?["window"] as? Int == panel.windowNumber, receipt?["action"] as? String == action else {
            throw GateBlocked("The external file panel observation differs from the active dialog.")
        }
        var pathEditorVerified = false, selectionVerified = false
        if let selection {
            let expected = selection.standardizedFileURL.resolvingSymlinksInPath()
            let typed = isOpen ? selection : selection.deletingLastPathComponent()
            let typedPath = (receipt?["typed"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }
            pathEditorVerified = receipt?["pathField"] as? String == "PathTextField"
                && typedPath == typed.standardizedFileURL.resolvingSymlinksInPath().path
                && (isOpen || receipt?["filename"] as? String == selection.lastPathComponent)
            guard pathEditorVerified else {
                throw GateBlocked("The external test did not verify the expected path editor contents.")
            }
            try await wait("exact external file selection") {
                panel.isVisible && panel.url?.standardizedFileURL.resolvingSymlinksInPath().path == expected.path
            }
            try capture(isOpen ? "file-selected" : "save-selected", target: panel)
        }
        var observed = identity
        if let selection {
            let selected = panel.url?.standardizedFileURL.resolvingSymlinksInPath().path
            observed["selected"] = selected
            selectionVerified = selected == selection.standardizedFileURL.resolvingSymlinksInPath().path
        }
        try JSONSerialization.data(withJSONObject: observed).write(to: root.appendingPathComponent(prefix + "observed"), options: .atomic)
        try await waitForPanelDismissal(panel, number: number, parent: parent, returnsToParent: returnsToParent)
        if isOpen || selection == nil {
            let cancelled = selection == nil
            let name = prefix + (cancelled ? "cancel-action.json" : "default-action.json")
            let url = root.appendingPathComponent(name)
            try await wait("external file panel key delivery", seconds: 30) { FileManager.default.fileExists(atPath: url.path) }
            let key = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            guard key?[cancelled ? "sentEscape" : "sentReturn"] as? Bool == true,
                  key?["window"] as? Int == number,
                  (key?["visibleTargetWindows"] as? [Int])?.first == number else {
                throw GateBlocked("The external key delivery does not match the dismissed file panel.")
            }
        }
        var interaction: [String: Any] = ["dialogTestStep": index, "externalInput": input.lastPathComponent, "dismissedWindow": number]
        if let selection, isOpen {
            interaction.merge(["kind": "file-panel", "path": selection.lastPathComponent, "selectedURLVerified": selectionVerified,
                               "nativePathEditorVerified": pathEditorVerified]) { _, value in value }
        } else if let selection {
            interaction.merge(["kind": "save-panel", "filename": selection.lastPathComponent, "exactURLVerified": selectionVerified,
                               "nativeDirectoryAndFilenameTyped": pathEditorVerified]) { _, value in value }
        } else { interaction["kind"] = "file-panel-cancel" }
        interactions.append(interaction)
        try persist()
        return true
    }

    func chooseFile(_ url: URL?, in sheet: NSWindow, trigger: String? = "storyboard.native-sketch.choose", returnsToParent: Bool = true) async throws {
        if let trigger { try await click(trigger, in: sheet) }
        try await wait("native file panel") { NSApp.windows.contains { ($0 as? NSOpenPanel)?.isVisible == true } }
        guard let panel = NSApp.windows.compactMap({ $0 as? NSOpenPanel }).first(where: \.isVisible) else {
            throw GateBlocked("No actual NSOpenPanel appeared.")
        }
        let number = panel.windowNumber
        try capture("file-panel", target: panel)
        if try await observeTestPanel(panel, selection: url, parent: sheet, returnsToParent: returnsToParent) { return }
        guard let url else {
            try await wait("file panel keyboard focus") { panel.isKeyWindow }
            try cancelWithSystemEscape(panel)
            try await waitForPanelDismissal(panel, number: number, parent: sheet, returnsToParent: true)
            return
        }
        try key(5, "G", modifiers: [.command, .shift], in: panel)
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetMessagingTimeout(app, 1)
        var focused: AXUIElement?
        var localEditor: NSTextView?
        func recordPath(_ stage: String) {
            latestField = ["id": "native-open-panel.path", "stage": stage, "expected": url.path,
                "actual": localEditor?.string ?? focused.flatMap { self.axValue($0, kAXValueAttribute) as? String } ?? "<missing>",
                "selectedURL": panel.url?.path ?? "<none>", "panel": panel.windowNumber,
                "firstResponder": String(describing: NSApp.keyWindow?.firstResponder)]
        }
        try await wait("Go to Folder text editor") {
            recordPath("focus")
            if let current = NSApp.keyWindow, current === panel || current.sheetParent === panel,
               let editor = current.firstResponder as? NSTextView, editor.isEditable {
                localEditor = editor; return true
            }
            guard let element = self.axElement(app, kAXFocusedUIElementAttribute),
                  let role = self.axValue(element, kAXRoleAttribute) as? String,
                  [kAXTextFieldRole, kAXComboBoxRole].contains(role) else { return false }
            focused = element; return true
        }
        let inputWindow = NSApp.keyWindow ?? panel
        try key(0, "a", modifiers: .command, in: inputWindow)
        for character in url.path { try key(0, String(character), in: inputWindow) }
        try await wait("file path typed in native editor") {
            recordPath("typed")
            if let localEditor { return inputWindow.firstResponder === localEditor && localEditor.string == url.path }
            guard let focused else { return false }
            return self.axValue(focused, kAXValueAttribute) as? String == url.path
        }
        let typedPath = localEditor?.string ?? focused.flatMap { self.axValue($0, kAXValueAttribute) as? String }
        try key(36, "\r", in: inputWindow)
        try await wait("native file selected") { recordPath("selected"); return panel.url?.standardizedFileURL.resolvingSymlinksInPath() == url.standardizedFileURL.resolvingSymlinksInPath() }
        let selectedURL = panel.url?.standardizedFileURL.resolvingSymlinksInPath()
        try capture("file-selected", target: panel)
        try key(36, "\r", in: panel)
        try await waitForPanelDismissal(panel, number: number, parent: sheet, returnsToParent: returnsToParent)
        interactions.append(["kind": "file-panel", "path": url.lastPathComponent,
            "selectedURLVerified": selectedURL == url.standardizedFileURL.resolvingSymlinksInPath(),
            "nativePathEditorVerified": typedPath == url.path])
        try persist()
    }

    func cancelFilePanel(_ panel: NSSavePanel, parent: NSWindow, returnsToParent: Bool = true) async throws {
        let number = panel.windowNumber
        try await wait("file panel keyboard focus") { panel.isVisible && panel.isKeyWindow }
        if try await observeTestPanel(panel, selection: nil, parent: parent, returnsToParent: returnsToParent) { return }
        try cancelWithSystemEscape(panel)
        try await waitForPanelDismissal(panel, number: number, parent: parent, returnsToParent: returnsToParent)
    }

    // File panel content runs in openAndSavePanelService, which ignores events posted inside this process.
    func cancelWithSystemEscape(_ panel: NSSavePanel) throws {
        guard panel.isVisible, panel.isKeyWindow, NSRunningApplication.current.isActive else {
            throw GateBlocked("The file panel to cancel is not the active native window.")
        }
        guard CGPreflightPostEventAccess() else { throw GateBlocked("Cancelling the native file panel needs event-posting permission.") }
        let events = try [true, false].map { (down: Bool) throws -> CGEvent in
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down) else {
                throw GateBlocked("The native Escape key is unavailable.")
            }
            return event
        }
        interactions.append(["kind": "file-panel-cancel", "input": "system-escape", "window": panel.windowNumber])
        try persist()
        for event in events { event.post(tap: .cghidEventTap) }
    }

    /// With `contextItem`, the viewer opens from that item of the control's context menu instead of a click.
    func inspect(_ id: String, contextItem: String? = nil, in parent: NSWindow) async throws {
        if let contextItem { try await contextMenu(id, path: [contextItem], in: parent) }
        else { try await click(id, in: parent) }
        try await wait("image inspection presented") {
            self.state("production.image.rendered", in: parent) == true
                || parent.attachedSheet != nil
        }
        if state("production.image.rendered", in: parent) == true {
            guard let rendered = probe("production.image.rendered", in: parent),
                  rendered.bounds.width > 0, rendered.bounds.height > 0 else {
                throw GateBlocked("The image viewer has no visible rendered image.")
            }
            try visible(["production.image.rendered", "production.image.back"], in: parent)
            try capture("inspect", target: parent)
            try await click("production.image.back", in: parent)
            try await wait("return from image viewer") { self.state("production.image.rendered", in: parent) != true }
            return
        }
        let sheet = try await sheet("production.image-inspection.image", parent: parent)
        try visible(["production.image-inspection.image", "production.image-inspection.close"], in: sheet)
        try capture("inspect", target: sheet)
        try await click("production.image-inspection.close", in: sheet)
        try await wait("close image inspection") { parent.attachedSheet == nil && parent.isKeyWindow }
    }

    func chooseGenericFormat(in home: NSWindow, capture name: String) async throws {
        if InstalledPack.all.isEmpty {
            try await wait("format choices", seconds: 30) {
                guard let format = home.attachedSheet else { return false }
                return self.text("home.format.create", in: format) == "ready"
            }
        }
        let format = try await sheet("home.format.generic", parent: home, waitForControl: true)
        try visible(["home.format.cancel", "home.format.create"], in: format)
        try await click("home.format.generic", in: format)
        try await wait("native Generic format selected") { self.text("home.format.generic", in: format) == "selected" }
        try capture(name, target: format)
        try await click("home.format.create", in: format)
    }

    func saveFile(_ destination: URL, in parent: NSWindow, returnsToParent: Bool = true) async throws {
        try await wait("native save panel") { NSApp.windows.contains { $0 is NSSavePanel && !($0 is NSOpenPanel) && $0.isVisible } }
        let panels = NSApp.windows.compactMap { $0 as? NSSavePanel }.filter { !($0 is NSOpenPanel) && $0.isVisible }
        guard parent.isVisible, panels.count == 1, let panel = panels.first,
              !FileManager.default.fileExists(atPath: destination.path) else {
            throw GateBlocked("The native save panel or its unused output destination is unavailable.")
        }
        let number = panel.windowNumber
        try await wait("save panel keyboard focus") { panel.isKeyWindow }
        try capture("save-panel", target: panel)
        if try await observeTestPanel(panel, selection: destination, parent: parent, returnsToParent: returnsToParent) { return }
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetMessagingTimeout(app, 1)
        let previousEditor = panel.firstResponder as? NSTextView
        let previousDelegate = previousEditor?.delegate as AnyObject?
        let previousFocus = axElement(app, kAXFocusedUIElementAttribute)
        try key(5, "G", modifiers: [.command, .shift], in: panel)
        var folderEditor: NSTextView?
        var focused: AXUIElement?
        try await wait("save panel folder editor") {
            if let current = NSApp.keyWindow, current === panel || current.sheetParent === panel,
               let editor = current.firstResponder as? NSTextView, editor.isEditable,
               editor !== previousEditor || (editor.delegate as AnyObject?) !== previousDelegate {
                folderEditor = editor; return true
            }
            guard let element = self.axElement(app, kAXFocusedUIElementAttribute),
                  previousFocus.map({ !CFEqual($0, element) }) ?? true,
                  let role = self.axValue(element, kAXRoleAttribute) as? String,
                  [kAXTextFieldRole, kAXComboBoxRole].contains(role) else { return false }
            focused = element; return true
        }
        let input = NSApp.keyWindow ?? panel, directory = destination.deletingLastPathComponent()
        try key(0, "a", modifiers: .command, in: input)
        try key(51, "\u{7f}", in: input)
        for character in directory.path { try key(0, String(character), in: input) }
        try await wait("save directory typed") {
            let actual = folderEditor?.string ?? focused.flatMap { self.axValue($0, kAXValueAttribute) as? String }
            self.latestField = ["id": "native-save-panel.directory", "expected": directory.path, "actual": actual ?? "<missing>"]
            return actual == directory.path
        }
        try key(36, "\r", in: input)
        try await wait("save directory selected") { panel.isKeyWindow && panel.directoryURL?.standardizedFileURL.resolvingSymlinksInPath() == directory.standardizedFileURL.resolvingSymlinksInPath() }
        let oldName = panel.nameFieldStringValue
        guard !oldName.isEmpty else { throw GateBlocked("The save panel has no identifiable output name field.") }
        let candidates = panel.contentView.map(views)?.compactMap { $0 as? NSTextField }.filter {
            $0.isEditable && $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == oldName
        } ?? []
        if candidates.count == 1, let field = candidates.first, let root = panel.contentView {
            guard fullyVisible(field, root: root) else { throw GateBlocked("The output filename field is clipped.") }
            try await nativePointer(field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil), in: panel)
            try await wait("output filename field owns keyboard") {
                guard let editor = panel.firstResponder as? NSTextView else { return false }
                return field.currentEditor() === editor && editor.isEditable
            }
        } else {
            var pending = [app], visited: [AXUIElement] = [], matches: [NSRect] = []
            while let element = pending.popLast(), visited.count < 512 {
                guard !visited.contains(where: { CFEqual($0, element) }) else { continue }
                visited.append(element)
                if axValue(element, kAXRoleAttribute) as? String == kAXTextFieldRole,
                   axValue(element, kAXValueAttribute) as? String == oldName,
                   axValue(element, kAXEnabledAttribute) as? Bool == true,
                   let position = axValue(element, kAXPositionAttribute), let size = axValue(element, kAXSizeAttribute),
                   CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
                    var point = CGPoint.zero, dimensions = CGSize.zero
                    if AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
                       let screen = NSScreen.screens.first {
                        let screenFrame = NSRect(x: point.x, y: screen.frame.height - point.y - dimensions.height,
                                                 width: dimensions.width, height: dimensions.height)
                        if panel.frame.contains(screenFrame), dimensions.width > 0, dimensions.height > 0 { matches.append(screenFrame) }
                    }
                }
                pending += axValue(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            guard matches.count == 1, let frame = matches.first else {
                throw GateBlocked("The native output name has no unique visible text field.")
            }
            try await nativePointer(panel.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), in: panel)
            try await wait("accessible output filename owns keyboard") {
                guard let field = self.axElement(app, kAXFocusedUIElementAttribute) else { return false }
                return self.axValue(field, kAXRoleAttribute) as? String == kAXTextFieldRole
                    && self.axValue(field, kAXValueAttribute) as? String == oldName
            }
        }
        try key(0, "a", modifiers: .command, in: panel)
        try key(51, "\u{7f}", in: panel)
        for character in destination.lastPathComponent { try key(0, String(character), in: panel) }
        try key(48, "\t", in: panel)
        try await wait("exact output filename committed") {
            self.latestField = ["id": "native-save-panel.filename", "expected": destination.lastPathComponent,
                "actual": panel.nameFieldStringValue, "url": panel.url?.path ?? "<missing>"]
            return panel.nameFieldStringValue == destination.lastPathComponent
                && panel.url?.standardizedFileURL.resolvingSymlinksInPath() == destination.standardizedFileURL.resolvingSymlinksInPath()
        }
        let typedFilename = panel.nameFieldStringValue
        let selectedURL = panel.url?.standardizedFileURL.resolvingSymlinksInPath()
        try capture("save-selected", target: panel)
        try key(36, "\r", in: panel)
        try await waitForPanelDismissal(panel, number: number, parent: parent, returnsToParent: returnsToParent)
        interactions.append(["kind": "save-panel", "filename": destination.lastPathComponent,
            "nativeDirectoryAndFilenameTyped": typedFilename == destination.lastPathComponent
                && selectedURL?.deletingLastPathComponent() == destination.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent(),
            "exactURLVerified": selectedURL == destination.standardizedFileURL.resolvingSymlinksInPath()])
        try persist()
    }

    private func nativePointer(_ point: NSPoint, in window: NSWindow) async throws {
        let settled = try await settle(nil, in: window, at: window.convertPoint(toScreen: point))
        guard window.isVisible, window.isKeyWindow, let root = window.contentView,
              root.bounds.contains(root.convert(point, from: nil)), root.hitTest(root.convert(root.convert(point, from: nil), to: root.superview)) != nil else {
            throw GateBlocked("The native pointer location has no visible hit target.")
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                throw GateBlocked("The native pointer event could not be created.")
            }
            NSApp.postEvent(event, atStart: false)
        }
        interactions.append(["kind": "native-pointer", "window": window.windowNumber, "point": [point.x, point.y], "settle": settled])
        try persist()
    }

    func capture(_ label: String, target: NSWindow) throws {
        guard let content = target.contentView else { throw GateBlocked("No native window image is available.") }
        let began = ProcessInfo.processInfo.systemUptime
        content.layoutSubtreeIfNeeded(); target.displayIfNeeded()
        let filename = name + "-" + String(screenshots.count) + "-" + label + ".png"
        guard WorkspaceUIAcceptance.snapshot(content, at: output.appendingPathComponent(filename)) else {
            throw GateBlocked("Could not capture the actual native window: " + label)
        }
        screenshots.append(filename)
        screenshotUptimes.append([began, ProcessInfo.processInfo.systemUptime])
        try persist()
    }

    func failure(_ error: Error) {
        for target in NSApp.windows.filter(\.isVisible) { try? capture("failed-window-\(target.windowNumber)", target: target) }
        try? persist(failure: error.localizedDescription)
    }

    func result() -> [String: Any] { ["interactions": interactions, "screenshots": screenshots, "progress": name + ".json"] }

    func pressKey(_ code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = [], in target: NSWindow) throws {
        guard target.isKeyWindow else { throw GateBlocked("The keyboard target is not the active native window.") }
        interactions.append(["kind": "keyboard", "code": code, "characters": characters,
            "modifiers": modifiers.rawValue, "window": target.windowNumber,
            "firstResponder": String(describing: target.firstResponder)])
        try persist()
        try key(code, characters, modifiers: modifiers, in: target)
    }

    func record(_ label: String, fields: [String: Any]) throws {
        stage = label
        interactions.append(["kind": "verified-state", "label": label, "uptime": ProcessInfo.processInfo.systemUptime, "evidence": fields])
        try persist()
    }

    /// Keeps observed values for a failure diagnosis without moving the stage the failure reports.
    func observe(_ label: String, fields: [String: Any]) throws {
        interactions.append(["kind": "observation", "label": label, "uptime": ProcessInfo.processInfo.systemUptime, "evidence": fields])
        try persist()
    }

    /// Writes the whole progress document now, for a process that is stopped from outside instead of exiting.
    func writeProgress() throws { try journal?.flush() }

    private var journal: NativeProgressJournal?
    private var journaled = 0, journaledScreenshots = 0
    private var screenshotUptimes: [[TimeInterval]] = []
    private var journaledField: NSDictionary?, journaledDiagnostic: String?

    // An interaction changed in place is journaled again from its index.
    private func amended(_ index: Int) { journaled = min(journaled, index) }

    private func persist(failure: String? = nil) throws {
        let summary = diagnostic()
        let persisted = ProcessInfo.processInfo.systemUptime
        let value: [String: Any] = ["schema": "native-visual-source-progress/v1", "stage": stage, "persistedUptime": persisted,
            "interactions": interactions, "screenshots": screenshots, "screenshotUptimes": screenshotUptimes,
            "latestField": latestField, "diagnostic": summary, "failure": failure as Any? ?? NSNull()]
        let journal = self.journal ?? NativeProgressJournal(file: output.appendingPathComponent(name + ".json"))
        self.journal = journal
        if failure != nil {
            try journal.write(value)
        } else {
            let from = min(journaled, interactions.count), field = latestField as NSDictionary
            var line: [String: Any] = ["stage": stage, "uptime": persisted, "from": from, "interactions": Array(interactions[from...])]
            if journaledScreenshots < screenshots.count {
                line["screenshots"] = Array(screenshots[journaledScreenshots...])
                line["screenshotUptimes"] = Array(screenshotUptimes[journaledScreenshots...])
            }
            if journaledField?.isEqual(field) != true { line["latestField"] = latestField }
            if journaledDiagnostic != summary { line["diagnostic"] = summary }
            try journal.append(JSONSerialization.data(withJSONObject: line) + Data([10]), value: value)
            journaled = interactions.count
            journaledScreenshots = screenshots.count
            journaledField = field
            journaledDiagnostic = summary
        }
        NativeAcceptanceStallGuard.persisted(journal)
    }

    private func diagnostic() -> String {
        "key=\(NSApp.keyWindow?.windowNumber ?? -1), responder=\(String(describing: NSApp.keyWindow?.firstResponder)), field=\(latestField), accessibility=\(accessibilityFailure ?? "available")"
    }

    private func probe(_ id: String, in target: NSWindow) -> NSView? {
        guard let root = target.contentView else { return nil }
        if id == "storyboard.board.content" { return boardProbe(id, root: root, window: target) }
        if id.hasPrefix("storyboard.sketch.sources.") {
            guard let scroll = boardProbe("storyboard.board.content", root: root, window: target)?.enclosingScrollView,
                  let document = scroll.documentView else { return nil }
            return boardProbe(id, root: document, window: target, scroll: scroll)
        }
        // The one shown probe wins over a hidden or unsized duplicate that precedes it in the view tree.
        return shownProbe(id, root: root, window: target) ?? WorkspaceUIAcceptance.findProbe(in: root, identifier: id)
    }

    private func shownProbe(_ id: String, root: NSView, window: NSWindow) -> NSView? {
        let shown = shownProbes(id, root: root, window: window)
        return shown.count == 1 ? shown.first : nil
    }

    private func shownProbes(_ id: String, in target: NSWindow) -> [NSView] {
        target.contentView.map { shownProbes(id, root: $0, window: target) } ?? []
    }

    private func shownProbes(_ id: String, root: NSView, window: NSWindow) -> [NSView] {
        views(root).filter { view in
            view is AppRelaunchClickProbeView && view.identifier?.rawValue == id && view.window === window
                && !view.isHiddenOrHasHiddenAncestor && view.bounds.width > 0 && view.bounds.height > 0
        }
    }

    // The Board lookup is already unique within its scroll view; elsewhere exactly one shown probe may carry the id.
    private func settledProbe(_ id: String, in target: NSWindow) -> NSView? {
        if id == "storyboard.board.content" || id.hasPrefix("storyboard.sketch.sources.") { return probe(id, in: target) }
        guard let root = target.contentView else { return nil }
        return shownProbe(id, root: root, window: target)
    }

    private func boardProbe(_ id: String, root: NSView, window: NSWindow, scroll: NSScrollView? = nil) -> NSView? {
        let matches = views(root).filter { view in
            view is AppRelaunchClickProbeView && view.identifier?.rawValue == id && view.window === window
                && !view.isHiddenOrHasHiddenAncestor && view.bounds.width > 0 && view.bounds.height > 0
                && (scroll == nil || view.enclosingScrollView === scroll)
        }
        return matches.count == 1 ? matches.first : nil
    }

    // Pre-order, as the recursive form returned it, without building one array per view.
    private func views(_ root: NSView) -> [NSView] {
        var result: [NSView] = [], pending = [root]
        while let view = pending.popLast() {
            result.append(view)
            pending.append(contentsOf: view.subviews.reversed())
        }
        return result
    }
    private func rect(_ value: NSRect) -> [Double] { [value.minX, value.minY, value.width, value.height].map(Double.init) }
    func shown(_ id: String, in target: NSWindow) -> Bool {
        guard let root = target.contentView, let view = probe(id, in: target) else { return false }
        return fullyVisible(view, root: root)
    }

    private func fullyVisible(_ view: NSView, root: NSView) -> Bool {
        let frame = view.convert(view.bounds, to: root)
        guard !view.isHiddenOrHasHiddenAncestor, frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0, root.bounds.contains(frame) else { return false }
        var ancestor = view.superview
        while let parent = ancestor {
            if let clip = parent as? NSClipView, !clip.bounds.contains(view.convert(view.bounds, to: clip)) { return false }
            ancestor = parent.superview
        }
        return root.hitTest(root.convert(NSPoint(x: frame.midX, y: frame.midY), to: root.superview)) != nil
    }
    private func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else { accessibilityFailure = "\(attribute): \(result.rawValue)"; return nil }
        accessibilityFailure = nil
        return value
    }
    private func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = axValue(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    @discardableResult
    private func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], in target: NSWindow) throws -> [NSEvent] {
        let events = try [NSEvent.EventType.keyDown, .keyUp].map { type in
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
                throw GateBlocked("The native keyboard event could not be created.")
            }
            return event
        }
        for event in events { NSApp.postEvent(event, atStart: false) }
        return events
    }
}

@MainActor
private protocol NativeAcceptanceHostingSurface: AnyObject {
    func accessibilityHitTest(_ point: NSPoint) -> Any?
}

extension NSHostingView: NativeAcceptanceHostingSurface {}

final class NativePointerPoster: @unchecked Sendable {
    private let source: CGEventSource
    private let down: CGEvent
    private let up: CGEvent
    private let point: CGPoint
    private let window: Int
    private let tag: Int64
    private let windowBounds: CGRect
    private let windowFrame: NSRect
    private let deliver: @Sendable (CGEvent) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var downSeen = false
    private var state: [String: Any] = ["posted": [[String: Any]](), "ownedDownPosted": false,
        "ownedUpPosted": false, "buttonDownObserved": false, "buttonReleased": true, "cleanupUpPosted": false]
    private let screenPoint: NSPoint
    private let hoverObservation: NativeAcceptancePointer.HoverObservation?

    static func buttonDragScrollCounts() -> [UInt32] {
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
        return types.map { CGEventSource.counterForEventType(.combinedSessionState, eventType: $0) }
    }

    init(source: CGEventSource, down: CGEvent, up: CGEvent, point: CGPoint, window: Int,
         windowBounds: CGRect, windowFrame: NSRect, screenPoint: NSPoint, tag: Int64,
         hoverObservation: NativeAcceptancePointer.HoverObservation? = nil,
         deliver: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.source = source; self.down = down; self.up = up; self.point = point; self.window = window; self.tag = tag
        self.windowBounds = windowBounds; self.windowFrame = windowFrame; self.deliver = deliver
        self.screenPoint = screenPoint
        self.hoverObservation = hoverObservation
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func observedDown() { lock.lock(); downSeen = true; lock.unlock() }
    func snapshot() -> [String: Any] { lock.lock(); defer { lock.unlock() }; return state }

    private func stopped() -> Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    private func observed() -> Bool { lock.lock(); defer { lock.unlock() }; return downSeen }
    private func put(_ key: String, _ value: Any) { lock.lock(); state[key] = value; lock.unlock() }

    private func post(_ event: CGEvent, type: CGEventType, cleanup: Bool = false) {
        lock.lock()
        var events = state["posted"] as! [[String: Any]]
        events.append(["type": type.rawValue, "point": [point.x, point.y], "tag": tag,
                       "postedUptime": ProcessInfo.processInfo.systemUptime, "cleanup": cleanup])
        state["posted"] = events
        state[type == .leftMouseDown ? "ownedDownPosted" : "ownedUpPosted"] = true
        if cleanup { state["cleanupUpPosted"] = true }
        lock.unlock()
        deliver(event)
    }

    private func awaitRelease() {
        let deadline = ProcessInfo.processInfo.systemUptime + 2 * NativeAcceptancePatience.factor
        while CGEventSource.buttonState(.combinedSessionState, button: .left)
                && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.002) }
    }

    func run() async {
        guard await postDownIfReady() else { return }
        finishSequence()
    }

    @MainActor private func postDownIfReady() -> Bool {
        let hitWindow = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        put("hitWindowBeforeDown", hitWindow)
        guard hitWindow == window else {
            put("error", "The original window no longer receives the button press.")
            return false
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let matches = windows.filter { value in
            (value[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid()
                && (value[kCGWindowNumber as String] as? NSNumber)?.intValue == window
        }
        guard matches.count == 1, let top = matches.first,
              let rawBounds = top[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: rawBounds as CFDictionary),
              NativeAcceptancePointer.sameWindowServerBounds(windowBounds, bounds) else {
            put("error", "The original native window changed before Down.")
            return false
        }
        if let hoverObservation {
            put("hoverCountsAtDown", Self.buttonDragScrollCounts())
            put("originalHoverValidAtDown", hoverObservation.valid)
            if let interruption = hoverObservation.interruption { put("hoverInterruptionAtDown", interruption) }
            guard hoverObservation.valid, hoverObservation.targetIsCurrent() else {
                put("error", "The observed input or button changed before Down.")
                return false
            }
        }
        guard !stopped(), !CGEventSource.buttonState(.combinedSessionState, button: .left),
              let actual = CGEvent(source: nil)?.location,
              abs(actual.x - point.x) < 0.5, abs(actual.y - point.y) < 0.5 else {
            put("error", "The system pointer or button changed before Down.")
            put("buttonReleased", !CGEventSource.buttonState(.combinedSessionState, button: .left))
            return false
        }
        // The window-server bounds tolerate a one-point rim, AppKit's own frame does not.
        guard NSApp.window(withWindowNumber: window)?.frame == windowFrame else {
            put("error", "The original native window changed before Down.")
            return false
        }
        hoverObservation?.finishBeforeDown()
        post(down, type: .leftMouseDown)
        return true
    }

    private func finishSequence() {
        let deadline = ProcessInfo.processInfo.systemUptime + 2 * NativeAcceptancePatience.factor
        while !observed() && !stopped() && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        let downObserved = observed() && CGEventSource.buttonState(.combinedSessionState, button: .left)
        put("buttonDownObserved", downObserved)
        if !downObserved { put("error", "Tagged local Down and OS Down were not both observed.") }
        // The Up follows as soon as the local monitor saw the Down; the event queue keeps it after the Down's dispatch, and
        // layout has no fixed hold in which to move the pressed control.
        post(up, type: .leftMouseUp)
        awaitRelease()
        if CGEventSource.buttonState(.combinedSessionState, button: .left) {
            put("error", "The original Up did not release the OS button.")
            post(up, type: .leftMouseUp, cleanup: true)
            awaitRelease()
        }
        let released = !CGEventSource.buttonState(.combinedSessionState, button: .left)
        put("buttonReleased", released)
        if !released { put("error", "Owned Up cleanup could not release the OS button.") }
        withExtendedLifetime(source) {}
    }
}

@MainActor
enum NativeAcceptancePointer {
    static let actionNotReady = GateBlocked("The expected workspace state changed before Down.")
    // Bounds every re-approach after a refused action readiness, including the waits between them.
    static let reapproachLimitSeconds: TimeInterval = 60 * NativeAcceptancePatience.factor
    // A control that moves before Down on every approach is refused after this many approaches.
    static let movedApproachLimit = 3

    /// The window server reports one unchanged window with or without its one-point rim while AppKit's frame stays the
    /// same (observed: 260 × 172 at 382, 157 and 258 × 170 at 383, 158 for one window); any other change of its bounds
    /// is a moved or resized window.
    nonisolated static func sameWindowServerBounds(_ first: CGRect, _ next: CGRect) -> Bool {
        first == next || first.insetBy(dx: 1, dy: 1) == next || next.insetBy(dx: 1, dy: 1) == first
    }

    /// The original control moved before any button input reached the app, so it can be approached again.
    struct MovedBeforeDown: LocalizedError, CustomStringConvertible {
        static let geometry: Set<String> = ["probeFrame", "point", "cgFrame", "accessibilityFrame"]
        var stage = "pre-Down guard"
        var description: String { "The original control moved before Down (" + stage + "); the app received no button input." }
        var errorDescription: String? { description }
    }

    enum FieldTarget {
        case ordinary
        case unfocused
        case field(NSTextField, requiredEditor: NSTextView?)
    }

    static func claim() throws -> UUID {
        if let cleanupFailure { throw GateBlocked(cleanupFailure) }
        guard owner == nil else { throw GateBlocked("A native pointer transaction is already active.") }
        let token = UUID()
        owner = token
        return token
    }

    static func release(_ token: UUID) {
        if owner == token { owner = nil }
    }

    @MainActor final class HoverObservation {
        let tag = Int64.random(in: 1...Int64.max)
        private var localMonitor: Any?
        private var globalMonitor: Any?
        private var window: NSWindow?
        private var previouslyAcceptedMoves = false
        private var arrivalTime: TimeInterval?
        private var pending: (time: TimeInterval, evidence: [String: Any])?
        private var finished = false
        private(set) var interruption: [String: Any]?
        var targetIsCurrent: () -> Bool = { false }

        var valid: Bool { arrivalTime != nil && interruption == nil }

        func start(window: NSWindow, at screenPoint: NSPoint) throws {
            self.window = window
            previouslyAcceptedMoves = window.acceptsMouseMovedEvents
            if !previouslyAcceptedMoves { window.acceptsMouseMovedEvents = true }
            let number = window.windowNumber, local = window.convertPoint(fromScreen: screenPoint)
            let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
            let observe: @Sendable (NSEvent, Bool) -> Void = { [weak self] event, inApp in
                let received = event.locationInWindow, receiver = event.windowNumber
                let eventTag = event.cgEvent?.getIntegerValueField(.eventSourceUserData)
                let time = event.timestamp, type = event.type.rawValue
                MainActor.assumeIsolated {
                    guard let self, !self.finished, self.interruption == nil else { return }
                    let pointer = NSEvent.mouseLocation
                    let atTarget = inApp && type == NSEvent.EventType.mouseMoved.rawValue && receiver == number
                        && abs(received.x - local.x) < 0.5 && abs(received.y - local.y) < 0.5
                        && abs(pointer.x - screenPoint.x) < 0.5 && abs(pointer.y - screenPoint.y) < 0.5
                    if atTarget {
                        if self.arrivalTime == nil && eventTag == self.tag {
                            self.arrivalTime = time
                            if let pending = self.pending, pending.time >= time {
                                self.interruption = pending.evidence.merging(["arrivalTimestamp": time]) { _, new in new }
                            }
                            self.pending = nil
                        }
                        return
                    }
                    let evidence: [String: Any] = ["local": inApp, "type": type, "window": receiver,
                        "point": [received.x, received.y], "screenPoint": [pointer.x, pointer.y],
                        "tag": eventTag ?? 0, "timestamp": time]
                    if let arrival = self.arrivalTime {
                        if time >= arrival { self.interruption = evidence.merging(["arrivalTimestamp": arrival]) { _, new in new } }
                    } else if time >= (self.pending?.time ?? -.infinity) {
                        self.pending = (time, evidence)
                    }
                }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                observe(event, true)
                return event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { observe($0, false) }
            guard localMonitor != nil, globalMonitor != nil else { throw GateBlocked("The button input cannot be observed.") }
        }

        func finishBeforeDown() { finished = true }

        func close() {
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if !previouslyAcceptedMoves { window?.acceptsMouseMovedEvents = false }
            localMonitor = nil
            globalMonitor = nil
            targetIsCurrent = { false }
        }
    }

    struct Arrival {
        let transaction: UUID
        let tag: Int64
        let window: NSWindow
        let root: NSView
        let windowFrame: NSRect
        let point: CGPoint
        let counts: [UInt32]
        let evidence: [String: Any]
    }

    @discardableResult
    static func move(to location: CGPoint, window: NSWindow, token: UUID, source: CGEventSource? = nil,
                     tag: Int64 = Int64.random(in: 1...Int64.max), seconds: Double = 2 * NativeAcceptancePatience.factor,
                     hover: HoverObservation? = nil,
                     validate: () throws -> Void = {}, record: ([String: Any]) throws -> Void) async throws -> Arrival {
        guard owner == token, CGPreflightPostEventAccess(), let root = window.contentView,
              let screen = NSScreen.screens.first,
              [location.x, location.y].allSatisfy(\.isFinite),
              let source = source ?? CGEventSource(stateID: .combinedSessionState) else {
            throw GateBlocked("The owned native pointer movement is unavailable.")
        }
        let originalFrame = window.frame, number = window.windowNumber
        let screenPoint = NSPoint(x: location.x, y: screen.frame.maxY - location.y)
        @MainActor final class Movement {
            var expected = NSPoint.zero
            var matched = false
            var counts: [UInt32] = []
            var events: [[String: Any]] = []
        }
        let delivery = Movement()
        let accepted = window.acceptsMouseMovedEvents
        if !accepted { window.acceptsMouseMovedEvents = true }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            let observedTag = event.cgEvent?.getIntegerValueField(.eventSourceUserData)
            let point = event.locationInWindow, eventWindow = event.windowNumber
            let pointer = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                let tagMatches = observedTag == tag, windowMatches = eventWindow == number
                let xMatches = abs(point.x - delivery.expected.x) < 0.5
                let yMatches = abs(point.y - delivery.expected.y) < 0.5
                delivery.events.append(["type": NSEvent.EventType.mouseMoved.rawValue, "observedUptime": ProcessInfo.processInfo.systemUptime,
                    "window": eventWindow, "point": [point.x, point.y],
                    "tag": observedTag ?? 0, "screenPoint": [pointer.x, pointer.y],
                    "expected": [delivery.expected.x, delivery.expected.y], "tagMatches": tagMatches,
                    "windowMatches": windowMatches, "xMatches": xMatches, "yMatches": yMatches])
                if tagMatches && !windowMatches, let receiver = NSApp.window(withWindowNumber: eventWindow) {
                    delivery.events[delivery.events.count - 1]["receiverClass"] = String(reflecting: type(of: receiver))
                    delivery.events[delivery.events.count - 1]["receiverFrame"] = [receiver.frame.minX, receiver.frame.minY, receiver.frame.width, receiver.frame.height]
                    delivery.events[delivery.events.count - 1]["receiverParent"] = receiver.parent?.windowNumber ?? -1
                }
                if tagMatches && windowMatches && xMatches && yMatches {
                    delivery.matched = true
                    delivery.counts = NativePointerPoster.buttonDragScrollCounts()
                }
            }
            return event
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if !accepted { window.acceptsMouseMovedEvents = false }
            withExtendedLifetime(source) {}
        }
        var posted: [[String: Any]] = []
        var windowChecks: [String: Bool] = [:]
        var windowHitTest: [String: Any] = [:]
        var covers: [[String: Any]] = []
        func evidence(_ status: String) -> [String: Any] {
            let pointer = NSEvent.mouseLocation
            return ["status": status, "transaction": token.uuidString, "tag": tag, "window": number,
                "targetScreenPoint": [screenPoint.x, screenPoint.y], "quartzPoint": [location.x, location.y],
                "actualScreenPoint": [pointer.x, pointer.y], "expected": [delivery.expected.x, delivery.expected.y],
                "posted": posted, "received": delivery.events, "matched": delivery.matched, "windowChecks": windowChecks,
                "windowHitTest": windowHitTest, "coveringWindows": covers,
                "buttonDown": CGEventSource.buttonState(.combinedSessionState, button: .left)]
        }
        func observeCover(_ cover: Int) {
            guard covers.last?["number"] as? Int != cover else { return }
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            covers.append(windowObservation(cover, windows: rows))
        }
        func checkWindow(at point: CGPoint, afterHover: Bool = false) throws -> Int? {
            let global = NSPoint(x: point.x, y: screen.frame.maxY - point.y)
            let local = root.convert(window.convertPoint(fromScreen: global), from: nil)
            let windowAtPoint = NSWindow.windowNumber(at: global, belowWindowWithWindowNumber: 0)
            windowHitTest = ["screenPoint": [global.x, global.y], "quartzPoint": [point.x, point.y],
                "windowAtPoint": windowAtPoint]
            windowChecks = ["lease": owner == token, "active": NSApp.isActive, "visible": window.isVisible,
                "key": window.isKeyWindow, "receivesMouseEvents": !window.ignoresMouseEvents,
                "originalRoot": window.contentView === root, "originalFrame": window.frame == originalFrame,
                "pointInside": root.bounds.contains(local),
                "frontmostAtPoint": windowAtPoint == number,
                "buttonReleased": !CGEventSource.buttonState(.combinedSessionState, button: .left)]
            if windowChecks.values.allSatisfy({ $0 }) { return nil }
            if afterHover && windowChecks.filter({ !$0.value }) == ["frontmostAtPoint": false] { return windowAtPoint }
            if windowAtPoint != number { observeCover(windowAtPoint) }
            throw GateBlocked("The owned native pointer window changed before movement.")
        }
        do {
            try Task.checkCancellation()
            let current = NSEvent.mouseLocation
            var positions: [CGPoint] = []
            if abs(current.x - screenPoint.x) < 0.5 && abs(current.y - screenPoint.y) < 0.5 {
                let local = window.convertPoint(fromScreen: screenPoint)
                let delta: CGFloat = local.x + 2 < root.bounds.maxX ? 2 : -2
                positions.append(CGPoint(x: location.x + delta, y: location.y))
            }
            positions.append(location)
            for position in positions {
                NativeAcceptanceStallGuard.detail("move window check")
                _ = try checkWindow(at: position)
                try validate()
                try Task.checkCancellation()
                guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                         mouseCursorPosition: position, mouseButton: .left) else {
                    throw GateBlocked("The actual pointer move could not be created.")
                }
                delivery.matched = false
                delivery.expected = window.convertPoint(fromScreen: NSPoint(x: position.x, y: screen.frame.maxY - position.y))
                move.setIntegerValueField(.eventSourceUserData, value: tag)
                move.post(tap: .cghidEventTap)
                posted.append(["type": CGEventType.mouseMoved.rawValue, "point": [position.x, position.y],
                    "tag": tag, "postedUptime": ProcessInfo.processInfo.systemUptime])
                try record(evidence("posted"))
                NativeAcceptanceStallGuard.detail("awaiting the posted move")
                let deadline = ProcessInfo.processInfo.systemUptime + seconds
                while !delivery.matched && ProcessInfo.processInfo.systemUptime < deadline {
                    try Task.checkCancellation()
                    await pause()
                }
                try Task.checkCancellation()
                guard delivery.matched else { throw GateBlocked("The native pointer movement was not observed at its original target.") }
            }
            // A transient window can cover the point just after the original button received its tagged hover.
            let deadline = ProcessInfo.processInfo.systemUptime + seconds
            while let cover = try checkWindow(at: location, afterHover: hover != nil) {
                observeCover(cover)
                guard let hover, hover.tag == tag, hover.valid, delivery.matched,
                      NativePointerPoster.buttonDragScrollCounts() == delivery.counts,
                      ProcessInfo.processInfo.systemUptime < deadline else {
                    throw GateBlocked("The observed button hover was interrupted or remains covered.")
                }
                try Task.checkCancellation()
                await pause()
            }
            let actual = NSEvent.mouseLocation
            guard abs(actual.x - screenPoint.x) < 0.5, abs(actual.y - screenPoint.y) < 0.5 else {
                throw GateBlocked("The actual system pointer did not reach its original movement target.")
            }
            let receipt = evidence("delivered")
            try record(receipt)
            return Arrival(transaction: token, tag: tag, window: window, root: root, windowFrame: originalFrame,
                           point: location, counts: delivery.counts, evidence: receipt)
        } catch {
            try record(evidence("failed: " + String(describing: error)))
            throw error
        }
    }

    fileprivate struct ClipGeometry: Equatable {
        let clip: ObjectIdentifier
        let bounds: NSRect
        let probeFrame: NSRect
        let document: ObjectIdentifier?
        let documentFrame: NSRect?

        @MainActor static func ancestors(of probe: NSView) -> [Self] {
            var result: [Self] = []
            var parent = probe.superview
            while let view = parent {
                if let clip = view as? NSClipView {
                    let document = clip.documentView
                    result.append(Self(clip: ObjectIdentifier(clip), bounds: clip.bounds, probeFrame: probe.convert(probe.bounds, to: clip),
                                       document: document.map { ObjectIdentifier($0) }, documentFrame: document?.frame))
                }
                parent = view.superview
            }
            return result
        }

        var evidence: [String: Any] {
            ["object": String(describing: clip), "bounds": [bounds.minX, bounds.minY, bounds.width, bounds.height],
             "probeFrame": [probeFrame.minX, probeFrame.minY, probeFrame.width, probeFrame.height]]
        }
    }

    fileprivate struct Target {
        let window: NSWindow
        let root: NSView
        let probe: NSView
        let hit: NSView
        let actualHit: NSView
        let fieldOwner: NSTextField?
        let fieldEditor: NSTextView?
        let windowFrame: NSRect
        let probeFrame: NSRect
        let point: NSPoint
        let screenPoint: NSPoint
        let quartzPoint: CGPoint
        let cgFrame: CGRect
        let accessibility: AnyObject
        let accessibilityRole: NSAccessibility.Role
        let accessibilityFrame: NSRect
        let kind: String
        let hosting: NSView?
        let clippingAncestors: [ClipGeometry]

        var evidence: [String: Any] {
            ["windowObject": String(describing: ObjectIdentifier(window)),
             "rootObject": String(describing: ObjectIdentifier(root)),
             "probeObject": String(describing: ObjectIdentifier(probe)),
             "hitObject": String(describing: ObjectIdentifier(hit)),
             "accessibilityObject": String(describing: ObjectIdentifier(accessibility)),
             "hostingObject": hosting.map { String(describing: ObjectIdentifier($0)) } ?? "nil",
             "hitClass": String(reflecting: type(of: hit)),
             "fieldOwner": fieldOwner.map { String(describing: ObjectIdentifier($0)) } ?? "none",
             "fieldEditor": fieldEditor.map { String(describing: ObjectIdentifier($0)) } ?? "none",
             "actualHitClass": String(reflecting: type(of: actualHit)),
             "actualHitObject": String(describing: ObjectIdentifier(actualHit)),
             "accessibilityClass": String(reflecting: type(of: accessibility)),
             "windowFrame": [windowFrame.minX, windowFrame.minY, windowFrame.width, windowFrame.height],
             "probeFrame": [probeFrame.minX, probeFrame.minY, probeFrame.width, probeFrame.height],
             "windowPoint": [point.x, point.y], "screenPoint": [screenPoint.x, screenPoint.y],
             "quartzPoint": [quartzPoint.x, quartzPoint.y],
             "windowBounds": [cgFrame.minX, cgFrame.minY, cgFrame.width, cgFrame.height],
             "accessibilityRole": accessibilityRole.rawValue,
             "accessibilityFrame": [accessibilityFrame.minX, accessibilityFrame.minY, accessibilityFrame.width, accessibilityFrame.height],
             "kind": kind, "clippingAncestors": clippingAncestors.map(\.evidence)]
        }
    }

    static func editingContainer(of view: NSView) -> NSView {
        guard let text = view as? NSTextView, !text.isFieldEditor, let scroll = text.enclosingScrollView,
              scroll.documentView === text else { return view }
        return scroll
    }

    static func ownedHostingView(for hit: NSView, probe: NSView, root: NSView, window: NSWindow, point: NSPoint) -> NSView? {
        guard !(hit is NSControl || hit is NSTextView), root === window.contentView, hit.window === window,
              probe.window === window, hit === root || hit.isDescendant(of: root),
              probe === hit || probe.isDescendant(of: hit), !hit.isHiddenOrHasHiddenAncestor,
              !hit.visibleRect.isEmpty else { return nil }
        let bounds = probe.convert(probe.bounds, to: hit), local = hit.convert(point, from: nil)
        guard [bounds.minX, bounds.minY, bounds.width, bounds.height, local.x, local.y].allSatisfy(\.isFinite),
              bounds.width > 0, bounds.height > 0, hit.bounds.contains(bounds),
              hit.visibleRect.contains(bounds), hit.bounds.contains(local), hit.visibleRect.contains(local) else { return nil }
        var ancestor: NSView? = hit
        for _ in 0..<32 {
            guard let current = ancestor, current.window === window, !current.isHiddenOrHasHiddenAncestor,
                  !(current is NSControl || current is NSTextView) else { return nil }
            if current is any NativeAcceptanceHostingSurface { return current }
            if current === root { return nil }
            ancestor = current.superview
        }
        return nil
    }

    struct AccessibilityAncestry {
        let control: (AnyObject, NSAccessibility.Role, NSRect)?
        let surface: (AnyObject, NSAccessibility.Role)?
    }

    static let opaqueProviderGroupRole = "AXOpaqueProviderGroup"

    private static let controlRoles: Set<String> = [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXTextFieldRole,
        kAXTextAreaRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuItemRole, kAXComboBoxRole,
        kAXSliderRole, kAXDisclosureTriangleRole, kAXIncrementorRole, kAXColorWellRole]

    // A SwiftUI scroll receiver can return the scroll area itself for a hit on a child button.
    static func scrollButton(in children: [Any], at point: NSPoint, trace: inout [[String: Any]],
                             hosting: NSView? = nil) throws -> AnyObject {
        var pending = children
        var visited = Set<ObjectIdentifier>()
        var buttons: [AnyObject] = []
        defer { trace.append(["scrollDescendants": visited.count, "buttonsAtPoint": buttons.count]) }
        while let child = pending.popLast() {
            let element = child as AnyObject
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            guard visited.count <= 1024 else { throw GateBlocked("The scroll accessibility tree is too large to verify.") }
            if let role = element.accessibilityRole?(), controlRoles.contains(role.rawValue) {
                let frame: (@MainActor () -> NSRect)? = element.accessibilityFrame
                guard let bounds = frame?() else { throw GateBlocked("The scroll control has no accessibility frame.") }
                if bounds.contains(point) {
                    guard role == .button else { throw GateBlocked("Another scroll control occupies the pointer location.") }
                    buttons.append(element)
                }
            }
            let descendants: (@MainActor () -> [Any]?)? = element.accessibilityChildren
            if let values = descendants?() { pending.append(contentsOf: values) }
        }
        // SwiftUI can expose a scroll row under the owning host instead of the native scroll area.
        if buttons.isEmpty, let hosting {
            trace.append(["scrollDescendants": visited.count, "searchingOwnedHost": true])
            return try scrollButton(in: hosting.accessibilityChildren() ?? [], at: point, trace: &trace)
        }
        guard buttons.count == 1, let button = buttons.first else {
            throw GateBlocked("The scroll area has no unique accessibility button at the pointer.")
        }
        return button
    }

    static func accessibilityControl(from leaf: AnyObject, receiver: NSView, window: NSWindow, point: NSPoint,
                                             trace: inout [[String: Any]]) throws -> AccessibilityAncestry {
        var element: AnyObject? = leaf
        var control: (AnyObject, NSAccessibility.Role, NSRect)?
        var surface: (AnyObject, NSAccessibility.Role)?
        var visited = Set<ObjectIdentifier>()
        var originalWindow = false
        var steppedOverReceiver = false
        let roles = controlRoles
        let surfaces: Set<String> = [kAXGroupRole, kAXStaticTextRole, kAXImageRole, kAXScrollAreaRole,
            kAXSplitGroupRole, kAXListRole, kAXRowRole, kAXCellRole, kAXTableRole, kAXColumnRole,
            kAXOutlineRole, kAXToolbarRole, kAXHeadingRole, kAXTabGroupRole, kAXRadioGroupRole,
            kAXLayoutAreaRole, kAXLayoutItemRole, kAXValueIndicatorRole, kAXSplitterRole, opaqueProviderGroupRole]
        for _ in 0..<32 {
            guard let current = element, visited.insert(ObjectIdentifier(current)).inserted else { break }
            trace.append(["type": String(reflecting: type(of: current))])
            if let actualWindow = current as? NSWindow {
                originalWindow = actualWindow === window
                trace[trace.count - 1]["originalWindow"] = originalWindow
                break
            }
            let readRole = current.accessibilityRole
            let actualRole = readRole?()
            trace[trace.count - 1]["roleGetter"] = readRole != nil
            trace[trace.count - 1]["role"] = actualRole?.rawValue ?? "nil"
            let avPlayerAboveControl = actualRole?.rawValue == kAXUnknownRole && current is AVPlayerView && control != nil
            // AppKit skips ignored views; only the one actually receiving the press may be passed over, never a control above it.
            if !avPlayerAboveControl, control == nil, surface == nil, let view = current as? NSView, !(view is AVPlayerView),
               actualRole == nil || actualRole?.rawValue == kAXUnknownRole, !view.isAccessibilityElement(),
               view.window === window, view === receiver || receiver.isDescendant(of: view) {
                trace[trace.count - 1]["steppedOverNonElementReceiver"] = true
                steppedOverReceiver = true
                guard let parent = view.accessibilityParent() else {
                    trace[trace.count - 1]["parentProvided"] = false
                    break
                }
                trace[trace.count - 1]["parentProvided"] = true
                element = parent as AnyObject
                continue
            }
            // AVKit's player view reports AXUnknown while containing its native transport controls.
            guard let currentRole = actualRole,
                  roles.contains(currentRole.rawValue) || surfaces.contains(currentRole.rawValue) || avPlayerAboveControl,
                  !(steppedOverReceiver && control == nil && roles.contains(currentRole.rawValue)) else {
                throw GateBlocked("The pointer accessibility ancestry has an unknown role.")
            }
            if surface == nil, control == nil, surfaces.contains(currentRole.rawValue) { surface = (current, currentRole) }
            if roles.contains(currentRole.rawValue) {
                let readFrame: (@MainActor () -> NSRect)? = current.accessibilityFrame
                let readEnabled = current.isAccessibilityEnabled
                trace[trace.count - 1]["frameGetter"] = readFrame != nil
                trace[trace.count - 1]["enabledGetter"] = readEnabled != nil
                guard let bounds = readFrame?(), let reported = readEnabled?() else {
                    throw GateBlocked("The actual pointer control has incomplete accessibility getters.")
                }
                // AppKit text areas expose no AXEnabled attribute; editability is their enabled state.
                let textArea = currentRole.rawValue == kAXTextAreaRole ? (current as? NSTextView).flatMap { $0.isFieldEditor ? nil : $0 } : nil
                let enabled = textArea?.isEditable ?? reported
                trace[trace.count - 1]["frame"] = [bounds.minX, bounds.minY, bounds.width, bounds.height].map { String(describing: $0) }
                trace[trace.count - 1]["enabled"] = enabled
                guard [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy(\.isFinite),
                      bounds.width > 0, bounds.height > 0, bounds.contains(point),
                      enabled else {
                    throw GateBlocked("The actual pointer control is disabled or has changed geometry.")
                }
                if control == nil { control = (current, currentRole, bounds) }
            }
            guard let parent = current.accessibilityParent?() else {
                trace[trace.count - 1]["parentProvided"] = false
                break
            }
            trace[trace.count - 1]["parentProvided"] = true
            element = parent as AnyObject
        }
        guard originalWindow else { throw GateBlocked("The pointer accessibility ancestry does not prove the original window.") }
        return AccessibilityAncestry(control: control, surface: surface)
    }

    static func tabTarget(_ probe: NSView, field: NSTextField, editor: NSTextView, window: NSWindow) throws -> [String: Any] {
        let result = try target(probe, window: window, fraction: NSPoint(x: 0.5, y: 0.5),
                                editing: .field(field, requiredEditor: editor), windowFailure: { _ in }, accessibilityFailure: { _ in })
        guard result.kind == "native-control", result.accessibilityRole == .textField else {
            throw GateBlocked("The field reached by Tab has no canonical accessibility text field.")
        }
        return result.evidence
    }

    static func windowObservation(_ number: Int, windows: [[String: Any]]) -> [String: Any] {
        let window = windows.first { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == number }
        let owner = (window?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        let app = owner.flatMap { NSRunningApplication(processIdentifier: $0) }
        return ["number": number, "ownerPID": owner ?? -1, "bundleID": app?.bundleIdentifier ?? "",
                "layer": window?[kCGWindowLayer as String] ?? NSNull(), "bounds": window?[kCGWindowBounds as String] ?? NSNull(),
                "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,
                "uptime": ProcessInfo.processInfo.systemUptime]
    }

    private static func target(_ probe: NSView, window: NSWindow, fraction: NSPoint,
                               editing: FieldTarget = .ordinary, requireButton: Bool = false,
                               windowFailure: ([String: Any]) -> Void,
                               accessibilityFailure: ([String: Any]) -> Void) throws -> Target {
        let root = window.contentView
        let screen = NSScreen.screens.first
        let availability: [(String, Bool)] = [
            ("appActive", NSApp.isActive), ("windowVisible", window.isVisible), ("windowKey", window.isKeyWindow),
            ("windowReceivesMouse", !window.ignoresMouseEvents), ("contentView", root != nil),
            ("probeInWindow", probe.window === window), ("probeVisible", !probe.isHiddenOrHasHiddenAncestor),
            ("validFraction", [fraction.x, fraction.y].allSatisfy { $0.isFinite && (0...1).contains($0) }),
            ("screen", screen != nil)
        ]
        let missing = availability.compactMap { $0.1 ? nil : $0.0 }
        guard missing.isEmpty, let root, let screen else {
            throw GateBlocked("The original native pointer target is unavailable (\(missing.joined(separator: ", "))).")
        }
        let frame = probe.convert(probe.bounds, to: root)
        guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 0, frame.height > 0, root.bounds.contains(frame) else {
            windowFailure(["targetFrame": NSStringFromRect(frame), "rootBounds": NSStringFromRect(root.bounds),
                           "positiveSize": frame.width > 0 && frame.height > 0, "contained": root.bounds.contains(frame),
                           "finite": [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)])
            throw GateBlocked("The native pointer target has no complete finite frame.")
        }
        let clippingAncestors = ClipGeometry.ancestors(of: probe)
        guard clippingAncestors.allSatisfy({ $0.bounds.contains($0.probeFrame) }) else {
            throw GateBlocked("The native pointer target is clipped.")
        }
        let local = NSPoint(x: probe.bounds.minX + probe.bounds.width * fraction.x,
                            y: probe.bounds.minY + probe.bounds.height * fraction.y)
        let point = probe.convert(local, to: nil)
        NativeAcceptanceStallGuard.detail("hit test")
        guard let actualHit = root.hitTest(probe.convert(local, to: root.superview)) else {
            throw GateBlocked("The native pointer target cannot receive input.")
        }
        let hit: NSView
        var fieldOwner: NSTextField?
        var fieldEditor: NSTextView?
        if case let .field(field, requiredEditor) = editing {
            let editor = field.currentEditor() as? NSTextView
            let ownedEditor = editor.map { window.firstResponder === $0 && $0.window === window && $0.isEditable && $0.isFieldEditor } == true
            let hitEditor = ownedEditor && (actualHit === editor || (actualHit is NSClipView && actualHit === editor?.superview))
            guard field.window === window, field.isEditable, field.isEnabled,
                  !actualHit.isHiddenOrHasHiddenAncestor, actualHit.visibleRect.contains(actualHit.convert(point, from: nil)),
                  requiredEditor == nil || (ownedEditor && requiredEditor === editor),
                  actualHit === field || hitEditor else {
                accessibilityFailure(["actualHitClass": String(reflecting: type(of: actualHit)),
                    "owner": String(describing: ObjectIdentifier(field)), "hitOwner": actualHit === field,
                    "ownsFocusedEditor": ownedEditor, "hitEditor": hitEditor])
                throw GateBlocked("The text field is covered or has lost its editor.")
            }
            fieldOwner = field
            fieldEditor = ownedEditor ? editor : nil
            hit = field
        } else {
            if case .unfocused = editing,
               actualHit is NSTextField || (actualHit as? NSTextView)?.isFieldEditor == true ||
               ((actualHit as? NSClipView)?.documentView as? NSTextView)?.isFieldEditor == true {
                let hitFrame = actualHit.convert(actualHit.bounds, to: root)
                accessibilityFailure(["actualHitClass": String(reflecting: type(of: actualHit)), "probeFrame": NSStringFromRect(frame),
                    "hitFrame": NSStringFromRect(hitFrame),
                    "hitAlignmentInsets": [actualHit.alignmentRectInsets.top, actualHit.alignmentRectInsets.left,
                                           actualHit.alignmentRectInsets.bottom, actualHit.alignmentRectInsets.right],
                    "hitWithinProbe": frame.insetBy(dx: -1, dy: -1).contains(hitFrame)])
                throw GateBlocked("The pointer reached a field without a unique verified owner.")
            }
            hit = actualHit
        }
        let appKitPoint = window.convertPoint(toScreen: point)
        let quartzPoint = CGPoint(x: appKitPoint.x, y: screen.frame.maxY - appKitPoint.y)
        NativeAcceptanceStallGuard.detail("window list")
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let matches = windows.filter { item in
            (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid()
                && (item[kCGWindowNumber as String] as? NSNumber)?.intValue == window.windowNumber
        }
        let clauseNames = ["windowAtPointMatches", "singleOriginalWindowMatch", "originalWindowEntry",
            "originalWindowBounds", "decodedOriginalWindowBounds", "finiteOriginalWindowBounds",
            "positiveOriginalWindowWidth", "positiveOriginalWindowHeight", "originalWindowContainsQuartzPoint"]
        var clauses = Dictionary(uniqueKeysWithValues: clauseNames.map { ($0, "NOT_EVALUATED") })
        var firstFailedClause: String?
        var originalBoundsOperand: [String: String] = ["type": "NOT_EVALUATED", "value": "NOT_EVALUATED"]
        var decodedBoundsOperand: [String] = ["NOT_EVALUATED"]
        func clause(_ name: String, _ passed: Bool) -> Bool {
            clauses[name] = passed ? "PASS" : "FAIL"
            if !passed { firstFailedClause = name }
            return passed
        }
        func present<T>(_ name: String, _ value: T?) -> T? {
            _ = clause(name, value != nil)
            return value
        }
        func bounds(_ value: Any?) -> [String: Any]? {
            originalBoundsOperand = ["type": value.map { String(reflecting: type(of: $0)) } ?? "MISSING",
                                     "value": value.map { String(describing: $0) } ?? "MISSING"]
            return present("originalWindowBounds", value as? [String: Any])
        }
        func decoded(_ value: CGRect?) -> CGRect? {
            if let value {
                decodedBoundsOperand = [value.minX, value.minY, value.width, value.height].map { String(describing: $0) }
            } else { decodedBoundsOperand = ["DECODE_FAILED"] }
            return present("decodedOriginalWindowBounds", value)
        }
        NativeAcceptanceStallGuard.detail("window at point")
        let windowAtPoint = NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0)
        let originalWindowNumber = window.windowNumber
        guard clause("windowAtPointMatches", windowAtPoint == originalWindowNumber),
              clause("singleOriginalWindowMatch", matches.count == 1),
              let covering = present("originalWindowEntry", matches.first),
              let rawBounds = bounds(covering[kCGWindowBounds as String]),
              let cgFrame = decoded(CGRect(dictionaryRepresentation: rawBounds as CFDictionary)),
              clause("finiteOriginalWindowBounds", [cgFrame.minX, cgFrame.minY, cgFrame.width, cgFrame.height].allSatisfy(\.isFinite)),
              clause("positiveOriginalWindowWidth", cgFrame.width > 0),
              clause("positiveOriginalWindowHeight", cgFrame.height > 0),
              clause("originalWindowContainsQuartzPoint", cgFrame.contains(quartzPoint)) else {
            let coveringWindow = Self.windowObservation(windowAtPoint, windows: windows)
            windowFailure(["firstFailedClause": firstFailedClause ?? "UNAVAILABLE", "windowAtPointDetails": coveringWindow,
                "clauses": clauseNames.map { ["name": $0, "status": clauses[$0] ?? "NOT_EVALUATED"] },
                "windowAtPoint": windowAtPoint, "originalWindowNumber": originalWindowNumber,
                "ownerPID": getpid(), "screenPoint": [appKitPoint.x, appKitPoint.y],
                "quartzPoint": [quartzPoint.x, quartzPoint.y], "originalWindowMatchCount": matches.count,
                "originalBoundsOperand": originalBoundsOperand, "decodedBoundsOperand": decodedBoundsOperand])
            throw GateBlocked("The original native window is covered at the pointer target.")
        }
        let accessible: AnyObject
        let role: NSAccessibility.Role
        let accessibleFrame: NSRect
        let kind: String
        let hosting = ownedHostingView(for: hit, probe: probe, root: root, window: window, point: point)
        var accessibilityTrace: [[String: Any]] = []
        var hitEvidence: [String: Any] = ["screenPoint": [appKitPoint.x, appKitPoint.y]]
        func accessibilityHit(_ value: Any?) throws -> AnyObject {
            hitEvidence["provided"] = value != nil
            hitEvidence["type"] = value.map { String(reflecting: type(of: $0)) } ?? "nil"
            hitEvidence["formalProtocolConformance"] = value is any NSAccessibilityProtocol
            guard let value else { throw GateBlocked("The pointer target has no accessibility hit.") }
            return value as AnyObject
        }
        do {
            if let surface = hosting as? any NativeAcceptanceHostingSurface {
                NativeAcceptanceStallGuard.detail("accessibility hit test")
                let leaf = try accessibilityHit(surface.accessibilityHitTest(appKitPoint))
                NativeAcceptanceStallGuard.detail("accessibility ancestry")
                var ancestry = try accessibilityControl(from: leaf, receiver: hit, window: window, point: appKitPoint,
                                                        trace: &accessibilityTrace)
                // A hosting view can return itself for a nested scroll document. Hit-test the actual receiver at the same point.
                if requireButton, leaf === hosting, ancestry.control == nil, ancestry.surface?.1 == .group,
                   let scroll = hit.enclosingScrollView, scroll.window === window, let hosting,
                   scroll.isDescendant(of: hosting), hit !== hosting {
                    let nested = try accessibilityHit(hit.accessibilityHitTest(appKitPoint))
                    var local = try accessibilityControl(from: nested, receiver: hit, window: window, point: appKitPoint,
                                                         trace: &accessibilityTrace)
                    if nested === scroll, local.control == nil, local.surface?.1.rawValue == kAXScrollAreaRole,
                       probe.enclosingScrollView === scroll {
                        let button = try scrollButton(in: scroll.accessibilityChildren() ?? [], at: appKitPoint,
                                                      trace: &accessibilityTrace, hosting: hosting)
                        local = try accessibilityControl(from: button, receiver: hit, window: window, point: appKitPoint,
                                                         trace: &accessibilityTrace)
                    }
                    let probeScreen = window.convertToScreen(probe.convert(probe.bounds, to: nil))
                    guard let button = local.control, button.1 == .button,
                          probeScreen.insetBy(dx: -1, dy: -1).contains(button.2) else {
                        throw GateBlocked("The scroll receiver has no enabled button inside the pointer probe.")
                    }
                    ancestry = local
                }
                if let control = ancestry.control {
                    (accessible, role, accessibleFrame) = control
                    kind = "accessibility-control"
                } else {
                    guard let gesture = ancestry.surface,
                          let leafFrame = gesture.0.accessibilityFrame?() else { throw GateBlocked("The gesture target has no known role or frame.") }
                    accessible = gesture.0
                    role = gesture.1
                    accessibleFrame = leafFrame
                    guard [accessibleFrame.minX, accessibleFrame.minY, accessibleFrame.width, accessibleFrame.height].allSatisfy(\.isFinite),
                          accessibleFrame.width > 0, accessibleFrame.height > 0, accessibleFrame.contains(appKitPoint) else {
                        throw GateBlocked("The gesture accessibility target has no finite visible frame.")
                    }
                    kind = "gesture-surface"
                }
            } else {
                let probeInHit = probe.convert(probe.bounds, to: hit)
                if !(hit is NSControl || hit is NSTextView), probe === hit || probe.isDescendant(of: hit),
                   !hit.visibleRect.contains(probeInHit) {
                    hitEvidence["hitClass"] = String(reflecting: type(of: hit))
                    hitEvidence["probeInHit"] = [probeInHit.minX, probeInHit.minY, probeInHit.width, probeInHit.height]
                    hitEvidence["hitVisibleRect"] = [hit.visibleRect.minX, hit.visibleRect.minY, hit.visibleRect.width, hit.visibleRect.height]
                    throw GateBlocked("The native pointer control extends beyond the view that receives it.")
                }
                let textArea = (hit as? NSTextView).flatMap { $0.isFieldEditor ? nil : $0 }
                let container = editingContainer(of: hit)
                let bounds = container.convert(container.bounds, to: root)
                let checks = ["nativeControl": hit is NSControl || hit is NSTextView,
                    "shown": !hit.isHiddenOrHasHiddenAncestor, "visible": !hit.visibleRect.isEmpty,
                    "insideProbe": frame.insetBy(dx: -1, dy: -1).contains(bounds),
                    "pointVisible": hit.visibleRect.contains(hit.convert(point, from: nil)),
                    "accessibilityEnabled": textArea.map(\.isEditable) ?? hit.isAccessibilityEnabled()]
                guard checks.values.allSatisfy({ $0 }) else {
                    hitEvidence["nativeChecks"] = checks
                    hitEvidence["hitClass"] = String(reflecting: type(of: hit))
                    throw GateBlocked("A disabled or different native view covers the pointer control.")
                }
                NativeAcceptanceStallGuard.detail("accessibility hit test")
                let leaf = try accessibilityHit(hit.accessibilityHitTest(appKitPoint))
                NativeAcceptanceStallGuard.detail("accessibility ancestry")
                guard let control = try accessibilityControl(from: leaf, receiver: hit, window: window, point: appKitPoint,
                                                             trace: &accessibilityTrace).control else {
                    throw GateBlocked("The native pointer target has no enabled canonical accessibility control.")
                }
                let (nativeControl, nativeRole, reportedFrame) = control
                if fieldOwner != nil, nativeRole != .textField {
                    throw GateBlocked("The focused editor does not resolve to an accessible text field.")
                }
                if textArea != nil, nativeRole != .textArea {
                    throw GateBlocked("The text editor does not resolve to an accessible text area.")
                }
                let probeScreen = window.convertToScreen(probe.convert(probe.bounds, to: nil))
                let hitScreen = window.convertToScreen(container.convert(container.bounds, to: nil))
                // A text area's frame spans its whole document; only the part its scroll view shows is the target.
                let nativeFrame = textArea == nil ? reportedFrame : reportedFrame.intersection(hitScreen)
                guard [nativeFrame.minX, nativeFrame.minY, nativeFrame.width, nativeFrame.height,
                       probeScreen.minX, probeScreen.minY, probeScreen.width, probeScreen.height,
                       hitScreen.minX, hitScreen.minY, hitScreen.width, hitScreen.height].allSatisfy(\.isFinite),
                      nativeFrame.width > 0, nativeFrame.height > 0, nativeFrame.contains(appKitPoint),
                      probeScreen.insetBy(dx: -1, dy: -1).contains(nativeFrame),
                      hitScreen.insetBy(dx: -1, dy: -1).contains(nativeFrame) else {
                    throw GateBlocked("The canonical native pointer control has changed geometry.")
                }
                accessible = nativeControl
                role = nativeRole
                accessibleFrame = nativeFrame
                kind = "native-control"
            }
        } catch {
            hitEvidence["ancestry"] = accessibilityTrace
            hitEvidence["error"] = String(describing: error)
            accessibilityFailure(hitEvidence)
            throw error
        }
        return Target(window: window, root: root, probe: probe, hit: hit, actualHit: actualHit,
                      fieldOwner: fieldOwner, fieldEditor: fieldEditor, windowFrame: window.frame,
                      probeFrame: frame, point: point, screenPoint: appKitPoint, quartzPoint: quartzPoint, cgFrame: cgFrame,
                      accessibility: accessible, accessibilityRole: role, accessibilityFrame: accessibleFrame, kind: kind,
                      hosting: hosting, clippingAncestors: clippingAncestors)
    }

    private static func downTargetChange(_ hit: NSView?, original: Target, probe: NSView, window: NSWindow) -> [String: Any]? {
        let frame = probe.window === window ? probe.convert(probe.bounds, to: original.root) : nil
        var sameControl = hit === original.actualHit
        if let hit, let field = original.fieldOwner { sameControl = sameControl || hit.isDescendant(of: field) }
        let comparisons = ["samePhysicalControl": sameControl, "probeInWindow": frame != nil, "probeFrame": frame == original.probeFrame]
        guard comparisons.values.contains(false) else { return nil }
        func rect(_ value: NSRect?) -> [CGFloat] { value.map { [$0.minX, $0.minY, $0.width, $0.height] } ?? [] }
        return ["reason": "The verified control moved before AppKit dispatched the Down.",
                "comparisons": comparisons, "hitClass": hit.map { String(reflecting: type(of: $0)) } ?? "none",
                "hitObject": hit.map { String(describing: ObjectIdentifier($0)) } ?? "none",
                "originalHitObject": String(describing: ObjectIdentifier(original.actualHit)),
                "probeFrame": rect(frame), "originalProbeFrame": rect(original.probeFrame)]
    }

    fileprivate static func onlyGeometryChanged(_ first: Target, _ next: Target) -> Bool {
        // The same clip views and documents: only scroll positions and frames may differ.
        guard first.clippingAncestors.map(\.clip) == next.clippingAncestors.map(\.clip),
              first.clippingAncestors.map(\.document) == next.clippingAncestors.map(\.document) else { return false }
        var comparisons: [String: Bool] = [:]
        guard !same(first, next, comparisons: &comparisons) else { return false }
        return Set(comparisons.filter { !$0.value }.keys).isSubset(of: MovedBeforeDown.geometry)
    }

    private static func same(_ first: Target, _ next: Target, comparisons: inout [String: Bool]) -> Bool {
        comparisons = ["window": first.window === next.window, "root": first.root === next.root,
            "probe": first.probe === next.probe, "hit": first.hit === next.hit,
            "samePhysicalControl": first.actualHit === next.actualHit || (first.fieldOwner != nil && first.fieldOwner === next.fieldOwner),
            "originalEditor": first.fieldEditor == nil || first.fieldEditor === next.fieldEditor,
            "windowFrame": first.windowFrame == next.windowFrame, "probeFrame": first.probeFrame == next.probeFrame,
            "point": first.point == next.point, "cgFrame": sameWindowServerBounds(first.cgFrame, next.cgFrame),
            "accessibility": first.accessibility === next.accessibility,
            "accessibilityRole": first.accessibilityRole == next.accessibilityRole,
            "accessibilityFrame": first.accessibilityFrame == next.accessibilityFrame,
            "kind": first.kind == next.kind, "hosting": first.hosting === next.hosting]
        return comparisons.values.allSatisfy { $0 }
    }

    @MainActor struct FieldPresentation {
        let sheetParent: NSWindow?
        private var previous: Target?
        private(set) var evidence: [String: Any] = [:]

        init(sheetParent: NSWindow?) {
            self.sheetParent = sheetParent
        }

        private func hasOriginalParent(_ window: NSWindow) -> Bool {
            window.sheetParent === sheetParent && (sheetParent == nil || sheetParent?.attachedSheet === window)
        }

        mutating func observe(_ marker: NSView, in window: NSWindow, fraction: NSPoint, editing: FieldTarget) -> Bool {
            var rejection: [String: Any] = [:]
            do {
                guard hasOriginalParent(window) else { throw GateBlocked("The text field's parent window changed.") }
                let sample = try NativeAcceptancePointer.target(marker, window: window, fraction: fraction, editing: editing,
                    windowFailure: { rejection = $0 }, accessibilityFailure: { rejection = $0 })
                let unchanged = matches(sample)
                previous = sample
                evidence = sample.evidence
                return unchanged
            } catch {
                rejection["reason"] = String(describing: error)
                evidence = rejection
                previous = nil
                return false
            }
        }

        fileprivate func matches(_ sample: Target) -> Bool {
            guard let previous, hasOriginalParent(sample.window), previous.clippingAncestors == sample.clippingAncestors,
                  previous.fieldOwner === sample.fieldOwner, previous.fieldEditor === sample.fieldEditor,
                  previous.screenPoint == sample.screenPoint else { return false }
            var comparisons: [String: Bool] = [:]
            return NativeAcceptancePointer.same(previous, sample, comparisons: &comparisons)
        }

        /// The same field in the same window, with only its geometry changed since it was settled.
        fileprivate func movedOnly(_ sample: Target) -> Bool {
            guard let previous, hasOriginalParent(sample.window), previous.fieldOwner === sample.fieldOwner,
                  previous.fieldEditor === sample.fieldEditor else { return false }
            return NativeAcceptancePointer.onlyGeometryChanged(previous, sample)
        }
    }

    @MainActor struct LocalButtonReadiness {
        let id: String
        let title: String
        fileprivate var hover: (probe: NSView, arrival: Arrival, observation: HoverObservation)?
        fileprivate let allowsGestureSurface: Bool
        private let allowsLazyContainer: Bool
        private var baseline: (target: Target, windowNumber: Int, uptime: TimeInterval)?
        private var stableSeconds = 0.0
        private var samples = 0
        private var lastObservation: [String: Any] = [:]
        private var covers: [[String: Any]] = []

        init(id: String, title: String, allowsGestureSurface: Bool, allowsLazyContainer: Bool = false) {
            self.id = id
            self.title = title
            self.allowsGestureSurface = allowsGestureSurface
            self.allowsLazyContainer = allowsLazyContainer
        }

        var evidence: [String: Any] {
            ["id": id, "title": title, "stableSeconds": stableSeconds, "samples": samples, "observation": lastObservation, "coveringWindows": covers]
        }

        var settledQuartzPoint: CGPoint? { baseline?.target.quartzPoint }

        mutating func observe(_ probe: NSView?, window: NSWindow, fraction: NSPoint) -> Bool {
            var rejection: [String: Any] = [:]
            lastObservation = ["status": "missing enabled public button or local probe"]
            if let probe {
                do {
                    let sample = try NativeAcceptancePointer.target(probe, window: window, fraction: fraction,
                        requireButton: !allowsGestureSurface, windowFailure: { rejection = $0 }, accessibilityFailure: { rejection = $0 })
                    let names = names(of: sample)
                    lastObservation = sample.evidence
                    lastObservation["buttonNames"] = names
                    if accepts(sample, names: names) {
                        let now = ProcessInfo.processInfo.systemUptime
                        guard let baseline, unchanged(sample, from: baseline.target, windowNumber: baseline.windowNumber) else {
                            self.baseline = (sample, window.windowNumber, now)
                            stableSeconds = 0
                            samples = 1
                            return false
                        }
                        samples += 1
                        stableSeconds = now - baseline.uptime
                        return stableSeconds >= 0.25
                    }
                } catch {
                    lastObservation = ["status": error.localizedDescription, "rejection": rejection]
                    if rejection["firstFailedClause"] as? String == "windowAtPointMatches",
                       let details = rejection["windowAtPointDetails"] as? [String: Any],
                       let number = details["number"] as? Int, (covers.last?["number"] as? Int) != number {
                        covers.append(details)
                    }
                }
            }
            baseline = nil
            stableSeconds = 0
            samples = 0
            return false
        }

        fileprivate func matches(_ target: Target) -> Bool {
            guard let baseline, stableSeconds >= 0.25, accepts(target, names: names(of: target)) else { return false }
            return unchanged(target, from: baseline.target, windowNumber: baseline.windowNumber)
        }

        /// The same accepted button in the same window, with only its geometry changed since it was settled.
        fileprivate func movedOnly(_ target: Target) -> Bool {
            guard let baseline, target.window.windowNumber == baseline.windowNumber,
                  accepts(target, names: names(of: target)) else { return false }
            return NativeAcceptancePointer.onlyGeometryChanged(baseline.target, target)
        }

        private func accepts(_ sample: Target, names: [String]) -> Bool {
            if sample.accessibilityRole == .button { return names.contains(title) }
            guard allowsGestureSurface, sample.kind == "gesture-surface" else { return false }
            // A hovered lazy-grid item answers hit tests through its row's opaque provider.
            return sample.accessibilityRole == .group
                || (allowsLazyContainer && sample.accessibilityRole.rawValue == NativeAcceptancePointer.opaqueProviderGroupRole)
        }

        private func names(of sample: Target) -> [String] {
            guard sample.accessibilityRole == .button else { return [] }
            return [sample.accessibility.accessibilityTitle?(), sample.accessibility.accessibilityLabel?()].compactMap { $0 }
        }

        private func unchanged(_ sample: Target, from previous: Target, windowNumber: Int) -> Bool {
            guard sample.window.windowNumber == windowNumber,
                  sample.screenPoint == previous.screenPoint, sample.quartzPoint == previous.quartzPoint else { return false }
            var comparisons: [String: Bool] = [:]
            return NativeAcceptancePointer.same(previous, sample, comparisons: &comparisons)
        }
    }

    private static func pause() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { continuation.resume() }
        }
    }

    static func click(_ probe: NSView, window: NSWindow, fraction: NSPoint,
                      token: UUID, buttonReadiness: LocalButtonReadiness? = nil,
                      editing: FieldTarget = .ordinary, fieldPresentation: FieldPresentation? = nil, preDown: (() -> Bool)? = nil,
                      record: ([String: Any]) throws -> Void) async throws {
        guard owner == token, CGPreflightPostEventAccess(),
              !CGEventSource.buttonState(.combinedSessionState, button: .left) else {
            throw GateBlocked("Native pointer input is unavailable or a mouse button is already held.")
        }
        var windowGuardFailure: [String: Any]?
        var accessibilityGuardFailure: [String: Any]?
        func reportWindowFailure(_ value: [String: Any]) {
            windowGuardFailure = value
            try? record(["kind": "native-pointer", "status": "refused-window", "windowGuardFailure": value,
                         "posted": [], "received": [], "ownedDownPosted": false, "ownedUpPosted": false])
        }
        func reportAccessibilityFailure(_ value: [String: Any]) {
            accessibilityGuardFailure = value
            try? record(["kind": "native-pointer", "status": "refused-accessibility", "accessibilityGuardFailure": value,
                         "posted": [], "received": [], "ownedDownPosted": false, "ownedUpPosted": false])
        }
        NativeAcceptanceStallGuard.step("pointer target")
        defer { NativeAcceptanceStallGuard.step(nil) }
        let original = try target(probe, window: window, fraction: fraction, editing: editing,
                                  requireButton: buttonReadiness?.allowsGestureSurface == false, windowFailure: reportWindowFailure,
                                  accessibilityFailure: reportAccessibilityFailure)
        if let fieldPresentation, !fieldPresentation.matches(original) {
            if fieldPresentation.movedOnly(original) { throw MovedBeforeDown(stage: "settled text field") }
            throw GateBlocked("The settled text field changed before movement.")
        }
        if let buttonReadiness, !buttonReadiness.matches(original) {
            try record(["kind": "native-pointer", "status": "refused-unsettled-button",
                "settledButton": buttonReadiness.evidence, "originalTarget": original.evidence,
                "posted": [], "received": [], "ownedDownPosted": false, "ownedUpPosted": false])
            if buttonReadiness.movedOnly(original) { throw MovedBeforeDown(stage: "settled local button") }
            throw GateBlocked("The settled local button changed before movement.")
        }
        let hover = buttonReadiness?.hover
        if let hover, let buttonReadiness {
            hover.observation.targetIsCurrent = {
                guard let sample = try? target(probe, window: window, fraction: fraction, editing: editing,
                                               requireButton: !buttonReadiness.allowsGestureSurface,
                                               windowFailure: { _ in }, accessibilityFailure: { _ in }) else { return false }
                var comparisons: [String: Bool] = [:]
                return buttonReadiness.matches(sample) && same(original, sample, comparisons: &comparisons)
            }
        }
        let tag = hover?.arrival.tag ?? Int64.random(in: 1...Int64.max)
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                 mouseCursorPosition: original.quartzPoint, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                               mouseCursorPosition: original.quartzPoint, mouseButton: .left) else {
            throw GateBlocked("The complete native pointer sequence could not be created.")
        }
        for event in [down, up] {
            event.setIntegerValueField(.eventSourceUserData, value: tag)
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        @MainActor final class Delivery {
            var events: [[String: Any]] = []
            var down = false
            var up = false
            var refusedDown: [String: Any]?
            var refusedUp = false
            var movedDuringPress: [String: Any]?
        }
        let poster = NativePointerPoster(source: source, down: down, up: up, point: original.quartzPoint,
                                         window: window.windowNumber, windowBounds: original.cgFrame,
                                         windowFrame: original.windowFrame, screenPoint: original.screenPoint, tag: tag,
                                         hoverObservation: hover?.observation)
        let delivery = Delivery(), number = window.windowNumber, point = original.point
        let acceptedMoves = window.acceptsMouseMovedEvents
        if !acceptedMoves { window.acceptsMouseMovedEvents = true }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseUp]) { event in
            let observedTag = event.cgEvent?.getIntegerValueField(.eventSourceUserData)
            let location = event.locationInWindow, observedWindow = event.windowNumber, type = event.type
            let pressed = CGEventSource.buttonState(.combinedSessionState, button: .left)
            let global = NSEvent.mouseLocation
            let dispatch = MainActor.assumeIsolated { () -> Bool in
                guard observedTag == tag else { return true }
                let root = original.root
                let local = root.convert(location, from: nil)
                let hit = root.hitTest(root.convert(local, to: root.superview))
                delivery.events.append(["type": type.rawValue, "window": observedWindow,
                    "point": [location.x, location.y], "screenPoint": [global.x, global.y],
                    "tag": tag, "buttonDown": pressed, "observedUptime": ProcessInfo.processInfo.systemUptime,
                    "hitClass": hit.map { String(describing: Swift.type(of: $0)) } ?? "none"])
                let inPlace = observedWindow == number && abs(location.x - point.x) < 0.5 && abs(location.y - point.y) < 0.5
                if type == .leftMouseDown && pressed {
                    delivery.down = true
                    // The pre-Down guard precedes the post; layout can still move until AppKit dispatches the press.
                    if inPlace {
                        delivery.refusedDown = downTargetChange(hit, original: original, probe: probe, window: window)
                    } else {
                        let refusal: [String: Any] = ["reason": "The tagged Down reached AppKit outside the verified window point.",
                            "observedWindow": observedWindow, "expectedWindow": number,
                            "observedPoint": [location.x, location.y], "expectedPoint": [point.x, point.y]]
                        delivery.refusedDown = refusal
                    }
                    poster.observedDown()
                    return delivery.refusedDown == nil
                }
                if type == .leftMouseUp {
                    if delivery.refusedDown != nil {
                        if inPlace && !pressed { delivery.refusedUp = true }
                        return false
                    }
                    if inPlace && !pressed { delivery.up = true }
                    // Recorded only: the app already received the press, so the click's own assertions decide.
                    if delivery.down { delivery.movedDuringPress = downTargetChange(hit, original: original, probe: probe, window: window) }
                    return true
                }
                return true
            }
            return dispatch ? event : nil
        }
        defer {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if !acceptedMoves { window.acceptsMouseMovedEvents = false }
        }
        var posted: [[String: Any]] = []
        var movement: [String: Any] = [:]
        var movementTargetComparisons: [String: Bool] = [:]
        var movementTarget: [String: Any] = [:]
        let preDownClauseNames = ["pointerX", "pointerY", "buttonReleased", "originalTarget"]
            + (preDown == nil ? [] : ["actionReady"])
        var preDownClauses = Dictionary(uniqueKeysWithValues: preDownClauseNames.map { ($0, "NOT_EVALUATED") })
        var preDownFirstFailure: String?
        var preDownActualPoint: NSPoint?
        var preDownTargetComparisons: [String: Bool] = [:]
        var preDownTarget: [String: Any] = [:]
        func preDownClause(_ name: String, _ passed: Bool) -> Bool {
            preDownClauses[name] = passed ? "PASS" : "FAIL"
            if !passed { preDownFirstFailure = name }
            return passed
        }
        var boundEditor = original.fieldEditor
        func resample() throws -> Target {
            let next = try target(probe, window: window, fraction: fraction, editing: editing,
                                  requireButton: buttonReadiness?.allowsGestureSurface == false, windowFailure: reportWindowFailure,
                                  accessibilityFailure: reportAccessibilityFailure)
            if let boundEditor, next.fieldEditor !== boundEditor { throw GateBlocked("The verified field editor changed before Down.") }
            boundEditor = next.fieldEditor
            return next
        }
        func originalTargetUnchanged() throws -> Bool {
            let next = try resample()
            preDownTarget = next.evidence
            return same(original, next, comparisons: &preDownTargetComparisons)
        }
        func evidence(_ status: String) -> [String: Any] {
            var value = poster.snapshot()
            value.merge(["kind": "native-pointer", "transaction": token.uuidString, "tag": tag, "status": status,
                "window": number, "point": [point.x, point.y],
                "screenPoint": [original.screenPoint.x, original.screenPoint.y], "targetKind": original.kind,
                "accessibilityRole": original.accessibilityRole.rawValue,
                "accessibilityFrame": [original.accessibilityFrame.minX, original.accessibilityFrame.minY,
                                       original.accessibilityFrame.width, original.accessibilityFrame.height],
                "posted": posted + (value["posted"] as? [[String: Any]] ?? []), "received": delivery.events,
                "localMonitorDownObserved": delivery.down, "localMonitorUpObserved": delivery.up,
                "localMonitorUpRefused": delivery.refusedUp,
                "upDeliveryAcknowledged": false, "movement": movement,
                "movementTargetComparisons": movementTargetComparisons,
                "movementTarget": movementTarget,
                "preDownGuard": ["firstFailedClause": preDownFirstFailure ?? "NONE",
                    "clauses": preDownClauseNames.map { ["name": $0, "status": preDownClauses[$0] ?? "NOT_EVALUATED"] },
                    "actualScreenPoint": preDownActualPoint.map { [$0.x, $0.y] } ?? [],
                    "originalTarget": original.evidence, "currentTarget": preDownTarget,
                    "targetComparisons": preDownTargetComparisons]]) { _, new in new }
            if let windowGuardFailure { value["windowGuardFailure"] = windowGuardFailure }
            if let accessibilityGuardFailure { value["accessibilityGuardFailure"] = accessibilityGuardFailure }
            if let refusedDown = delivery.refusedDown { value["downTargetRefusal"] = refusedDown }
            if let movedDuringPress = delivery.movedDuringPress { value["movedDuringPress"] = movedDuringPress }
            return value
        }

        do {
            try Task.checkCancellation()
            func validateMovementTarget() throws {
                let next = try resample()
                movementTarget = next.evidence
                guard same(original, next, comparisons: &movementTargetComparisons) else {
                    // As before Down: only the same control's geometry moved and no button input was posted.
                    if Set(movementTargetComparisons.filter { !$0.value }.keys).isSubset(of: MovedBeforeDown.geometry) {
                        throw MovedBeforeDown(stage: "pointer movement")
                    }
                    throw GateBlocked("The original native pointer target changed before movement.")
                }
            }
            if let hover {
                let arrival = hover.arrival
                movement = arrival.evidence
                movement["hoverCountsAtArrival"] = arrival.counts
                movement["originalMoveObserved"] = hover.observation.valid
                movement["interruption"] = hover.observation.interruption
                let counts = NativePointerPoster.buttonDragScrollCounts()
                movement["hoverCountsAtRevalidation"] = counts
                posted = movement["posted"] as? [[String: Any]] ?? []
                delivery.events = (movement["received"] as? [[String: Any]] ?? []).filter { $0["tagMatches"] as? Bool == true }
                guard hover.probe === probe, arrival.transaction == token, arrival.window === window,
                      arrival.root === original.root, arrival.windowFrame == original.windowFrame,
                      hover.observation.valid else {
                    throw GateBlocked("The delivered hover changed before button input.")
                }
                // The hover arrived where the control was; it has moved since, before any button input.
                if arrival.point != original.quartzPoint { throw MovedBeforeDown(stage: "hover arrival") }
                try validateMovementTarget()
            } else {
                NativeAcceptanceStallGuard.step("pointer move")
                try await move(to: original.quartzPoint, window: window, token: token, source: source, tag: tag,
                               validate: validateMovementTarget, record: { value in
                    movement = value
                    posted = value["posted"] as? [[String: Any]] ?? []
                })
            }
            NativeAcceptanceStallGuard.step("pointer pre-Down guard")
            let actual = NSEvent.mouseLocation
            preDownActualPoint = actual
            guard preDownClause("pointerX", abs(actual.x - original.screenPoint.x) < 0.5),
                  preDownClause("pointerY", abs(actual.y - original.screenPoint.y) < 0.5),
                  preDownClause("buttonReleased", !CGEventSource.buttonState(.combinedSessionState, button: .left)) else {
                throw GateBlocked("The actual system pointer or original control changed before Down.")
            }
            guard preDownClause("originalTarget", try originalTargetUnchanged()) else {
                let changed = Set(preDownTargetComparisons.filter { !$0.value }.keys)
                // Only the same control's geometry moved; any identity change stays a refusal.
                if !changed.isEmpty, changed.isSubset(of: MovedBeforeDown.geometry) {
                    throw MovedBeforeDown()
                }
                throw GateBlocked("The actual system pointer or original control changed before Down.")
            }
            NativeAcceptanceStallGuard.detail("action readiness")
            if let preDown, !preDownClause("actionReady", preDown()) {
                throw NativeAcceptancePointer.actionNotReady
            }
            try record(evidence("prepared"))
            try Task.checkCancellation()
            NativeAcceptanceStallGuard.step("pointer button")
            let worker = Task.detached { await poster.run() }
            await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                poster.cancel()
            }
            let state = poster.snapshot()
            if state["ownedDownPosted"] as? Bool == true && state["buttonReleased"] as? Bool != true {
                cleanupFailure = "The owned native mouse button could not be released."
                throw GateBlocked(cleanupFailure!)
            }
            try Task.checkCancellation()
            // The poster's last check found the hovered control no longer current and posted no Down: with valid hover, no
            // foreign input and the pointer in place, a control that only moved is approached again.
            let pointer = NSEvent.mouseLocation
            if state["ownedDownPosted"] as? Bool != true,
               state["error"] as? String == "The observed input or button changed before Down.",
               state["originalHoverValidAtDown"] as? Bool == true, state["hoverInterruptionAtDown"] == nil,
               abs(pointer.x - original.screenPoint.x) < 0.5, abs(pointer.y - original.screenPoint.y) < 0.5,
               !CGEventSource.buttonState(.combinedSessionState, button: .left),
               let next = try? resample(), onlyGeometryChanged(original, next) {
                throw MovedBeforeDown(stage: "Down post")
            }
            guard state["buttonDownObserved"] as? Bool == true,
                  state["buttonReleased"] as? Bool == true,
                  state["error"] == nil, delivery.down else {
                throw GateBlocked("The native pointer transaction lacks a verified OS button lifecycle.")
            }
            if let refusal = delivery.refusedDown {
                // The monitor swallows the refused Down and its Up, so the app receives no button input. Once the Up was
                // swallowed too, a control that only moved within this window is approached again, after a hover only an uninterrupted one.
                let upDeadline = ProcessInfo.processInfo.systemUptime + 0.5 * NativeAcceptancePatience.factor
                while !delivery.refusedUp && ProcessInfo.processInfo.systemUptime < upDeadline { await pause() }
                let comparisons = refusal["comparisons"] as? [String: Bool]
                // The same control, hit, editor, role, hosting and clip views, with only its geometry changed.
                if hover?.observation.valid ?? true, delivery.refusedUp, !delivery.up, comparisons?["probeInWindow"] == true,
                   comparisons?["probeFrame"] == false, !CGEventSource.buttonState(.combinedSessionState, button: .left),
                   let next = try? resample(), onlyGeometryChanged(original, next) {
                    throw MovedBeforeDown(stage: "Down dispatch")
                }
                throw GateBlocked(refusal["reason"] as? String ?? "AppKit refused the tagged Down.")
            }
            // The OS releases the button before AppKit dispatches the Up to the local monitor.
            NativeAcceptanceStallGuard.step("pointer Up delivery")
            let upDeadline = ProcessInfo.processInfo.systemUptime + 0.5 * NativeAcceptancePatience.factor
            while !delivery.up && ProcessInfo.processInfo.systemUptime < upDeadline { await pause() }
            try record(evidence("delivered"))
        } catch {
            try record(evidence("failed: " + String(describing: error)))
            throw error
        }
    }

    private static var owner: UUID?
    private static var cleanupFailure: String?
}

/// Classifies window-server and layout samples of a native input target until it is settled or permanently refused.
struct NativeInputSettling {
    struct Window: Equatable {
        let number: Int
        let bounds: CGRect
        let alpha: Double
        let leaving: Bool
    }

    struct Sample: Equatable {
        var windows: [Window] = []
        var targetWindow = 0
        var targetFrame = CGRect.null
        var targetActive = false
        var pointWindow: Int?
        var pointWindowOwned = false
        var probeExpected = false
        var probe: ObjectIdentifier?
        var geometry: [CGRect] = []
        var clipped = false

        var leavingCover: Int? {
            guard let covering = pointWindow, covering != targetWindow, pointWindowOwned,
                  windows.contains(where: { $0.number == covering && $0.leaving }) else { return nil }
            return covering
        }

        var evidence: [String: Any] {
            func rect(_ value: CGRect) -> [Any] {
                [value.minX, value.minY, value.width, value.height].map { $0.isFinite ? Double($0) as Any : String(describing: $0) }
            }
            let listed = windows.map { window -> [String: Any] in
                ["number": window.number, "bounds": rect(window.bounds), "alpha": window.alpha, "leaving": window.leaving]
            }
            return ["windows": listed,
                    "targetWindow": targetWindow, "targetFrame": rect(targetFrame), "targetActive": targetActive,
                    "windowAtPoint": pointWindow ?? -1, "windowAtPointOwned": pointWindowOwned,
                    "probeFound": probe != nil, "geometry": geometry.map(rect), "clipped": clipped]
        }
    }

    enum Decision: Equatable {
        case wait(String)
        case settled
        case reveal
        case covered(Int)
        case inactive
        case missing
    }

    static let stableSeconds: TimeInterval = 0.25
    static let limitSeconds: TimeInterval = 10 * NativeAcceptancePatience.factor
    static let revealLimit = 2
    static let leavingCover = "a closing window of this app covers the input point"
    static let changing = "window or target geometry changed"

    private var previous: Sample?
    private var stableSince: TimeInterval = 0
    private var reportedCover: Int?
    private(set) var samples = 0
    private(set) var changes = 0
    private(set) var stableFor: TimeInterval = 0
    private(set) var transitions: [[String: Any]] = []

    mutating func reset() {
        previous = nil
        stableFor = 0
    }

    mutating func observe(_ sample: Sample, at now: TimeInterval) -> Decision {
        samples += 1
        if let previous, previous == sample {
            stableFor = now - stableSince
        } else {
            if let previous {
                changes += 1
                note(Self.difference(previous, sample), at: now)
            }
            previous = sample
            stableSince = now
            stableFor = 0
        }
        if let covering = sample.leavingCover {
            if reportedCover != covering { note(["leavingWindow": covering], at: now) }
            reportedCover = covering
            return .wait(Self.leavingCover)
        }
        guard stableFor >= Self.stableSeconds else { return .wait(Self.changing) }
        if sample.probeExpected && sample.probe == nil { return .missing }
        if let covering = sample.pointWindow, covering != sample.targetWindow { return .covered(covering) }
        if !sample.targetActive { return .inactive }
        return sample.clipped ? .reveal : .settled
    }

    private mutating func note(_ change: [String: Any], at now: TimeInterval) {
        guard transitions.count < 32 else { return }
        transitions.append(change.merging(["uptime": now]) { _, new in new })
    }

    static func difference(_ old: Sample, _ new: Sample) -> [String: Any] {
        var changed: [String] = []
        if old.windows != new.windows { changed.append("windows") }
        if old.targetFrame != new.targetFrame || old.targetActive != new.targetActive { changed.append("target-window") }
        if old.pointWindow != new.pointWindow || old.pointWindowOwned != new.pointWindowOwned { changed.append("window-at-point") }
        if old.probe != new.probe { changed.append("probe") }
        if old.geometry != new.geometry { changed.append("geometry") }
        if old.clipped != new.clipped { changed.append("clipping") }
        let before = Dictionary(old.windows.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.windows.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        let moved = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        return ["changed": changed, "windows": moved, "windowAtPoint": new.pointWindow ?? -1, "clipped": new.clipped]
    }
}
