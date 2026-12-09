import SwiftUI

/// A phase's state in its icon slot. Each state differs in shape and color, and VoiceOver reads it.
struct PhaseStatusGlyph: View {
    enum State: Equatable, CaseIterable {
        case notStarted, current, running, done, needsApproval, failed

        var accessibilityLabel: String {
            switch self {
            case .notStarted: String(localized: "Not started")
            case .current: String(localized: "Current step")
            case .running: String(localized: "AI working")
            case .done: String(localized: "Done")
            case .needsApproval: String(localized: "Needs approval")
            case .failed: String(localized: "Needs attention")
            }
        }

        /// The SF Symbol of a state drawn from a symbol; not started and running are drawn shapes.
        var symbol: String? {
            switch self {
            case .notStarted, .running: nil
            case .current: "circle.lefthalf.filled"
            case .done: "checkmark.circle.fill"
            case .needsApproval: "exclamationmark.circle.fill"
            case .failed: "exclamationmark.triangle.fill"
            }
        }

        func tint(accent: Color) -> Color {
            switch self {
            case .notStarted: AppTheme.Text.mutedColor
            case .current, .running: accent
            case .done: AppTheme.Status.successColor
            case .needsApproval: AppTheme.Status.warningColor
            case .failed: AppTheme.Status.errorColor
            }
        }
    }

    let state: State
    /// What VoiceOver reads instead of the state's generic name, e.g. the phase's own status.
    var label: String?
    var diameter: CGFloat = AppTheme.ComponentSize.phaseGlyphDiameter
    @Environment(\.projectPalette) private var palette
    @Environment(\.interfaceScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = diameter * scale
        let tint = state.tint(accent: palette.accent)
        Group {
            if let symbol = state.symbol {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(tint)
            } else if state == .running {
                if reduceMotion {
                    arc(tint: tint, turn: 0)
                } else {
                    SwiftUI.TimelineView(.animation) { context in
                        let period = AppTheme.Anim.spinnerRevolution
                        arc(tint: tint, turn: context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: period) / period)
                    }
                }
            } else {
                Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: AppTheme.BorderWidth.medium,
                                                               dash: AppTheme.Border.shortDash))
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label ?? state.accessibilityLabel)
    }

    private func arc(tint: Color, turn: Double) -> some View {
        let width = AppTheme.BorderWidth.thick
        return ZStack {
            Circle().strokeBorder(tint.opacity(AppTheme.Opacity.dim), lineWidth: width)
            Circle()
                .inset(by: width / 2)
                .trim(from: 0, to: AppTheme.ComponentSize.phaseGlyphArcFraction)
                .stroke(tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
    }
}
