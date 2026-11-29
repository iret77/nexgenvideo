import SwiftUI

// Free text in the context's bordered field style, labelled after typing; the probe binds the field itself.
struct LabeledTextField: View {
    private let title: String
    private let prompt: String
    @Binding private var text: String
    private let probe: String?
    private let focus: FocusState<Bool>.Binding?
    @Environment(\.isEnabled) private var isEnabled

    init(title: String, prompt: String, text: Binding<String>, probe: String? = nil, focus: FocusState<Bool>.Binding? = nil) {
        self.title = title
        self.prompt = prompt
        _text = text
        self.probe = probe
        self.focus = focus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(isEnabled ? AppTheme.Text.secondaryColor : AppTheme.Text.disabledControlColor)
                .opacity(isEnabled ? AppTheme.Opacity.opaque : AppTheme.Opacity.disabledControl)
                .accessibilityHidden(true)
            field
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var field: some View {
        let input = TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
            .interfaceFont(size: AppTheme.Typography.ui)
        let focused = Group { if let focus { input.focused(focus) } else { input } }
        if let probe { focused.reviewAcceptanceProbe(probe, text: text) } else { focused }
    }
}
