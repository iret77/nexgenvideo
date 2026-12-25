import SwiftUI

struct ProductionFeedbackBanner: View {
    let toast: MediaPanelToast
    @State private var contentHeight = AppTheme.ComponentSize.previewErrorMaxHeight
    @Environment(EditorViewModel.self) private var editor

    private var message: some View {
        Text(toast.message)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .reviewAcceptanceProbe("production.feedback", text: toast.message)
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            Image(systemName: toast.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(toast.kind == .success ? AppTheme.Status.successColor : AppTheme.Status.warningColor)
                .accessibilityHidden(true)
            ScrollView {
                message.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height.isFinite, height > 0 { contentHeight = height }
                }
            }
            .id(toast.message)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity)
            .frame(height: min(contentHeight, AppTheme.ComponentSize.previewErrorMaxHeight), alignment: .topLeading)
            .clipped()
            .reviewAcceptanceProbe("production.feedback.viewport")
            Button("Dismiss") { editor.dismissMediaPanelToast() }
                .buttonStyle(InlineActionButtonStyle())
                .accessibilityLabel("Dismiss production message")
                .reviewAcceptanceProbe("production.feedback.dismiss")
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .foregroundStyle(AppTheme.Text.primaryColor)
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Background.raisedColor)
        .accessibilityElement(children: .contain)
    }
}

/// Names what was not generated; it stays until Show or Dismiss.
struct GenerationFailureBanner: View {
    let report: GenerationFailureReport
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Image(systemName: StoryboardBoardPresentation.unavailableSymbol)
                .foregroundStyle(report.hasLoss ? AppTheme.Status.errorColor : AppTheme.Text.secondaryColor)
                .accessibilityHidden(true)
            Text(report.message)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(report.message)
                .reviewAcceptanceProbe("generation.failure", text: report.message)
            Button("Show") { editor.showGenerationFailure() }
                .buttonStyle(InlineActionButtonStyle())
                .accessibilityLabel("Show \(report.items.first?.name ?? "item")")
                .reviewAcceptanceProbe("generation.failure.show")
            Button("Dismiss") { editor.generationFailure = nil }
                .buttonStyle(InlineActionButtonStyle())
                .accessibilityLabel("Dismiss generation message")
                .reviewAcceptanceProbe("generation.failure.dismiss")
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .foregroundStyle(AppTheme.Text.primaryColor)
        .padding(AppTheme.Spacing.md)
        .background(AppTheme.Background.raisedColor)
        .accessibilityElement(children: .contain)
    }
}
