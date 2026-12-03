import SwiftUI

struct CapsuleButtonStyle: ButtonStyle {
    enum Variant { case secondary, prominent }
    enum Size { case small, regular }

    var variant: Variant = .secondary
    var size: Size = .small
    var fill: AnyShapeStyle?
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, variant: variant, size: size, fill: fill, isSelected: isSelected)
    }

    private struct Chrome: View {
        let configuration: ButtonStyleConfiguration
        let variant: Variant
        let size: Size
        let fill: AnyShapeStyle?
        let isSelected: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.projectPalette) private var palette
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.interfaceScale) private var textScale

        private var fontSize: CGFloat { AppTheme.Typography.action }
        private var hPadding: CGFloat { size == .small ? AppTheme.Spacing.smMd : AppTheme.Spacing.lgXl }
        private var vPadding: CGFloat { size == .small ? AppTheme.Spacing.xs : AppTheme.Spacing.smMd }

        private var foreground: AnyShapeStyle {
            guard isEnabled else { return AnyShapeStyle(AppTheme.Text.disabledControlColor) }
            if configuration.role == .destructive { return AnyShapeStyle(AppTheme.Status.errorColor) }
            return variant == .prominent
                ? AnyShapeStyle(palette.onAccent)
                : AnyShapeStyle(isSelected ? palette.accent : AppTheme.Text.secondaryColor)
        }
        private var background: AnyShapeStyle {
            guard isEnabled else { return AnyShapeStyle(AppTheme.Background.raisedColor) }
            if configuration.role == .destructive { return AnyShapeStyle(AppTheme.Background.prominentColor) }
            return variant == .prominent
                ? (fill ?? AnyShapeStyle(palette.accent))
                : AnyShapeStyle(isSelected ? palette.accent.opacity(AppTheme.Opacity.selection) : AppTheme.Background.prominentColor)
        }

        var body: some View {
            configuration.label
                .interfaceFont(size: fontSize, weight: AppTheme.FontWeight.medium)
                .padding(.horizontal, hPadding)
                .padding(.vertical, AppTheme.Spacing.xs)
                .frame(minHeight: (size == .small ? AppTheme.Control.compactHeight : AppTheme.Control.regularHeight) * textScale)
                // Scoped so a relayout never animates the button's position; disabling is immediate, never a fade from the active look.
                .animation(reduceMotion || !isEnabled ? nil : .easeOut(duration: AppTheme.Anim.hover)) { chrome in
                    chrome
                        .foregroundStyle(foreground)
                        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous).fill(background))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous).fill(
                                AppTheme.Text.primaryColor.opacity(
                                    hovered && isEnabled ? AppTheme.Opacity.faint : AppTheme.Opacity.transparent
                                )
                            )
                        )
                        .opacity(isEnabled ? AppTheme.Opacity.opaque : AppTheme.Opacity.disabledControl)
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .modifier(ControlKeyboardFocusRing(radius: AppTheme.Radius.sm))
                .opacity(isEnabled && configuration.isPressed ? AppTheme.Opacity.strong : AppTheme.Opacity.opaque)
                .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
                .onHover { hovered = isEnabled && $0 }
        }
    }
}

struct ControlKeyboardFocusRing: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(isFocused && isEnabled ? AppTheme.Accent.primary : AppTheme.Background.clearColor,
                    lineWidth: AppTheme.BorderWidth.medium)
                .allowsHitTesting(false)
        }
    }
}

extension ButtonStyle where Self == CapsuleButtonStyle {
    static var capsule: CapsuleButtonStyle { .init() }
    static func capsule(_ variant: CapsuleButtonStyle.Variant = .secondary,
                        size: CapsuleButtonStyle.Size = .small,
                        fill: AnyShapeStyle? = nil,
                        isSelected: Bool = false) -> CapsuleButtonStyle {
        .init(variant: variant, size: size, fill: fill, isSelected: isSelected)
    }
}
