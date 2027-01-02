import SwiftUI

extension AppTheme {
    /// AI activity panel: live task card, result card, earlier rows and tab bar.
    enum ActivityPanel {
        static let cardPadding: CGFloat = Spacing.lg
        static let cardSpacing: CGFloat = Spacing.lg
        static let cardRadius: CGFloat = Radius.mdLg
        static let cardInset: CGFloat = Spacing.mdLg
        static let liveBorderOpacity: Double = Opacity.shadow

        /// The live card's strip of newest images: fixed columns, so a tile keeps its size while the strip fills.
        static let liveThumbnailColumns = 4
        static let liveThumbnailSpacing: CGFloat = Spacing.xs
        static let liveThumbnailAspect: CGFloat = 16.0 / 9.0
        /// An expanded activity log scrolls inside the live card, so Stop and the input stay in view.
        static let liveEventsMaxHeight: CGFloat = ComponentSize.agentDecisionMaxHeight

        static let outcomeBadgeSize: CGFloat = IconSize.md
        static let outcomeTintOpacity: Double = Opacity.selection
        static let factStateWidth: CGFloat = FontSize.lgXl
        /// Narrowest value column beside the label; a narrower card stacks label above value.
        static let factValueMinWidth: CGFloat = 120
        /// Below this content width a card stacks its header and its next phase.
        static let compactContentWidth: CGFloat = 220
        static let factValueFill: Double = Opacity.hint

        static let tabSymbolSize: CGFloat = FontSize.lgXl
        /// One height for every tab symbol, so the labels below share a baseline.
        static let tabSymbolHeight: CGFloat = IconSize.smMd
        static let tabLabelMinimumScale: CGFloat = 0.8
        static let tabSelectedFill: Double = Opacity.faint
    }
}
