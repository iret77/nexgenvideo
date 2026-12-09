import SwiftUI

/// An icon and a value in a capsule, e.g. a duration or a phase state. A tint colors the chip for a state.
struct ValueChip<Icon: View>: View {
    let value: String
    /// What the value is, read by VoiceOver before it, e.g. "Duration".
    var label: String?
    var tint: Color?
    let icon: Icon

    init(_ value: String, label: String? = nil, tint: Color? = nil, @ViewBuilder icon: () -> Icon) {
        self.value = value
        self.label = label
        self.tint = tint
        self.icon = icon()
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            icon.accessibilityHidden(true)
            Text(value)
                .lineLimit(1)
        }
        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
        .foregroundStyle(tint ?? AppTheme.Text.secondaryColor)
        .padding(.horizontal, AppTheme.Spacing.smMd)
        .padding(.vertical, AppTheme.Spacing.xs)
        .background(Capsule().fill(tint.map { $0.opacity(AppTheme.Opacity.muted) } ?? AppTheme.Background.prominentColor))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label.map { "\($0), \(value)" } ?? value)
    }
}

extension ValueChip where Icon == Image {
    init(_ value: String, systemImage: String, label: String? = nil, tint: Color? = nil) {
        self.init(value, label: label, tint: tint) { Image(systemName: systemImage) }
    }
}
