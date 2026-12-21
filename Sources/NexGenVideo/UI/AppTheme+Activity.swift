import SwiftUI

extension AppTheme {
    /// AI activity panel: live phase card, stage stepper, result card and tab bar.
    enum ActivityPanel {
        static let cardPadding: CGFloat = Spacing.lg
        static let cardSpacing: CGFloat = Spacing.lg
        static let cardRadius: CGFloat = Radius.mdLg
        static let cardInset: CGFloat = Spacing.mdLg
        static let liveBorderOpacity: Double = Opacity.shadow
        static let tintOpacity: Double = Opacity.muted

        static let phaseTileSize: CGFloat = 34
        static let phaseTileRadius: CGFloat = Radius.smMd
        static let phaseSymbolSize: CGFloat = FontSize.xl

        static let stageNodeSize: CGFloat = IconSize.sm
        static let stageOpenNodeSize: CGFloat = IconSize.xs
        static let stageCheckSize: CGFloat = FontSize.micro
        static let stageConnectorHeight: CGFloat = BorderWidth.thick
        static let stageOpenOpacity: Double = Opacity.medium
        static let stageTrackOpacity: Double = Opacity.muted
        static let stagePulseDuration: Double = 1.6
        static let stagePulseScale: CGFloat = 1.45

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
        static let tabSelectedFill: Double = Opacity.faint
    }
}
