import SwiftUI

/// Maps song time to x in the zoomed analysis lanes. Lane gestures report x in the scrolled content's own
/// coordinates, so the horizontal scroll offset never enters the mapping.
struct AnalysisTimelineScale: Equatable {
    let duration: Double
    let contentWidth: CGFloat

    private static let tickIntervals: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600]

    init(duration: Double, viewportWidth: CGFloat, zoom: Int) {
        self.duration = duration
        let width = viewportWidth.isFinite ? max(0, viewportWidth) : 0
        contentWidth = width * CGFloat(max(1, zoom))
    }

    private var isValid: Bool { duration.isFinite && duration > 0 && contentWidth > 0 }

    func time(atContentX x: CGFloat) -> Double? {
        guard isValid, x.isFinite else { return nil }
        return Double(min(max(x / contentWidth, 0), 1)) * duration
    }

    func contentX(atTime seconds: Double) -> CGFloat {
        guard isValid, seconds.isFinite else { return 0 }
        return CGFloat(min(max(seconds / duration, 0), 1)) * contentWidth
    }

    /// The shortest whole-second interval whose ruler labels stay at least `minimumSpacing` apart.
    func majorTickInterval(minimumSpacing: Double) -> Double? {
        guard isValid, minimumSpacing.isFinite, minimumSpacing > 0 else { return nil }
        let pointsPerSecond = Double(contentWidth) / duration
        return Self.tickIntervals.first { $0 * pointsPerSecond >= minimumSpacing } ?? Self.tickIntervals.last
    }

    func majorTicks(minimumSpacing: Double) -> [Double] {
        guard let interval = majorTickInterval(minimumSpacing: minimumSpacing) else { return [] }
        return Array(stride(from: 0, through: duration, by: interval))
    }
}

/// Time labels across the lanes; with `onAdjust` it also carries the playhead's VoiceOver control.
struct AnalysisTimeRuler: View {
    let scale: AnalysisTimelineScale
    let height: CGFloat
    var position: Double = 0
    var onAdjust: ((Double) -> Void)? = nil
    /// Steps by song section instead of seconds; true moves forward.
    var onStep: ((Bool) -> Void)? = nil

    private static let accessibilityStep: Double = 5

    @ViewBuilder
    var body: some View {
        if let onStep {
            ruler
                .accessibilityLabel("Song section")
                .accessibilityValue("\(PackSurfaceFormat.mmss(position)) of \(PackSurfaceFormat.mmss(scale.duration))")
                .accessibilityAdjustableAction { direction in
                    if direction == .increment { onStep(true) } else if direction == .decrement { onStep(false) }
                }
        } else if let onAdjust {
            ruler
                .accessibilityLabel("Playhead")
                .accessibilityValue("\(PackSurfaceFormat.mmss(position)) of \(PackSurfaceFormat.mmss(scale.duration))")
                .accessibilityAdjustableAction { direction in
                    if direction == .increment {
                        onAdjust(position + Self.accessibilityStep)
                    } else if direction == .decrement {
                        onAdjust(position - Self.accessibilityStep)
                    }
                }
        } else {
            ruler
                .accessibilityLabel("Song length")
                .accessibilityValue(PackSurfaceFormat.mmss(scale.duration))
        }
    }

    private var ruler: some View {
        let ticks = scale.majorTicks(minimumSpacing: AppTheme.Timeline.rulerMajorTickTargetPixels)
        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                for tick in ticks {
                    let x = scale.contentX(atTime: tick)
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: size.height - AppTheme.Spacing.sm))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(path, with: .color(AppTheme.Text.mutedColor), lineWidth: AppTheme.BorderWidth.thin)
                }
            }
            ForEach(ticks, id: \.self) { tick in
                Text(PackSurfaceFormat.mmss(tick))
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .monospacedDigit()
                    .fixedSize()
                    // The label at the end stays inside the ruler.
                    .alignmentGuide(.leading) { label in
                        -min(scale.contentX(atTime: tick) + CGFloat(AppTheme.Timeline.rulerLabelLeadingInset),
                             max(0, scale.contentWidth - label.width))
                    }
            }
        }
        .frame(width: scale.contentWidth, height: height, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
    }
}

/// The playhead line through every lane, with its handle in the time ruler.
struct AnalysisPlayheadOverlay: View {
    let x: CGFloat
    let rulerHeight: CGFloat

    var body: some View {
        Canvas { context, size in
            let path = CGMutablePath()
            Playhead.appendPath(path, x: x, top: rulerHeight, bottom: size.height, triangle: true)
            let color = Color(nsColor: AppTheme.Timeline.playhead)
            context.fill(Path(path), with: .color(color))
            context.stroke(Path(path), with: .color(color), lineWidth: AppTheme.BorderWidth.thin)
        }
        .allowsHitTesting(false)
    }
}
