import SwiftUI

// Free text in the context's bordered field style, labelled after typing; the probe binds the field itself.
struct LabeledTextField: View {
    private let title: String
    private let prompt: String
    @Binding private var text: String
    private let probe: String?
    private let lines: ClosedRange<Int>?
    private let focus: FocusState<Bool>.Binding?

    init(title: String, prompt: String, text: Binding<String>, probe: String? = nil, lines: ClosedRange<Int>? = nil,
         focus: FocusState<Bool>.Binding? = nil) {
        self.title = title
        self.prompt = prompt
        _text = text
        self.probe = probe
        self.lines = lines
        self.focus = focus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            FieldLabel(title: title)
            field
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var field: some View {
        let base = TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
            .interfaceFont(size: AppTheme.Typography.ui)
        let input = Group { if let lines { base.lineLimit(lines) } else { base } }
        let focused = Group { if let focus { input.focused(focus) } else { input } }
        if let probe { focused.reviewAcceptanceProbe(probe, text: text) } else { focused }
    }
}

// One entry per line: Return starts a new line instead of submitting the form.
struct LabeledLineListEditor: View {
    private let title: String
    private let prompt: String
    @Binding private var text: String
    private let probe: String?
    @Environment(\.interfaceScale) private var scale

    init(title: String, prompt: String, text: Binding<String>, probe: String? = nil) {
        self.title = title
        self.prompt = prompt
        _text = text
        self.probe = probe
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            FieldLabel(title: title)
            ZStack(alignment: .topLeading) {
                editor
                if text.isEmpty {
                    Text(prompt)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.top, AppTheme.Spacing.sm)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: AppTheme.Layout.lineListEditorHeight * scale)
            .inspectorControlChrome()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var editor: some View {
        let input = TextEditor(text: $text)
            .interfaceFont(size: AppTheme.Typography.ui)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xs)
            .accessibilityLabel(title)
        if let probe { input.reviewAcceptanceProbe(probe, text: text) } else { input }
    }
}

private struct FieldLabel: View {
    let title: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(title)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(isEnabled ? AppTheme.Text.secondaryColor : AppTheme.Text.disabledControlColor)
            .opacity(isEnabled ? AppTheme.Opacity.opaque : AppTheme.Opacity.disabledControl)
            .accessibilityHidden(true)
    }
}
