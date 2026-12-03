import SwiftUI

struct ShortcutsPane: View {
    private static let allShortcuts: [ShortcutGroup] = [
        ShortcutGroup(title: "Playback", shortcuts: [
            ("Space", "Play / Pause"),
            ("←", "Step Backward"),
            ("→", "Step Forward"),
            ("Shift + ←", "Skip Backward"),
            ("Shift + →", "Skip Forward"),
        ]),
        ShortcutGroup(title: "Tools", shortcuts: [
            ("V", "Selection Tool"),
            ("C", "Razor Tool"),
            ("T", "Slip Tool"),
        ]),
        ShortcutGroup(title: "Editing", shortcuts: [
            ("Cmd + K", "Split at Playhead"),
            ("[ or Q", "Trim Start to Playhead"),
            ("] or W", "Trim End to Playhead"),
            ("Backspace", "Delete"),
            ("Shift + Backspace", "Ripple Delete"),
            ("Shift + Drag Edge", "Ripple Trim"),
            ("Shift + Opt + Drag Edge", "Ripple Trim Unlinked"),
            ("Opt + Slip Drag", "Slip Unlinked"),
            ("Opt + Drag", "Duplicate Clip"),
        ]),
        ShortcutGroup(title: "Timeline", shortcuts: [
            ("Shift + Drag Ruler", "Select Range"),
            ("Drag Range Edge", "Adjust Range"),
            ("I", "Mark Range Start"),
            ("O", "Mark Range End"),
            ("Opt + Scroll", "Zoom to Cursor"),
            ("Pinch", "Zoom to Cursor"),
            ("Cmd + Scroll", "Scroll Horizontally"),
        ]),
        ShortcutGroup(title: "File", shortcuts: [
            ("Cmd + N", "New"),
            ("Cmd + O", "Open"),
            ("Cmd + S", "Save"),
            ("Cmd + Shift + S", "Save As"),
            ("Cmd + I", "Import Media"),
            ("Cmd + E", "Export"),
        ]),
        ShortcutGroup(title: "Edit", shortcuts: [
            ("Cmd + Z", "Undo"),
            ("Cmd + Shift + Z", "Redo"),
            ("Cmd + X", "Cut"),
            ("Cmd + C", "Copy"),
            ("Cmd + V", "Paste"),
            ("Cmd + A", "Select All"),
        ]),
        ShortcutGroup(title: "View", shortcuts: [
            ("Cmd + F", "Full Screen"),
            ("`", "Maximize Focused Panel"),
            ("Cmd + Scroll", "Zoom Preview to Cursor"),
            ("Esc", "Deselect & Reset Tool"),
        ]),
        ShortcutGroup(title: "Agent", shortcuts: [
            ("Cmd + Shift + N", "New Conversation"),
            ("Cmd + Shift + H", "Conversation History"),
            ("Cmd + Shift + [", "Previous Conversation"),
            ("Cmd + Shift + ]", "Next Conversation"),
            ("Cmd + Shift + W", "Close Conversation"),
        ]),
    ]

    private static let leftColumn = Array(allShortcuts.prefix(4))
    private static let rightColumn = Array(allShortcuts.dropFirst(4))

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.xlXxl) {
            shortcutColumn(groups: Self.leftColumn)
            shortcutColumn(groups: Self.rightColumn)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func shortcutColumn(groups: [ShortcutGroup]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                    Text(group.title)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .textCase(.uppercase)
                        .tracking(AppTheme.Tracking.subtle)

                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        ForEach(group.shortcuts, id: \.0) { shortcut, description in
                            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                                Text(shortcut)
                                    .interfaceFont(size: AppTheme.Typography.ui, design: .monospaced)
                                    .foregroundStyle(AppTheme.Text.primaryColor)
                                    .fontWeight(AppTheme.FontWeight.semibold)
                                    .frame(
                                        width: AppTheme.ComponentSize.shortcutKeyColumnWidth,
                                        alignment: .leading
                                    )

                                Text(description)
                                    .interfaceFont(size: AppTheme.Typography.ui)
                                    .foregroundStyle(AppTheme.Text.secondaryColor)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .reviewAcceptanceProbe("help.shortcut." + description, text: shortcut + " " + description)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShortcutGroup {
    let title: String
    let shortcuts: [(String, String)]
}

#Preview {
    ShortcutsPane()
        .frame(width: AppTheme.ComponentSize.shortcutsWindow.width, height: AppTheme.ComponentSize.shortcutsWindow.height)
        .background(AppTheme.Background.surfaceColor)
}
