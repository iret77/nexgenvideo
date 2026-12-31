import AppKit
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
        case .needsReview: .init(symbol: "exclamationmark", color: AppTheme.Text.secondaryColor, label: String(localized: "Needs review"))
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
        // A finding that degrades the video is a problem: red glyph, its note states the consequence (#1344).
        case .attention: .init(symbol: "exclamationmark.triangle.fill", color: AppTheme.Status.errorColor,
            label: String(localized: "Needs attention"))
        case .missing: .init(symbol: "minus.circle", color: AppTheme.Text.mutedColor, label: String(localized: "Missing"))
        case .failed: .init(symbol: "xmark.octagon", color: AppTheme.Status.errorColor, label: String(localized: "Failed"))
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
    /// Fact text is shown exactly as written; a name such as "Take_60_s.wav" must stay recognizable.
    var displayValue: String { value }
    var displayLabel: String { label }
    var displayNote: String? { note }
}

/// Columns shared by the fact rows of one card: the state glyph, then a label column as wide as its longest label.
struct AgentResultFactColumns: Equatable {
    let labelWidth: CGFloat
    let showsState: Bool
    let scale: CGFloat

    init(facts: [AgentResultSummary.Fact], scale: CGFloat) {
        let font = NSFont.systemFont(ofSize: AppTheme.FontSize.sm * scale)
        labelWidth = facts.map { ceil(($0.displayLabel as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        showsState = facts.contains { $0.state.glyph != nil }
        self.scale = scale
    }

    /// Side by side needs the glyph, the whole label and the narrowest value column.
    func stacks(width: CGFloat) -> Bool {
        let state = showsState ? AppTheme.ActivityPanel.factStateWidth * scale + AppTheme.Spacing.smMd : 0
        return width < state + labelWidth + AppTheme.Spacing.smMd + AppTheme.ActivityPanel.factValueMinWidth * scale
    }
}

/// One checked result row: state glyph, label and value (with optional note); stacked when narrow.
/// A fact without a value, such as a direction the user wrote, is its label alone and leaves no empty line.
struct AgentResultFactRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let fact: AgentResultSummary.Fact
    let columns: AgentResultFactColumns
    let stacked: Bool
    let probe: String
    /// The note as recorded when the row words it differently.
    var recordedNote: String? = nil
    @State private var measuredWidth: CGFloat?

    private var usesStackedLayout: Bool {
        stacked || measuredWidth.map { columns.stacks(width: $0) } == true
    }

    /// A file name, spaces included, or a value without spaces keeps one line and truncates in the middle.
    static func keepsValueOnOneLine(_ value: String) -> Bool {
        DecisionText.isFileName(value) || !value.contains { $0.isWhitespace }
    }

    static func help(_ fact: AgentResultSummary.Fact, recordedNote: String?) -> String {
        [fact.label, fact.value, recordedNote ?? fact.note ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
            if columns.showsState { glyph }
            if usesStackedLayout {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    label
                    if hasValueColumn { valueColumn }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                label
                    .frame(width: columns.labelWidth, alignment: .leading)
                valueColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .interfaceFont(size: AppTheme.FontSize.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measuredWidth = $0 }
        .help(Self.help(fact, recordedNote: recordedNote))
        .reviewAcceptanceProbe(probe, text: fact.displayLabel)
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        Text(fact.displayLabel)
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .lineLimit(usesStackedLayout ? 3 : 1)
            .fixedSize(horizontal: !usesStackedLayout, vertical: true)
            .help(fact.label)
            .reviewAcceptanceProbe("\(probe).label", text: fact.displayLabel)
    }

    private var hasValueColumn: Bool { !fact.displayValue.isEmpty || fact.displayNote != nil }

    private var valueColumn: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            if !fact.displayValue.isEmpty {
                value
                    .reviewAcceptanceProbe("\(probe).value", text: fact.displayValue)
            }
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
        .reviewAcceptanceProbe("\(probe).state", text: fact.state.glyph?.label)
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

/// The hairline that separates the rows of an activity card.
struct AgentCardHairline: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(AppTheme.Border.subtleColor)
            // SwiftUI snaps both edges of a frame to the pixel grid, so on a 1x display a line thinner than one pixel
            // collapses to zero height wherever it starts past the middle of a pixel.
            .frame(height: max(AppTheme.BorderWidth.hairline, 1 / displayScale))
            .accessibilityHidden(true)
    }
}

/// The fact rows of one card on shared columns, separated by hairlines.
struct AgentResultFactList: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let facts: [AgentResultSummary.Fact]
    let width: CGFloat?
    let probePrefix: String

    var body: some View {
        let columns = AgentResultFactColumns(facts: facts, scale: interfaceScale)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 {
                    AgentCardHairline().reviewAcceptanceProbe("\(probePrefix).\(index).separator")
                }
                AgentResultFactRow(fact: fact, columns: columns,
                    stacked: width.map { columns.stacks(width: $0) } ?? true,
                    probe: "\(probePrefix).\(index)")
            }
        }
    }
}

/// A result summary as it appears in a transcript: outcome badge, title and fact rows.
struct AgentResultSummaryView: View {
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
            AgentResultFactList(facts: summary.facts, width: width, probePrefix: probePrefix)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
