import AppKit
import SwiftUI

/// The document window's fixed chrome: panel visibility, project identity, workspaces, and format.
struct TitleBarView: View {
    @Environment(EditorViewModel.self) private var editor
    @Bindable private var packUpdates = PluginUpdateCenter.shared

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.sm) {
                panelButton(
                    systemName: "sidebar.left",
                    label: "Sidebar",
                    isVisible: editor.isSidebarPresented
                ) {
                    editor.toggleSidebarPresentation()
                }
                projectName
            }
            .padding(.leading, AppTheme.Layout.trafficLightInset)
            .frame(minWidth: AppTheme.Spacing.none, maxWidth: .infinity, alignment: .leading)
            .clipped()

            focusToggle
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

            HStack(spacing: AppTheme.Spacing.sm) {
                formatStatus
                if !WorkspaceUIAcceptance.isRequested && !ChatHangReplay.isRequested {
                    UpdateBadgeView()
                }
                panelButton(
                    systemName: "sidebar.right",
                    label: "Inspector",
                    isVisible: editor.isInspectorPresented
                ) {
                    editor.toggleInspectorPresentation()
                }
            }
            .frame(minWidth: AppTheme.Spacing.none, maxWidth: .infinity, alignment: .trailing)
            .clipped()
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity)
        .frame(minHeight: AppTheme.Layout.titleBarChromeHeight)
        .background(
            ZStack {
                Rectangle().fill(AppTheme.Background.raisedColor)
                if let accent = editor.activePackAccentColor {
                    Rectangle().fill(accent.opacity(AppTheme.Opacity.subtle))
                }
                TitleBarDragArea()
            }
        )
        .reviewAcceptanceProbe("editor.titlebar")
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.Border.primaryColor)
                .frame(height: AppTheme.BorderWidth.hairline)
        }
        .task(id: editor.projectURL) { await editor.refreshEngineState() }
    }

    private var projectName: some View {
        Text(editor.projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled")
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .lineLimit(1)
            .truncationMode(.middle)
            .reviewAcceptanceProbe("editor.titlebar.name")
            .frame(maxWidth: AppTheme.Layout.titleBarProjectNameMaxWidth, alignment: .leading)
            // A drag on the name moves the window like the empty bar around it.
            .allowsHitTesting(false)
            .accessibilityLabel("Project \(editor.projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled")")
    }

    // MARK: - Focus toggle (centered — the window-level mode switch)

    private var focusToggle: some View {
        HStack(spacing: AppTheme.Spacing.xxs) {
            ForEach(EditorViewModel.WorkspaceFocus.allCases, id: \.self) { focus in
                let selected = editor.workspaceFocus == focus
                Button {
                    withAnimation(.easeInOut(duration: AppTheme.Anim.transition)) {
                        editor.setWorkspaceFocus(focus)
                    }
                } label: {
                    Text(focus.label)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: selected ? .semibold : .regular)
                        .foregroundStyle(selected ? editor.projectPalette.onAccent : AppTheme.Text.tertiaryColor)
                        .padding(.horizontal, AppTheme.Spacing.md)
                        .padding(.vertical, AppTheme.Spacing.xxs)
                        .background {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                                .fill(selected ? editor.projectPalette.accent : AppTheme.Background.clearColor)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xs))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(focus.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .background {
                    if WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested {
                        AppRelaunchClickProbe(
                            identifier: "editor.workspace.\(focus.rawValue)",
                            acceptanceState: selected
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.xxs)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm).fill(AppTheme.Background.baseColor)
                TitleBarDragArea()
            }
        }
    }

    private var activeProjectBinding: ProjectPackBinding? {
        guard case .bound(let binding) = ProjectPluginSettings.bindingResolution(
            projectURL: editor.workingRoot
        ) else { return nil }
        return binding
    }
    private var activePackAttention: PluginUpdateCenter.Attention? {
        packUpdates.attention(for: activeProjectBinding)
    }

    private var formatStatus: some View {
        let active = editor.activePluginName != nil
        return HStack(spacing: AppTheme.Spacing.xs) {
            Text("Format")
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .fixedSize()
            Text(activePluginLabel)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(active ? editor.projectPalette.accent : AppTheme.Text.secondaryColor)
                .lineLimit(1)
            if let attention = activePackAttention {
                Image(systemName: attention == .restartRequired
                      ? "exclamationmark.circle.fill"
                      : "arrow.clockwise.circle")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(attention == .restartRequired
                                     ? AppTheme.Status.warningColor
                                     : editor.projectPalette.accent)
            }
        }
        .reviewAcceptanceProbe("editor.titlebar.format")
        .frame(maxWidth: AppTheme.Layout.titleBarFormatStatusMaxWidth, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Format \(activePluginLabel)")
        .accessibilityHint("Project format. Change it in Production project settings.")
        .overlay {
            TitleBarDragArea(help: String(localized: "Project format. Change it in Production project settings."))
                .accessibilityHidden(true)
        }
    }

    private var activePluginLabel: String {
        guard let active = editor.activePluginName else { return "Generic" }
        return InstalledPack.named(active)?.displayName ?? active
    }

    private func panelButton(
        systemName: String,
        label: String,
        isVisible: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(isVisible ? editor.projectPalette.accent : AppTheme.Text.mutedColor)
                .frame(width: AppTheme.IconSize.lg, height: AppTheme.IconSize.lg)
                .hoverHighlight(cornerRadius: AppTheme.Radius.sm, isActive: isVisible)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isVisible ? "Shown" : "Hidden")
        .accessibilityAddTraits(isVisible ? .isSelected : [])
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(
                    identifier: "editor.panel.\(label.lowercased())",
                    acceptanceState: isVisible
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
        .help("\(isVisible ? "Hide" : "Show") \(label.lowercased())")
    }
}

/// What a double-click on the title bar does, as set in System Settings.
enum TitleBarDoubleClick: Equatable {
    case zoom, minimize, none

    /// The value macOS keeps under `AppleActionOnDoubleClick`; it is missing until the user changes the setting.
    init(setting: String?) {
        switch setting {
        case "Minimize": self = .minimize
        case "None": self = .none
        default: self = .zoom
        }
    }

    static var current: Self { .init(setting: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) }
}

/// Empty title bar space: a drag moves the window and a double-click follows the system setting.
/// AppKit hands the mouse-down straight to the window server, so no SwiftUI gesture arbitration
/// (double-tap versus drag) can delay or swallow the drag. Buttons above it keep their own clicks.
private struct TitleBarDragArea: NSViewRepresentable {
    var help: String?

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) { nsView.toolTip = help }

    private final class DragView: NSView {
        // A drag on an inactive window moves it at once, as on the native title bar.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // This view starts the drag itself; AppKit must not claim the mouse-down first.
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            GenericNLEAcceptance.titleBarMouseDown?(event)
            if event.clickCount == 2 {
                switch TitleBarDoubleClick.current {
                case .zoom: window.zoom(nil)
                case .minimize: window.miniaturize(nil)
                case .none: break
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}
