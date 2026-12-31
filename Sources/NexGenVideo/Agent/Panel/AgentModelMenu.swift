import SwiftUI

/// The model choice beside the chat input.
struct AgentModelMenu<Items: View>: View {
    let title: String
    let isEnabled: Bool
    let help: String
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            ActionMenuLabel(title: title)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.capsule(.secondary, size: .small))
        .disabled(!isEnabled)
        .help(help)
    }
}
