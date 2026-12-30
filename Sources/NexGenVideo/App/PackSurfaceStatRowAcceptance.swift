import AppKit
import SwiftUI

/// The Audio Analysis stat row at the default and the minimum surface width: every value stays on one line,
/// inside its tile and the row; only a value wider than the whole row may truncate; tiles wrap only when full.
@MainActor
enum PackSurfaceStatRowAcceptance {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Tile {
        let id: String
        let value: String
        let frame: CGRect
        let valueFrame: CGRect
    }

    static let longTrackName = "claude-mouse-owner-session-extended-final-master.mp3"
    private static let tilePrefix = "pack.stat.tile."
    private static let tolerance: CGFloat = 1

    static func run(editor: EditorViewModel, projectWindow: NSWindow?, output: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let declared = editor.availableCockpitPackSurfaces + (editor.uiContract?.cockpitSurfaces ?? [])
        guard let surface = declared.first(where: { $0.phase == "analysis" && trackBinding(in: $0) != nil }),
              let bindings = statBindings(in: surface), let trackID = trackBinding(in: surface)?.label else {
            throw Failure("The loaded pack declares no Audio Analysis stat row with a track file name")
        }
        let scale = AppTheme.Typography.validatedScale(UserDefaults.standard.double(forKey: AppTheme.Typography.scaleKey))
        let visible = (projectWindow?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(origin: .zero, size: AppTheme.Window.projectDefault)
        let defaultWidth = VideoProject.defaultProjectContentSize(visible: visible).width
            - AppTheme.Layout.workflowSidebarDefault - AppTheme.Layout.productionInspectorDefault
        let wasKey = projectWindow?.isKeyWindow == true
        defer { if wasKey, projectWindow?.isKeyWindow == false { projectWindow?.makeKeyAndOrderFront(nil) } }
        for (name, width) in [("default", defaultWidth), ("minimum", AppTheme.Layout.previewMinWidth)] {
            var unavailable = false
            let host = NSHostingView(rootView: DeclarativePackSurfaceView(surface: surface, onUnavailable: { unavailable = true })
                .environment(editor)
                .environment(\.interfaceScale, scale)
                .environment(\.pipelineAcceptanceProbes, true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.Background.surfaceColor))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: AppTheme.Window.projectMin.height),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil); window.contentView = nil }
            guard await WorkspaceUIAcceptance.waitUntil(timeout: .seconds(15), {
                host.layoutSubtreeIfNeeded()
                return unavailable || (row(in: host) != nil && !tiles(in: host).isEmpty)
            }), !unavailable, let rowFrame = row(in: host) else {
                _ = WorkspaceUIAcceptance.snapshot(host, at: output.appendingPathComponent("\(name)-missing.png"))
                throw Failure("The \(name)-width Audio Analysis surface did not render its stat row")
            }
            host.layoutSubtreeIfNeeded()
            let live = tiles(in: host)
            var problems = defects(row: rowFrame, tiles: live, scale: scale)
            if rowFrame.minX < -tolerance || rowFrame.maxX > host.bounds.width + tolerance {
                problems.append("the row \(NSStringFromRect(rowFrame)) leaves the surface width \(host.bounds.width)")
            }
            _ = WorkspaceUIAcceptance.snapshot(host, at: output.appendingPathComponent("\(name).png"))
            if !problems.isEmpty {
                throw Failure("Audio Analysis stat row at the \(name) width: " + problems.joined(separator: "; "))
            }
            let rendered = Dictionary(live.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
            let longTiles = bindings.compactMap { binding -> StatTile? in
                if binding.label == trackID { return StatTile(label: binding.label, value: longTrackName) }
                return rendered[binding.label].map { StatTile(label: binding.label, value: $0) }
            }
            let longHost = NSHostingView(rootView: StatRow(tiles: longTiles)
                .environment(\.interfaceScale, scale)
                .environment(\.pipelineAcceptanceProbes, true)
                .frame(width: rowFrame.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AppTheme.Background.surfaceColor))
            window.contentView = longHost
            _ = await WorkspaceUIAcceptance.waitUntil(timeout: .seconds(5), {
                longHost.layoutSubtreeIfNeeded()
                return tiles(in: longHost).count == longTiles.count
            })
            let long = tiles(in: longHost)
            guard long.count == longTiles.count, long.contains(where: { $0.value == longTrackName }),
                  let longRow = row(in: longHost) else {
                throw Failure("The \(name)-width stat row with a long track file name rendered \(long.count) of \(longTiles.count) tiles")
            }
            var longProblems = defects(row: longRow, tiles: long, scale: scale)
            if let track = long.first(where: { $0.value == longTrackName }), let cut = try cutNameDefect(track, in: longHost) {
                longProblems.append(cut)
            }
            _ = WorkspaceUIAcceptance.snapshot(longHost, at: output.appendingPathComponent("\(name)-long-track.png"))
            if !longProblems.isEmpty {
                throw Failure("Audio Analysis stat row with a long track file name at the \(name) width: "
                    + longProblems.joined(separator: "; "))
            }
        }
    }

    /// Geometry defects of one rendered stat row; empty when every value reads on one line inside its tile.
    static func defects(row: CGRect, tiles: [Tile], scale: Double) -> [String] {
        var problems: [String] = []
        let lineHeight = valueLine("Ag", scale: scale).height
        let chrome = AppTheme.Spacing.md * 2
        for tile in tiles {
            if !row.insetBy(dx: -tolerance, dy: -tolerance).contains(tile.frame) {
                problems.append("tile \(tile.id) \(NSStringFromRect(tile.frame)) leaves the row \(NSStringFromRect(row))")
            }
            if !tile.frame.insetBy(dx: -tolerance, dy: -tolerance).contains(tile.valueFrame) {
                problems.append("value of \(tile.id) is clipped by its tile")
            }
            if tile.valueFrame.height > lineHeight + tolerance {
                problems.append("value of \(tile.id) wraps (\(tile.valueFrame.height) pt tall, one line is \(lineHeight) pt)")
            }
            let natural = valueLine(tile.value, scale: scale).width
            if tile.valueFrame.width < natural - tolerance, natural + chrome <= row.width - tolerance {
                problems.append("value of \(tile.id) is cut to \(tile.valueFrame.width) of \(natural) pt "
                    + "although the row is \(row.width) pt")
            }
        }
        let ordered = tiles.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        for (previous, next) in zip(ordered, ordered.dropFirst()) where next.frame.minY > previous.frame.minY + tolerance {
            if next.frame.width <= row.maxX - previous.frame.maxX - AppTheme.Spacing.sm - tolerance {
                problems.append("tile \(next.id) starts a new line although it fits beside \(previous.id)")
            }
        }
        return problems
    }

    /// A shortened file name keeps its beginning and its extension. The frames are the same whichever end is cut, so this
    /// reads the drawn text.
    static func cutNameDefect(_ tile: Tile, in host: NSView) throws -> String? {
        let area = tile.valueFrame.insetBy(dx: -AppTheme.Spacing.xs, dy: -AppTheme.Spacing.xs).intersection(host.bounds)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(area.width * 3), pixelsHigh: Int(area.height * 3),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { throw Failure("The value of \(tile.id) could not be drawn") }
        bitmap.size = area.size
        host.cacheDisplay(in: area, to: bitmap)
        guard let image = bitmap.cgImage else { throw Failure("The value of \(tile.id) could not be drawn") }
        let shown = try NativeTextRecognition.recognize(image, correctingLanguage: false).observations
            .sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }.joined()
        return cutNameDefect(shown: shown, value: tile.value).map { "value of \(tile.id) \($0)" }
    }

    static func cutNameDefect(shown: String, value: String) -> String? {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let text = plain(shown), name = plain(value)
        let suffix = plain((value as NSString).pathExtension)
        guard text.hasPrefix(name.prefix(5)), text.hasSuffix(suffix) else {
            return "reads “\(shown)” instead of keeping the start and the extension of “\(value)”"
        }
        return nil
    }

    /// The single-line size of a stat value in the row's value font.
    static func valueLine(_ text: String, scale: Double) -> CGSize {
        NSHostingView(rootView: Text(verbatim: text)
            .font(.system(size: AppTheme.Typography.section * scale, weight: AppTheme.FontWeight.semibold))
            .monospacedDigit()
            .fixedSize()).fittingSize
    }

    /// The shown row's frame in top-left coordinates of `host`.
    static func row(in host: NSView) -> CGRect? {
        shown("pack.stat.row", in: host).map { frame($0, in: host) }
    }

    /// Shown tiles with their value frames, in top-left coordinates of `host`.
    static func tiles(in host: NSView) -> [Tile] {
        probes(in: host).compactMap { probe -> Tile? in
            guard let raw = probe.identifier?.rawValue, raw.hasPrefix(tilePrefix), isShown(probe),
                  let value = probe.acceptanceText else { return nil }
            let id = String(raw.dropFirst(tilePrefix.count))
            guard let valueProbe = shown("pack.stat.value.\(id)", in: host) else { return nil }
            return Tile(id: id, value: value, frame: frame(probe, in: host), valueFrame: frame(valueProbe, in: host))
        }
    }

    private static func statBindings(in surface: CockpitSurfaceData) -> [CockpitValueBindingData]? {
        for primitive in surface.layout {
            if case .statRow(let items) = primitive { return items }
        }
        return nil
    }

    private static func trackBinding(in surface: CockpitSurfaceData) -> CockpitValueBindingData? {
        statBindings(in: surface)?.first { $0.format == .fileName }
    }

    private static func probes(in view: NSView) -> [AppRelaunchClickProbeView] {
        var result: [AppRelaunchClickProbeView] = []
        if let probe = view as? AppRelaunchClickProbeView { result.append(probe) }
        for child in view.subviews { result += probes(in: child) }
        return result
    }

    private static func isShown(_ view: NSView) -> Bool {
        !view.isHiddenOrHasHiddenAncestor && view.bounds.width > 0 && view.bounds.height > 0
    }

    private static func shown(_ identifier: String, in view: NSView) -> AppRelaunchClickProbeView? {
        probes(in: view).first { $0.identifier?.rawValue == identifier && isShown($0) }
    }

    private static func frame(_ view: NSView, in host: NSView) -> CGRect {
        let rect = view.convert(view.bounds, to: host)
        return host.isFlipped ? rect : CGRect(x: rect.minX, y: host.bounds.height - rect.maxY,
            width: rect.width, height: rect.height)
    }
}
