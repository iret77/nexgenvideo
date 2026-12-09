import SwiftUI

struct AgentResultGlyph: Equatable {
    let symbol: String
    let color: Color
    let label: String
}

extension AgentResultSummary.Outcome {
    var glyph: AgentResultGlyph {
        switch self {
        case .done: .init(symbol: "checkmark", color: AppTheme.Status.successColor, label: String(localized: "Done"))
        case .needsReview: .init(symbol: "exclamationmark", color: AppTheme.Status.warningColor, label: String(localized: "Needs review"))
        case .blocked: .init(symbol: "xmark", color: AppTheme.Status.errorColor, label: String(localized: "Blocked"))
        }
    }
}

extension AgentResultSummary.FactState {
    /// Informational facts carry no state glyph; the value alone says it.
    var glyph: AgentResultGlyph? {
        switch self {
        case .ok: .init(symbol: "checkmark", color: AppTheme.Status.successColor, label: String(localized: "Done"))
        case .info: nil
        case .attention: .init(symbol: "exclamationmark.triangle.fill", color: AppTheme.Status.warningColor,
            label: String(localized: "Needs attention"))
        case .missing: .init(symbol: "minus.circle", color: AppTheme.Text.mutedColor, label: String(localized: "Missing"))
        case .failed: .init(symbol: "xmark.octagon", color: AppTheme.Status.errorColor, label: String(localized: "Failed"))
        }
    }
}

extension AgentResultSummary.FactKind {
    var systemImage: String {
        switch self {
        case .track: "music.note"
        case .lyrics: "text.quote"
        case .title: "textformat"
        case .file: "doc"
        case .duration: "clock"
        case .tempo: "metronome"
        case .key: "pianokeys"
        case .structure: "rectangle.split.3x1"
        case .format: "aspectratio"
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .character: "person"
        case .location: "mappin.and.ellipse"
        case .style: "paintpalette"
        case .shot: "camera"
        case .cost: "banknote"
        case .count: "number"
        case .note: "info.circle"
        }
    }
}

/// Round outcome badge of a result: a tinted circle with the outcome glyph.
struct AgentResultOutcomeBadge: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let glyph: AgentResultGlyph

    var body: some View {
        Image(systemName: glyph.symbol)
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.bold)
            .foregroundStyle(glyph.color)
            .frame(width: AppTheme.ActivityPanel.outcomeBadgeSize * interfaceScale,
                   height: AppTheme.ActivityPanel.outcomeBadgeSize * interfaceScale)
            .background(Circle().fill(glyph.color.opacity(AppTheme.ActivityPanel.outcomeTintOpacity)))
            .accessibilityElement()
            .accessibilityLabel(glyph.label)
    }
}

/// One checked result row: kind icon, label, value (with optional note) and state glyph.
struct AgentResultFactRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let fact: AgentResultSummary.Fact

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
            Image(systemName: fact.kind.systemImage)
                .interfaceFont(size: AppTheme.FontSize.sm)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ActivityPanel.factIconWidth * interfaceScale)
                .accessibilityHidden(true)
            Text(fact.label)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: AppTheme.ActivityPanel.factLabelWidth * interfaceScale, alignment: .leading)
                .help(fact.label)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                value
                if let note = fact.note {
                    Text(note)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let glyph = fact.state.glyph {
                    Image(systemName: glyph.symbol)
                        .interfaceFont(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(glyph.color)
                        .accessibilityLabel(glyph.label)
                } else {
                    AppTheme.Background.clearColor.accessibilityHidden(true)
                }
            }
            .frame(width: AppTheme.ActivityPanel.factStateWidth * interfaceScale)
        }
        .interfaceFont(size: AppTheme.FontSize.sm)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var value: some View {
        if fact.kind == .file {
            Text(fact.value)
                .interfaceFont(size: AppTheme.FontSize.sm, design: .monospaced)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, AppTheme.Spacing.xxs)
                .background(RoundedRectangle(cornerRadius: AppTheme.Radius.xsSm, style: .continuous)
                    .fill(AppTheme.Text.primaryColor.opacity(AppTheme.ActivityPanel.factValueFill)))
                .help(fact.value)
        } else {
            Text(fact.value)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// A result summary as it appears in a transcript: outcome badge, title and fact rows.
struct AgentResultSummaryView: View {
    let summary: AgentResultSummary

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            HStack(spacing: AppTheme.Spacing.smMd) {
                AgentResultOutcomeBadge(glyph: summary.outcome.glyph)
                Text(summary.title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(summary.facts.enumerated()), id: \.offset) { _, fact in
                AgentResultFactRow(fact: fact)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
