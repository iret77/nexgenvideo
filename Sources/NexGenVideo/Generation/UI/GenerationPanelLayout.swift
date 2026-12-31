import SwiftUI

/// Stacks the resize handle, the scrolled content and the actions. The second view gives up height first, so the panel
/// is as high as its content and never higher than its slot.
struct GenerationPanelLayout: SwiftUI.Layout {
    let maxHeight: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = Self.width(proposal.width)
        return CGSize(width: width, height: Self.total(heights(width: width, subviews: subviews), spacing: spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + spacing
        }
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }

    private func heights(width: CGFloat, subviews: LayoutSubviews) -> [CGFloat] {
        Self.heights(ideal: subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height },
                     maxHeight: maxHeight, spacing: spacing)
    }

    static func heights(ideal: [CGFloat], maxHeight: CGFloat, spacing: CGFloat) -> [CGFloat] {
        guard ideal.count > 1 else { return ideal }
        var result = ideal
        result[1] = min(ideal[1], max(0, maxHeight - (total(ideal, spacing: spacing) - ideal[1])))
        return result
    }

    private static func total(_ heights: [CGFloat], spacing: CGFloat) -> CGFloat {
        heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
    }

    private static func width(_ proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite else { return AppTheme.GenerationPanel.fallbackWidth }
        return max(0, proposed)
    }
}
