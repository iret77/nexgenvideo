import SwiftUI

/// The one canonical horizontal sub-tab bar (text label + active underline, optional raised
/// background). Used by the Inspector's clip/asset tabs, the Media panel, and the Project cockpit —
/// one component, one behavior, rendered wherever sub-tabs are needed (docs/UI_UX_CONCEPT.md §2.1).
/// Second-level navigation: type sits one step below the sidebar's Level-1 tabs, and by default the
/// bar lies flat on the surface — a panel gets exactly one raised band, at its very top.
struct SegmentedTabBar: View {
    @Environment(\.projectPalette) private var palette
    let titles: [String]
    let selected: String?
    var raisedBackground: Bool = false
    // Selected accented titles may supply their own project-scoped color.
    var accentedTitles: Set<String> = []
    /// Titles with an explicit scope marker. Marking is caller-owned and independent of accenting.
    var markedTitles: Set<String> = []
    var accentColor: Color? = nil
    var acceptanceProbePrefix: String? = nil
    let onSelect: (String) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs(fillsScrollViewport: false).fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) {
                // A legacy scroller insets the viewport, so header-height tabs would be shifted and their underline covered.
                tabs(fillsScrollViewport: true).fixedSize(horizontal: true, vertical: false)
            }
            .scrollIndicators(.automatic)
            .scrollIndicatorsFlash(onAppear: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .workspaceHeaderContent()
    }

    private func tabs(fillsScrollViewport: Bool) -> some View {
        HStack(spacing: AppTheme.Spacing.md) {
            ForEach(titles, id: \.self) { title in
                let isActive = selected == title
                let isAccented = accentedTitles.contains(title)
                let foreground = AnyShapeStyle(isActive
                    ? (isAccented ? (accentColor ?? palette.accent) : palette.accent)
                    : AppTheme.Text.tertiaryColor)
                Button {
                    onSelect(title)
                } label: {
                    HStack(spacing: AppTheme.Spacing.xxs) {
                        if markedTitles.contains(title) {
                            Circle()
                                .fill(accentColor ?? AppTheme.Text.tertiaryColor)
                                .frame(
                                    width: AppTheme.ComponentSize.segmentedTabMarkerDiameter,
                                    height: AppTheme.ComponentSize.segmentedTabMarkerDiameter
                                )
                                .accessibilityHidden(true)
                        }
                        Text(title)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: isActive ? .medium : .regular)
                            .foregroundStyle(foreground)
                    }
                    .modifier(SegmentedTabHeight(fillsScrollViewport: fillsScrollViewport))
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(isActive ? foreground : AnyShapeStyle(AppTheme.Background.clearColor))
                            .frame(height: AppTheme.BorderWidth.medium)
                            .padding(.bottom, AppTheme.Spacing.xs)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(markedTitles.contains(title) ? "New content awaiting review" : "")
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .background {
                    if let acceptanceProbePrefix {
                        AppRelaunchClickProbe(
                            identifier: "\(acceptanceProbePrefix).\(title)",
                            acceptanceState: isActive
                        )
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .modifier(SegmentedTabHeight(fillsScrollViewport: fillsScrollViewport))
        .background(raisedBackground ? AppTheme.Background.raisedColor : AppTheme.Background.clearColor)
        .overlay(alignment: .bottom) {
            if raisedBackground {
                Rectangle().fill(AppTheme.Border.primaryColor).frame(height: AppTheme.BorderWidth.thin)
            }
        }
    }
}

private struct SegmentedTabHeight: ViewModifier {
    let fillsScrollViewport: Bool
    @Environment(\.interfaceScale) private var scale

    func body(content: Content) -> some View {
        content
            .frame(height: fillsScrollViewport ? nil : AppTheme.Layout.workspaceHeaderHeight * scale)
            .frame(maxHeight: fillsScrollViewport ? .infinity : nil)
    }
}
