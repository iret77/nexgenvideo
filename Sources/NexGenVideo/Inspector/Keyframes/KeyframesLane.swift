import AppKit
import SwiftUI

enum KeyframesMetrics {
    /// Map a timeline frame into the lane's local x. Inverse of `frameAt(...)`.
    static func xForFrame(_ f: Int, clipStart: Int, span: Int, width: CGFloat) -> CGFloat {
        let t = Double(f - clipStart) / Double(max(1, span))
        return CGFloat(max(0, min(1, t))) * width
    }

    /// Map a local x back to a timeline frame, clamped to the clip's range.
    static func frameAt(x: CGFloat, clipStart: Int, span: Int, width: CGFloat) -> Int {
        guard width > 0 else { return clipStart }
        let t = max(0, min(1, x / width))
        return clipStart + Int((t * Double(span)).rounded())
    }
}

private struct HorizontalOverflowClip: Shape {
    let horizontalOverflow: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: rect.minX - horizontalOverflow,
            y: rect.minY,
            width: rect.width + horizontalOverflow * 2,
            height: rect.height
        ))
    }
}

/// Inspector ruler + colored clip strip block
struct ClipRulerBlock: View {
    let clip: Clip
    let tint: Color
    let onSeek: (Int) -> Void
    @Environment(EditorViewModel.self) private var editor

    private var span: Int { max(1, clip.endFrame - clip.startFrame) }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: AppTheme.Spacing.none) {
                RulerView(clipStart: clip.startFrame, span: span, fps: editor.timeline.fps)
                    .frame(height: AppTheme.Timeline.keyframeRulerHeight)
                RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                    .fill(tint.opacity(AppTheme.Opacity.medium))
                    .overlay(alignment: .leading) {
                        Text(editor.clipDisplayLabel(for: clip))
                            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                            .foregroundStyle(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.nearOpaque))
                            .padding(.horizontal, AppTheme.Spacing.sm)
                            .lineLimit(1)
                    }
                    .frame(height: AppTheme.Timeline.keyframeStripHeight)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in seek(at: v.location.x, width: proxy.size.width) }
                    .onEnded { v in seek(at: v.location.x, width: proxy.size.width) }
            )
        }
        .frame(height: AppTheme.Timeline.keyframeRulerHeight + AppTheme.Timeline.keyframeStripHeight)
    }

    private func seek(at x: CGFloat, width: CGFloat) {
        onSeek(KeyframesMetrics.frameAt(x: x, clipStart: clip.startFrame, span: span, width: width))
    }
}

struct KeyframeDrag {
    let start: CGPoint
    let originalFrame: Int
    var currentFrame: Int

    /// SwiftUI ends a press without a callback when a menu opens over it, so the next press can still find its drag.
    func belongs(to start: CGPoint, frames: [Int]) -> Bool {
        self.start == start && frames.contains(currentFrame)
    }
}

/// Per-property keyframe track
struct KeyframesLaneRow: View {
    let clip: Clip
    let target: InspectorKeyframeTarget
    let accessibilityName: String
    let frames: [Int]
    let tint: Color
    @Binding var snapX: CGFloat?

    @Environment(EditorViewModel.self) private var editor
    @State private var drag: KeyframeDrag?
    @State private var snapState = SnapEngine.SnapState()

    private var span: Int { max(1, clip.endFrame - clip.startFrame) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
                Canvas { ctx, size in
                    let half = AppTheme.Timeline.keyframeDiamondSize / 2
                    let y = size.height / 2
                    for f in displayedFrames() {
                        let x = KeyframesMetrics.xForFrame(f, clipStart: clip.startFrame, span: span, width: size.width)
                        var d = Path()
                        d.move(to: CGPoint(x: x, y: y - half))
                        d.addLine(to: CGPoint(x: x + half, y: y))
                        d.addLine(to: CGPoint(x: x, y: y + half))
                        d.addLine(to: CGPoint(x: x - half, y: y))
                        d.closeSubpath()
                        ctx.fill(d, with: .color(tint))
                        ctx.stroke(
                            d,
                            with: .color(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.settingsWindow)),
                            lineWidth: AppTheme.BorderWidth.hairline
                        )
                    }
                }

                // Per-kf invisible hit areas for right-click context menus.
                // Identified by position: a drag moves the frame, and replacing the pressed area would end that drag.
                ForEach(Array(frames.enumerated()), id: \.offset) { _, kf in
                    let x = KeyframesMetrics.xForFrame(kf, clipStart: clip.startFrame, span: span, width: proxy.size.width)
                    AppTheme.Background.clearColor
                        .frame(
                            width: AppTheme.Timeline.keyframeHitTolerance * 2,
                            height: AppTheme.Timeline.keyframeRowHeight
                        )
                        .contentShape(Rectangle())
                        .reviewAcceptanceProbe("editing.keyframe." + target.identifier + "." + String(kf))
                        .contextMenu { contextMenu(for: kf) }
                        // Last, because a positioned view fills the whole lane.
                        .position(x: x, y: AppTheme.Timeline.keyframeRowHeight / 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(width: proxy.size.width))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityName)
        .reviewAcceptanceProbe("editing.keyframe-lane." + target.identifier)
    }

    private func displayedFrames() -> [Int] {
        guard let drag else { return frames }
        return frames.map { $0 == drag.originalFrame ? drag.currentFrame : $0 }
    }

    // MARK: - Gestures

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if let left = drag,
                   !left.belongs(to: value.startLocation, frames: editor.clipFor(id: clip.id).map(target.frames(in:)) ?? []) {
                    if left.currentFrame != left.originalFrame { editor.revertClipProperty(clipId: clip.id) }
                    drag = nil
                    snapState = SnapEngine.SnapState()
                }
                if drag == nil {
                    if let hit = nearestKf(at: value.startLocation.x, width: width) {
                        drag = KeyframeDrag(start: value.startLocation, originalFrame: hit, currentFrame: hit)
                        return
                    }
                    // Empty-area click: scrub.
                    seek(at: value.location.x, width: width)
                    return
                }
                guard var d = drag else { return }
                let pxPerFrame = max(0.0001, width / Double(span))
                let raw = KeyframesMetrics.frameAt(x: value.location.x, clipStart: clip.startFrame, span: span, width: width)
                let snapped = applySnap(raw: raw, pxPerFrame: pxPerFrame, width: width)
                if snapped != d.currentFrame {
                    target.move(clipID: clip.id, from: d.currentFrame, to: snapped, editor: editor)
                    let kfStillAtCurrent = editor.clipFor(id: clip.id).map { target.frames(in: $0).contains(d.currentFrame) } ?? false
                    if !kfStillAtCurrent {
                        d.currentFrame = snapped
                        drag = d
                    }
                }
            }
            .onEnded { value in
                if let d = drag {
                    if d.currentFrame != d.originalFrame {
                        editor.commitMoveKeyframe(clipId: clip.id)
                    } else {
                        // No-op drag: clear the drag-before snapshot so a future commit
                        // doesn't pull in stale state.
                        editor.revertClipProperty(clipId: clip.id)
                    }
                    drag = nil
                    snapState = SnapEngine.SnapState()
                    snapX = nil
                } else {
                    seek(at: value.location.x, width: width)
                }
            }
    }

    // MARK: - Snap

    private func applySnap(raw: Int, pxPerFrame: Double, width: CGFloat) -> Int {
        let targets = snapTargets()
        let candidate: Int
        if let snap = SnapEngine.findSnap(
            position: raw,
            targets: targets,
            state: &snapState,
            baseThreshold: AppTheme.Timeline.keyframeSnapThresholdPixels,
            pixelsPerFrame: pxPerFrame
        ) {
            candidate = snap.frame
        } else {
            candidate = raw
        }

        let clamped = max(clip.startFrame, min(clip.endFrame, candidate))
        if clamped == candidate, candidate != raw {
            snapX = KeyframesMetrics.xForFrame(candidate, clipStart: clip.startFrame, span: span, width: width)
        } else {
            snapX = nil
        }
        return clamped
    }

    /// Snap targets pulled from the same clip: in-range playhead, clip edges, and kfs of other properties.
    private func snapTargets() -> [SnapEngine.SnapTarget] {
        var targets: [SnapEngine.SnapTarget] = []
        let playheadFrame = editor.activeFrame
        if clip.contains(timelineFrame: playheadFrame) {
            targets.append(.init(frame: playheadFrame, kind: .playhead))
        }
        targets.append(.init(frame: clip.startFrame, kind: .clipEdge))
        targets.append(.init(frame: clip.endFrame, kind: .clipEdge))
        for p in AnimatableProperty.allCases where InspectorKeyframeTarget.clip(p) != target {
            for f in editor.keyframeFrames(clipId: clip.id, property: p) {
                targets.append(.init(frame: f, kind: .clipEdge))
            }
        }
        return targets
    }

    // MARK: - Hit testing / coords

    private func nearestKf(at x: CGFloat, width: CGFloat) -> Int? {
        var best: (frame: Int, dx: CGFloat)?
        for f in frames {
            let kx = KeyframesMetrics.xForFrame(f, clipStart: clip.startFrame, span: span, width: width)
            let dx = abs(x - kx)
            if dx <= AppTheme.Timeline.keyframeHitTolerance,
               dx < (best?.dx ?? .greatestFiniteMagnitude) {
                best = (f, dx)
            }
        }
        return best?.frame
    }

    private func seek(at x: CGFloat, width: CGFloat) {
        editor.seekToFrame(KeyframesMetrics.frameAt(x: x, clipStart: clip.startFrame, span: span, width: width))
    }

    // MARK: - Context menu

    @ViewBuilder
    private func contextMenu(for frame: Int) -> some View {
        let current = target.interpolation(in: clip, at: frame) ?? .smooth
        Button { target.setInterpolation(.linear, clipID: clip.id, frame: frame, editor: editor) } label: {
            Label("Linear", systemImage: current == .linear ? "checkmark" : "")
        }
        Button { target.setInterpolation(.smooth, clipID: clip.id, frame: frame, editor: editor) } label: {
            Label("Smooth", systemImage: current == .smooth ? "checkmark" : "")
        }
        Button { target.setInterpolation(.hold, clipID: clip.id, frame: frame, editor: editor) } label: {
            Label("Hold", systemImage: current == .hold ? "checkmark" : "")
        }
        Divider() // app-theme: native-menu-divider
        Button("Delete Keyframe", role: .destructive) {
            target.remove(clipID: clip.id, frame: frame, editor: editor)
        }
        Divider() // app-theme: native-menu-divider
        Button("Clear Animation", role: .destructive) {
            target.clear(clipID: clip.id, editor: editor)
        }
    }
}

/// Right-side panel: ruler + clip strip + per-property lane rows + single playhead.
struct KeyframesPanel: View {
    let clip: Clip
    let effectsOnly: Bool
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var snapX: CGFloat?

    init(clip: Clip, initialSnapX: CGFloat? = nil, effectsOnly: Bool = false) {
        self.clip = clip
        self.effectsOnly = effectsOnly
        _snapX = State(initialValue: initialSnapX)
    }

    private static let videoRows: [AnimatableProperty] = [
        .position, .scale, .rotation, .opacity, .crop,
    ]
    private static let audioRows: [AnimatableProperty] = [.volume]

    private var rows: [InspectorKeyframeTarget] {
        if effectsOnly {
            return (clip.effects ?? []).flatMap { effect in
                (EffectRegistry.descriptor(id: effect.type)?.params ?? []).compactMap { parameter in
                    guard effect.params[parameter.key]?.track?.isActive == true else { return nil }
                    return InspectorKeyframeTarget.effect(type: effect.type, key: parameter.key)
                }
            }
        }
        return (clip.mediaType == .audio ? Self.audioRows : Self.videoRows).map(InspectorKeyframeTarget.clip)
    }

    private var tint: Color { Color(nsColor: clip.sourceClipType.themeColor) }
    private var span: Int { max(1, clip.endFrame - clip.startFrame) }
    private var timelineLeadingInset: CGFloat {
        AppTheme.Timeline.keyframeLaneLabelWidth * interfaceScale + AppTheme.Spacing.sm
    }
    private var wideLayoutMinimumWidth: CGFloat {
        timelineLeadingInset + AppTheme.Timeline.keyframeLaneMinimumTrackWidth
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            panel(labelsAboveTracks: false)
                .frame(minWidth: wideLayoutMinimumWidth)
            panel(labelsAboveTracks: true)
        }
        .background {
            AppRelaunchClickProbe(identifier: "inspector.keyframes.panel")
        }
    }

    private func panel(labelsAboveTracks: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            rulerRow(labelsAboveTracks: labelsAboveTracks)
            if effectsOnly && rows.isEmpty {
                Text("Add an effect keyframe with the diamond beside a value.")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows, id: \.self) { property in
                laneRow(property, labelsAboveTracks: labelsAboveTracks)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func rulerRow(labelsAboveTracks: Bool) -> some View {
        if labelsAboveTracks {
            ruler
        } else {
            HStack(spacing: AppTheme.Spacing.sm) {
                AppTheme.Background.clearColor
                    .frame(width: AppTheme.Timeline.keyframeLaneLabelWidth * interfaceScale)
                ruler
            }
        }
    }

    private var ruler: some View {
        ClipRulerBlock(clip: clip, tint: tint, onSeek: { editor.seekToFrame($0) })
            .frame(maxWidth: .infinity)
            .reviewAcceptanceProbe("editing.keyframe-ruler")
            .background {
                AppRelaunchClickProbe(identifier: "inspector.keyframes.ruler")
            }
            .overlay {
                timelineOverlay(
                    showsPlayheadTriangle: true,
                    identifier: "inspector.keyframes.ruler.overlay"
                )
            }
    }

    @ViewBuilder
    private func laneRow(_ property: InspectorKeyframeTarget, labelsAboveTracks: Bool) -> some View {
        if labelsAboveTracks {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                laneLabel(property, alignment: .leading, fixedWidth: false)
                laneTrack(property)
            }
        } else {
            HStack(spacing: AppTheme.Spacing.sm) {
                laneLabel(property, alignment: .trailing, fixedWidth: true)
                laneTrack(property)
            }
        }
    }

    private func laneLabel(
        _ property: InspectorKeyframeTarget,
        alignment: Alignment,
        fixedWidth: Bool
    ) -> some View {
        Text(property.label)
            .interfaceFont(
                size: AppTheme.Typography.metadata,
                weight: AppTheme.FontWeight.medium
            )
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .lineLimit(1)
            .frame(
                width: fixedWidth ? AppTheme.Timeline.keyframeLaneLabelWidth * interfaceScale : nil,
                alignment: alignment
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .background {
                AppRelaunchClickProbe(
                    identifier: "inspector.keyframes.lane.\(property.identifier).label"
                )
            }
    }

    private func laneTrack(_ property: InspectorKeyframeTarget) -> some View {
        KeyframesLaneRow(
            clip: clip,
            target: property,
            accessibilityName: property.label,
            frames: property.frames(in: clip),
            tint: tint,
            snapX: $snapX
        )
        .frame(maxWidth: .infinity)
        .frame(height: AppTheme.Timeline.keyframeRowHeight)
        .background {
            AppRelaunchClickProbe(
                identifier: "inspector.keyframes.lane.\(property.identifier).track"
            )
        }
        .overlay {
            timelineOverlay(
                showsPlayheadTriangle: false,
                identifier: "inspector.keyframes.lane.\(property.identifier).overlay"
            )
        }
    }

    private func timelineOverlay(
        showsPlayheadTriangle: Bool,
        identifier: String
    ) -> some View {
        ZStack(alignment: .topLeading) {
            playheadOverlay(showsTriangle: showsPlayheadTriangle, identifier: identifier)
            snapOverlay(identifier: identifier)
        }
        .background {
            AppRelaunchClickProbe(identifier: identifier)
        }
        .clipShape(HorizontalOverflowClip(
            horizontalOverflow: showsPlayheadTriangle
                ? AppTheme.Timeline.playheadTriangleSize / 2 + AppTheme.BorderWidth.thin / 2
                : AppTheme.Spacing.none
        ))
        .allowsHitTesting(false)
    }

    /// Dashed yellow vertical line at the active snap x
    @ViewBuilder
    private func snapOverlay(identifier: String) -> some View {
        if let x = snapX {
            Canvas { ctx, size in
                var p = Path()
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(
                    p,
                    with: .color(AppTheme.Timeline.snapGuideColor),
                    style: StrokeStyle(
                        lineWidth: AppTheme.BorderWidth.thin,
                        dash: AppTheme.Border.regularDash
                    )
                )
            }
            .background {
                AppRelaunchClickProbe(identifier: "\(identifier).snap")
            }
            .allowsHitTesting(false)
        }
    }

    private func playheadOverlay(showsTriangle: Bool, identifier: String) -> some View {
        GeometryReader { proxy in
            let frame = editor.activeFrame
            if clip.contains(timelineFrame: frame) {
                let x = KeyframesMetrics.xForFrame(frame, clipStart: clip.startFrame, span: span, width: proxy.size.width)
                Canvas { ctx, size in
                    let path = CGMutablePath()
                    Playhead.appendPath(
                        path,
                        x: x,
                        top: showsTriangle ? AppTheme.Timeline.playheadTriangleSize : AppTheme.Spacing.none,
                        bottom: size.height,
                        triangle: showsTriangle
                    )
                    let color = Color(nsColor: AppTheme.Timeline.playhead)
                    ctx.fill(Path(path), with: .color(color))
                    ctx.stroke(Path(path), with: .color(color), lineWidth: AppTheme.BorderWidth.thin)
                }
                .background {
                    AppRelaunchClickProbe(identifier: "\(identifier).playhead")
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Reuses TimelineRuler.draw inside an NSView so the inspector ruler matches the main timeline.
private struct RulerView: NSViewRepresentable {
    let clipStart: Int
    let span: Int
    let fps: Int

    func makeNSView(context: Context) -> RulerNSView { RulerNSView() }
    func updateNSView(_ v: RulerNSView, context: Context) {
        v.clipStart = clipStart; v.span = span; v.fps = fps; v.needsDisplay = true
    }

    final class RulerNSView: NSView {
        var clipStart = 0
        var span = 1
        var fps = 30
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
            let pxPerFrame = Double(bounds.width) / Double(max(1, span))
            TimelineRuler.draw(
                in: bounds,
                fps: fps,
                pixelsPerFrame: pxPerFrame,
                scrollOffsetX: CGFloat(clipStart) * pxPerFrame,
                context: ctx
            )
        }
    }
}
