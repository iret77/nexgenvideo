import SwiftUI

/// Primary round play/pause control for a surface that owns its own playback, such as the Audio Analysis.
/// The label is an SF Symbol; callers set the accessibility label because the symbol alone is not read.
struct TransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.projectPalette) private var palette
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.interfaceScale) private var interfaceScale

        private var diameter: CGFloat { AppTheme.Control.regularHeight * interfaceScale }

        var body: some View {
            configuration.label
                .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                .frame(width: diameter, height: diameter)
                .animation(reduceMotion || !isEnabled ? nil : .easeOut(duration: AppTheme.Anim.hover)) { chrome in
                    chrome
                        .foregroundStyle(isEnabled ? palette.onAccent : AppTheme.Text.disabledControlColor)
                        .background(Circle().fill(isEnabled ? palette.accent : AppTheme.Background.raisedColor))
                        .overlay(
                            Circle().fill(AppTheme.Text.primaryColor.opacity(
                                hovered && isEnabled ? AppTheme.Opacity.faint : AppTheme.Opacity.transparent
                            ))
                        )
                        .opacity(isEnabled ? AppTheme.Opacity.opaque : AppTheme.Opacity.disabledControl)
                }
                .modifier(ControlKeyboardFocusRing(radius: diameter / 2))
                .opacity(isEnabled && configuration.isPressed ? AppTheme.Opacity.strong : AppTheme.Opacity.opaque)
                .contentShape(Circle())
                .onHover { hovered = isEnabled && $0 }
        }
    }
}

extension ButtonStyle where Self == TransportButtonStyle {
    static var transport: TransportButtonStyle { .init() }
}
