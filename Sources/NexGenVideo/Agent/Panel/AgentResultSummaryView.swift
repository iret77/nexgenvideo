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

extension AgentResultSummary.Fact {
    var displayValue: String {
        if kind == .file, value.contains("/") {
            let name = URL(fileURLWithPath: value).deletingPathExtension().lastPathComponent
            if name.range(of: #"^v[0-9]+$"#, options: .regularExpression) != nil { return name }
            return DecisionHistoryProjection.words(name)
        }
        return DecisionHistoryProjection.words(value)
    }
    var displayLabel: String { DecisionHistoryProjection.words(label) }
    var displayNote: String? { note.map(DecisionHistoryProjection.words) }
}

/// One checked result row: kind icon, label, value (with optional note) and state glyph; stacked when narrow.
struct AgentResultFactRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let fact: AgentResultSummary.Fact
    let stacked: Bool
    let probe: String
    @State private var measuredWidth: CGFloat?

    private var usesStackedLayout: Bool {
        stacked || measuredWidth.map { Self.stacks(width: $0, scale: interfaceScale) } == true
    }

    /// Side by side needs icon, label, the narrowest value column and the glyph.
    static func stacks(width: CGFloat, scale: CGFloat) -> Bool {
        let fixed = AppTheme.ActivityPanel.factIconWidth + AppTheme.ActivityPanel.factLabelWidth
            + AppTheme.ActivityPanel.factValueMinWidth + AppTheme.ActivityPanel.factStateWidth
        return width < fixed * scale + 3 * AppTheme.Spacing.smMd
    }

    /// A value without spaces (a file name, a key) keeps one line and truncates in the middle.
    static func keepsValueOnOneLine(_ value: String) -> Bool {
        !value.contains { $0.isWhitespace }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
            Image(systemName: fact.kind.systemImage)
                .interfaceFont(size: AppTheme.FontSize.sm)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ActivityPanel.factIconWidth * interfaceScale)
                .accessibilityHidden(true)
            if usesStackedLayout {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    label
                    valueColumn
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                label
                    .frame(width: AppTheme.ActivityPanel.factLabelWidth * interfaceScale, alignment: .leading)
                valueColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            glyph
        }
        .interfaceFont(size: AppTheme.FontSize.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidth = $0 }
        .help([fact.label, fact.value, fact.note].compactMap { $0 }.joined(separator: " · "))
        .reviewAcceptanceProbe(probe, text: fact.displayLabel)
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        Text(fact.displayLabel)
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(fact.label)
            .reviewAcceptanceProbe("\(probe).label", text: fact.displayLabel)
    }

    private var valueColumn: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            value
                .reviewAcceptanceProbe("\(probe).value", text: fact.displayValue)
            if let note = fact.displayNote {
                Text(note)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("\(probe).note", text: note)
            }
        }
    }

    private var glyph: some View {
        Group {
            if let glyph = fact.state.glyph {
                Image(systemName: glyph.symbol)
                    .interfaceFont(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(glyph.color)
                    .accessibilityLabel(glyph.label)
            } else {
                // A hidden symbol keeps the row's text baseline and size; a bare color has neither.
                Image(systemName: "checkmark")
                    .interfaceFont(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.semibold)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
        .frame(width: AppTheme.ActivityPanel.factStateWidth * interfaceScale)
    }

    @ViewBuilder private var value: some View {
        if fact.kind == .file {
            Text(fact.displayValue)
                .interfaceFont(size: AppTheme.FontSize.sm)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, AppTheme.Spacing.xxs)
                .background(RoundedRectangle(cornerRadius: AppTheme.Radius.xsSm, style: .continuous)
                    .fill(AppTheme.Text.primaryColor.opacity(AppTheme.ActivityPanel.factValueFill)))
                .help(fact.value)
        } else {
            Text(fact.displayValue)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(Self.keepsValueOnOneLine(fact.displayValue) ? 1 : nil)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(fact.value)
        }
    }
}

/// A result summary as it appears in a transcript: outcome badge, title and fact rows.
struct AgentResultSummaryView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let summary: AgentResultSummary
    @State private var width: CGFloat?
    var probePrefix = "agent.summary.fact"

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
            ForEach(Array(summary.facts.enumerated()), id: \.offset) { index, fact in
                AgentResultFactRow(fact: fact,
                    stacked: width.map { AgentResultFactRow.stacks(width: $0, scale: interfaceScale) } ?? false,
                    probe: "\(probePrefix).\(index)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
