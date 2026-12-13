import SwiftUI

struct AgentDialogTextField: View {
    let placeholder: String
    @Binding var text: String
    var lines: ClosedRange<Int> = 1...3
    var accessibilityTitle: String?
    var acceptanceIdentifier: String?

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(lines)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .accessibilityLabel(accessibilityTitle ?? placeholder)
            .background {
                if let acceptanceIdentifier {
                    AppTheme.Background.clearColor.reviewAcceptanceProbe(acceptanceIdentifier, text: text)
                }
            }
            .padding(AppTheme.Spacing.sm)
            .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.muted)))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline))
    }
}
