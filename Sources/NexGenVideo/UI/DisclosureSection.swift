import SwiftUI

// The app's only disclosure control. The toggle is an ordinary button, so pointer, keyboard, VoiceOver and acceptance input share one path.
struct DisclosureSection<Label: View, Content: View>: View {
    private let probe: String?
    private let isExpanded: Binding<Bool>?
    private let content: Content
    private let accessibilityTitle: Text?
    private let label: () -> Label
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var ownExpanded = false

    init(probe: String? = nil, isExpanded: Binding<Bool>? = nil, accessibilityTitle: Text? = nil, @ViewBuilder content: () -> Content,
         @ViewBuilder label: @escaping () -> Label) {
        self.probe = probe
        self.isExpanded = isExpanded
        // Built with the owner, not on opening: state its owner reads only in here would otherwise keep the value from before it loaded.
        // List rows are still built on opening; state read only in a row needs a read outside it as well.
        self.content = content()
        self.accessibilityTitle = accessibilityTitle
        self.label = label
    }

    var body: some View {
        let expanded = isExpanded ?? $ownExpanded
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            if let probe {
                toggle(expanded).reviewAcceptanceProbe(probe, text: expanded.wrappedValue ? "expanded" : "collapsed")
            } else {
                toggle(expanded)
            }
            if expanded.wrappedValue {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) { content }
                    .padding(.leading, AppTheme.IconSize.xxs * interfaceScale + AppTheme.Spacing.xs)
                    .padding(.top, Content.self == EmptyView.self ? AppTheme.Spacing.none : AppTheme.Spacing.smMd)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggle(_ expanded: Binding<Bool>) -> some View {
        Button { expanded.wrappedValue.toggle() } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "chevron.right")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                    .animation(.easeInOut(duration: AppTheme.Anim.selection), value: expanded.wrappedValue)
                    .frame(width: AppTheme.IconSize.xxs * interfaceScale)
                    .accessibilityHidden(true)
                label()
            }
        }
        .buttonStyle(DisclosureSectionButtonStyle())
        .accessibilityLabel(accessibilityTitle ?? Text(""), isEnabled: accessibilityTitle != nil)
        .accessibilityValue(expanded.wrappedValue ? Text("Expanded") : Text("Collapsed"))
        .accessibilityHint(Text("Shows or hides the section"))
    }
}

extension DisclosureSection where Label == Text {
    init(_ title: LocalizedStringKey, probe: String? = nil, isExpanded: Binding<Bool>? = nil,
         @ViewBuilder content: () -> Content) {
        let caption = Text(title)
        self.init(probe: probe, isExpanded: isExpanded, accessibilityTitle: caption, content: content) { caption }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, probe: String? = nil, isExpanded: Binding<Bool>? = nil,
                            @ViewBuilder content: () -> Content) {
        let caption = Text(title)
        self.init(probe: probe, isExpanded: isExpanded, accessibilityTitle: caption, content: content) { caption }
    }
}

private struct DisclosureSectionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? AppTheme.Text.primaryColor : AppTheme.Text.disabledControlColor)
                .opacity(isEnabled ? (configuration.isPressed ? AppTheme.Opacity.strong : AppTheme.Opacity.opaque)
                    : AppTheme.Opacity.disabledControl)
                .contentShape(Rectangle())
                .modifier(ControlKeyboardFocusRing(radius: AppTheme.Radius.xs))
        }
    }
}
