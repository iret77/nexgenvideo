import SwiftUI

/// A decision at the point of work: an icon, the question, one short line, Details, then the
/// secondary actions and the one primary action on the trailing side.
struct DecisionBar<Line: View, Details: View, Secondary: View, Primary: View>: View {
    let systemImage: String
    var tint: Color
    let title: String
    /// Titles the bar may show next; it keeps the space of the longest so a change never reflows it.
    var reservedTitles: [String] = []
    @ViewBuilder let line: () -> Line
    @ViewBuilder let details: () -> Details
    @ViewBuilder let secondary: () -> Secondary
    @ViewBuilder let primary: () -> Primary
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        DecisionBarLayout(spacing: AppTheme.Spacing.mdLg) {
            HStack(spacing: AppTheme.Spacing.mdLg) {
                badge
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    titleView
                    line()
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                details()
            }
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                Group { secondary() }.buttonStyle(.capsule(.secondary, size: .regular))
                Group { primary() }.buttonStyle(.capsule(.prominent, size: .regular))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var badge: some View {
        let diameter = AppTheme.ComponentSize.decisionBadgeDiameter * scale
        return Image(systemName: systemImage)
            .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(tint)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(tint.opacity(AppTheme.Opacity.muted)))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var titleView: some View {
        if reservedTitles.isEmpty {
            titleText(title)
        } else {
            ZStack(alignment: .topLeading) {
                ForEach(Array(reservedTitles.enumerated()), id: \.offset) { titleText($0.element) }
            }
            .hidden()
            .overlay(alignment: .topLeading) {
                titleText(title).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func titleText(_ value: String) -> some View {
        Text(value)
            .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Details control of a decision: a standard info glyph that opens the explanation.
struct DecisionInfoButton: View {
    let action: () -> Void
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        Button(action: action) {
            Image(systemName: "info.circle")
                .interfaceFont(size: AppTheme.Typography.section)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.Control.iconTarget * scale, height: AppTheme.Control.iconTarget * scale)
                .contentShape(Rectangle())
                .hoverHighlight(cornerRadius: AppTheme.Radius.sm)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Details")
        .help("Details")
    }
}

/// Places the content and the actions in one row while both fit; otherwise the actions move below,
/// on the trailing side. Expects exactly two subviews: the content, then the actions.
struct DecisionBarLayout: SwiftUI.Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let result = arrangement(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    // The default merges alignment guides through the bar's overlays, as in WrapLayout.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? {
        nil
    }

    private func arrangement(width: CGFloat?, subviews: LayoutSubviews) -> (frames: [CGRect], size: CGSize) {
        guard subviews.count == 2 else {
            let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            var y = AppTheme.Spacing.none
            let frames = sizes.map { size in
                defer { y += size.height + spacing }
                return CGRect(origin: CGPoint(x: AppTheme.Spacing.none, y: y), size: size)
            }
            return (frames, CGSize(width: sizes.map(\.width).max() ?? AppTheme.Spacing.none, height: frames.last?.maxY ?? AppTheme.Spacing.none))
        }
        let content = subviews[0], actions = subviews[1]
        let contentIdeal = content.sizeThatFits(.unspecified)
        let actionsIdeal = actions.sizeThatFits(.unspecified)
        let gap = actionsIdeal.width > AppTheme.Spacing.none ? spacing : AppTheme.Spacing.none
        let available = width.flatMap { $0.isFinite ? min($0, AppTheme.Layout.safeDimensionCeiling) : nil }
            ?? contentIdeal.width + gap + actionsIdeal.width
        if contentIdeal.width + gap + actionsIdeal.width <= available {
            let contentWidth = max(AppTheme.Spacing.none, available - actionsIdeal.width - gap)
            let contentSize = content.sizeThatFits(ProposedViewSize(width: contentWidth, height: nil))
            let height = max(contentSize.height, actionsIdeal.height)
            return ([
                CGRect(x: AppTheme.Spacing.none, y: (height - contentSize.height) / 2,
                       width: contentWidth, height: contentSize.height),
                CGRect(x: available - actionsIdeal.width, y: (height - actionsIdeal.height) / 2,
                       width: actionsIdeal.width, height: actionsIdeal.height),
            ], CGSize(width: available, height: height))
        }
        let contentSize = content.sizeThatFits(ProposedViewSize(width: available, height: nil))
        let actionsSize = actions.sizeThatFits(ProposedViewSize(width: available, height: nil))
        let actionsWidth = min(actionsSize.width, available)
        return ([
            CGRect(x: AppTheme.Spacing.none, y: AppTheme.Spacing.none, width: available, height: contentSize.height),
            CGRect(x: available - actionsWidth, y: contentSize.height + gap, width: actionsWidth, height: actionsSize.height),
        ], CGSize(width: available, height: contentSize.height + gap + actionsSize.height))
    }
}
