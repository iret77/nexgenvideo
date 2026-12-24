import SwiftUI

/// The one prompt presentation: verbatim text, three lines until Show all.
struct PromptTextBlock: View {
    nonisolated static let collapsedLineLimit = 3

    let text: String
    /// Probe id of the full text; its toggle is `probe + ".expand"`.
    var probe: String?
    /// Returns the block to collapsed when the shown object changes.
    var subject: String?
    @State private var expanded = false

    nonisolated static func lineLimit(expanded: Bool) -> Int? { expanded ? nil : collapsedLineLimit }
    nonisolated static func toggleTitle(expanded: Bool) -> String { expanded ? "Show less" : "Show all" }
    nonisolated static func toggleProbeText(expanded: Bool) -> String { expanded ? "expanded" : "collapsed" }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(text)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .lineLimit(Self.lineLimit(expanded: expanded))
                .fixedSize(horizontal: false, vertical: true)
                .background { if let probe { ReviewAcceptanceProbe(identifier: probe, state: nil, text: text) } }
            Button(Self.toggleTitle(expanded: expanded)) { expanded.toggle() }
                .buttonStyle(InlineActionButtonStyle())
                .background {
                    if let probe {
                        ReviewAcceptanceProbe(identifier: probe + ".expand", state: nil,
                                              text: Self.toggleProbeText(expanded: expanded))
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: [subject ?? "", text]) { expanded = false }
    }
}
