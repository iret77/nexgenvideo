import SwiftUI

struct HomeView: View {
    private let columns = [
        GridItem(
            .adaptive(
                minimum: AppTheme.ComponentSize.projectCardWidth,
                maximum: AppTheme.ComponentSize.projectCardWidth
            ),
            spacing: AppTheme.Spacing.md,
            alignment: .leading
        )
    ]

    @Bindable private var changelog = ChangelogStore.shared
    @Bindable private var packUpdates = PluginUpdateCenter.shared
    @Bindable private var updater = Updater.shared
    @State private var showFormatSheet = false

    private var hasUpdateNotices: Bool {
        packUpdates.attention != nil || updater.updateAvailable
    }

    /// New project → choose a format first, unless no packs are installed (then generic, no needless
    /// one-option sheet).
    private func startNewProject() {
        if InstalledPack.all.isEmpty {
            AppState.shared.createNewProject()
        } else {
            showFormatSheet = true
        }
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.none) {
            HomeSidebar(onNewProject: startNewProject)
                .frame(width: AppTheme.ComponentSize.homeSidebarWidth)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.medium))
        }
        .background(AppTheme.Background.surfaceColor)
        .focusEffectDisabled()
        .sheet(isPresented: $showFormatSheet) {
            NewProjectFormatSheet { format in AppState.shared.createNewProject(format: format) }
        }
        .task { await VisualModelLoader.shared.prepare() }
        .onAppear { changelog.checkForWhatsNew() }
        .overlay(alignment: .bottomTrailing) {
            VersionTag()
                .padding(.trailing, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.smMd)
        }
        .overlay {
            if let entry = changelog.pending {
                UpdateOverlay(entry: entry, changelogURL: changelog.changelogURL) {
                    // A disappearing full-window transition can keep intercepting Home input.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { changelog.dismiss() }
                }
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            header
            if hasUpdateNotices {
                HomeUpdateNotices(
                    packAttention: packUpdates.attention,
                    appUpdateAvailable: updater.updateAvailable,
                    appUpdateVersion: updater.updateVersion
                )
            }
            Text("My Projects")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .padding(.horizontal, AppTheme.Spacing.xlXxl)
                .padding(.bottom, AppTheme.Spacing.sm)
            projectGrid
        }
    }

    private var header: some View {
        WelcomeTitle()
            .padding(.horizontal, AppTheme.Spacing.xlXxl)
            .padding(.top, AppTheme.Spacing.lg)
            .padding(
                .bottom,
                hasUpdateNotices
                    ? AppTheme.Spacing.lgXl
                    : AppTheme.Spacing.xxl
            )
    }

    private var projectGrid: some View {
        let entries = ProjectRegistry.shared.sortedEntries
        return ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.xl) {
                if entries.isEmpty {
                    NewProjectCard(action: startNewProject)
                } else {
                    ForEach(entries) { entry in
                        ProjectCard(
                            entry: entry,
                            onOpen: { AppState.shared.openProject(at: $0) },
                            onRemove: { ProjectRegistry.shared.remove($0) }
                        )
                    }
                }
            }
            .padding(.horizontal, AppTheme.Spacing.xlXxl)
            .padding(.bottom, AppTheme.Spacing.xlXxl)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NewProjectCard: View {
    let action: () -> Void

    @State private var isHovered = false

    private let cardRadius: CGFloat = AppTheme.Radius.mdLg

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            AppTheme.Background.placeholderColor
                .aspectRatio(5.0/4.0, contentMode: .fit)
                .overlay {
                    Image(systemName: "plus")
                        .interfaceFont(size: AppTheme.Typography.display, weight: AppTheme.FontWeight.light)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                }
                .clipped()

            LinearGradient(
                stops: [
                    .init(color: AppTheme.Background.clearColor, location: 0),
                    .init(color: AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.scrim), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: AppTheme.ComponentSize.homeCardOverlayHeight)
            .allowsHitTesting(false)

            Text("Untitled")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.regular)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.bottom, AppTheme.Spacing.smMd)
        }
        .contentShape(Rectangle())
        .onTapGesture { action() }
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .strokeBorder(
                    AppTheme.Text.primaryColor.opacity(isHovered ? AppTheme.Opacity.muted : AppTheme.Opacity.hint),
                    lineWidth: AppTheme.BorderWidth.hairline
                )
        )
        .shadow(isHovered ? AppTheme.Shadow.cardHover : AppTheme.Shadow.cardRest)
        .scaleEffect(isHovered ? AppTheme.ComponentSize.cardHoverScale : 1.0)
        .padding(AppTheme.Spacing.sm)
        .animation(.spring(response: AppTheme.Anim.cardSpringResponse, dampingFraction: AppTheme.Anim.cardSpringDamping), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

/// Discreet corner version on the Home window. Hidden in bare `swift run` builds
/// (no Info.plist version); the packaged app always carries one.
private struct VersionTag: View {
    var body: some View {
        if let version = AppVersion.marketing {
            Text("Version \(version)")
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .help(AppVersion.build.map { "Version \(version) (\($0))" } ?? "Version \(version)")
        }
    }
}

private struct WelcomeTitle: View {
    var body: some View {
        Text("Welcome to NexGenVideo")
            .interfaceFont(size: AppTheme.Typography.display, weight: AppTheme.FontWeight.light)
            .tracking(AppTheme.Tracking.tight)
            .foregroundStyle(AppTheme.Text.primaryColor)
    }
}

private struct HomeUpdateNotices: View {
    let packAttention: PluginUpdateCenter.Attention?
    let appUpdateAvailable: Bool
    let appUpdateVersion: String?

    var body: some View {
        noticeStack
            .padding(.horizontal, AppTheme.Spacing.xlXxl)
            .padding(.bottom, AppTheme.Spacing.xxl)
    }

    private var noticeStack: some View {
        VStack(spacing: AppTheme.Spacing.smMd) {
            if let packAttention {
                packNotice(packAttention)
            }
            if appUpdateAvailable {
                appNotice
            }
        }
    }

    @ViewBuilder
    private func packNotice(_ attention: PluginUpdateCenter.Attention) -> some View {
        switch attention {
        case .restartRequired:
            HomeStatusNotice(
                title: "Restart to finish updating format packs",
                message: "The update is installed. Restart before creating a project with the updated format.",
                systemImage: "exclamationmark.circle.fill",
                tone: .warning
            ) {
                Button("Restart NexGenVideo") {
                    PluginUpdateCenter.shared.restartToApplyUpdates()
                }
                .buttonStyle(.capsule(.prominent, size: .regular))
                .accessibilityIdentifier("home.restart-format-packs")
                .background {
                    if AppRelaunchSelfTest.isRequested {
                        AppRelaunchClickProbe(identifier: "home.restart-format-packs")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
                .help("Restart NexGenVideo to activate this update.")
            }
        case .updateAvailable:
            HomeStatusNotice(
                title: "Format pack update available",
                message: "Review and install the update before starting a project with that format.",
                systemImage: "arrow.clockwise.circle",
                tone: .pack
            ) {
                Button("Open Format Packs…") {
                    SettingsWindowController.shared.show(tab: .plugins)
                }
                .buttonStyle(.capsule(.prominent, size: .regular))
                .help("Open Format Packs to install the available update.")
            }
        }
    }

    private var appNotice: some View {
        HomeStatusNotice(
            title: appUpdateVersion.map {
                "NexGenVideo \($0) is available"
            } ?? "A NexGenVideo update is available",
            message: "Install the update to get the latest fixes and improvements.",
            systemImage: "arrow.up.circle",
            tone: .pack
        ) {
            HStack(spacing: AppTheme.Spacing.smMd) {
                Button("Not Now") {
                    Updater.shared.dismissUpdate()
                }
                .buttonStyle(.capsule(.secondary, size: .regular))
                .help("Dismiss this update notice.")
                Button("Install Update…") {
                    Updater.shared.checkForUpdates(nil)
                }
                .buttonStyle(.capsule(.prominent, size: .regular))
                .help("Install the available NexGenVideo update.")
            }
        }
    }
}

private struct HomeStatusNotice<Actions: View>: View {
    enum Tone {
        case warning
        case pack

        var color: Color {
            switch self {
            case .warning: return AppTheme.Status.warningColor
            case .pack: return AppTheme.Accent.primary
            }
        }
    }

    let title: String
    let message: String
    let systemImage: String
    let tone: Tone
    let actions: Actions

    init(
        title: String,
        message: String,
        systemImage: String,
        tone: Tone,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.tone = tone
        self.actions = actions()
    }

    var body: some View {
        HomeStatusNoticeLayout {
            icon
            copy
            actions.fixedSize()
        }
        .padding(.horizontal, AppTheme.Spacing.lgXl)
        .padding(.vertical, AppTheme.Spacing.mdLg)
        .frame(
            maxWidth: .infinity,
            minHeight: AppTheme.ComponentSize.homeNoticeMinHeight,
            alignment: .leading
        )
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .fill(AppTheme.Background.raisedColor)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                        .fill(tone.color.opacity(AppTheme.Opacity.hint))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .strokeBorder(
                    tone.color.opacity(AppTheme.Opacity.moderate),
                    lineWidth: AppTheme.BorderWidth.thin
                )
        )
        .accessibilityElement(children: .contain)
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .interfaceFont(
                size: AppTheme.Typography.section,
                weight: AppTheme.FontWeight.bold
            )
            .foregroundStyle(tone.color)
            .frame(
                width: AppTheme.IconSize.lgXl,
                height: AppTheme.IconSize.lgXl
            )
            .background(
                Circle().fill(tone.color.opacity(AppTheme.Opacity.faint))
            )
            .accessibilityHidden(true)
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(title)
                .interfaceFont(
                    size: AppTheme.Typography.ui,
                    weight: AppTheme.FontWeight.semibold
                )
                .foregroundStyle(AppTheme.Text.primaryColor)
            Text(message)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct HomeStatusNoticeLayout: Layout {
    private var spacing: CGFloat { AppTheme.Spacing.mdLg }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let width = resolvedWidth(proposal)
        let sizes = measuredSizes(width: width, subviews: subviews)
        return CGSize(width: width, height: sizes.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count == 3 else { return }
        let sizes = measuredSizes(width: bounds.width, subviews: subviews)

        if sizes.isHorizontal {
            let copyX = bounds.minX + sizes.icon.width + spacing
            let actionsX = bounds.maxX - sizes.actions.width
            place(
                subviews[0],
                at: CGPoint(x: bounds.minX, y: bounds.minY + centered(sizes.icon.height, in: sizes.height)),
                size: sizes.icon
            )
            place(
                subviews[1],
                at: CGPoint(x: copyX, y: bounds.minY + centered(sizes.copy.height, in: sizes.height)),
                size: sizes.copy
            )
            place(
                subviews[2],
                at: CGPoint(x: actionsX, y: bounds.minY + centered(sizes.actions.height, in: sizes.height)),
                size: sizes.actions
            )
        } else {
            place(subviews[0], at: bounds.origin, size: sizes.icon)
            place(
                subviews[1],
                at: CGPoint(x: bounds.minX + sizes.icon.width + spacing, y: bounds.minY),
                size: sizes.copy
            )
            place(
                subviews[2],
                at: CGPoint(x: bounds.maxX - sizes.actions.width, y: bounds.minY + sizes.topHeight + spacing),
                size: sizes.actions
            )
        }
    }

    private func resolvedWidth(_ proposal: ProposedViewSize) -> CGFloat {
        guard let width = proposal.width, width.isFinite else {
            return AppTheme.ComponentSize.homeNoticeHorizontalMinWidth
        }
        return max(width, AppTheme.Spacing.none)
    }

    private func measuredSizes(width: CGFloat, subviews: Subviews) -> Measurements {
        let icon = subviews[0].sizeThatFits(.unspecified)
        let actions = subviews[2].sizeThatFits(.unspecified)
        let isHorizontal = width >= AppTheme.ComponentSize.homeNoticeHorizontalMinWidth
        let reservedWidth = icon.width + spacing + (isHorizontal ? actions.width + spacing : 0)
        let copyWidth = max(width - reservedWidth, AppTheme.Spacing.none)
        let copy = subviews[1].sizeThatFits(ProposedViewSize(width: copyWidth, height: nil))
        let topHeight = max(icon.height, copy.height)
        let height = isHorizontal
            ? max(topHeight, actions.height)
            : topHeight + spacing + actions.height
        return Measurements(
            isHorizontal: isHorizontal,
            icon: icon,
            copy: CGSize(width: copyWidth, height: copy.height),
            actions: actions,
            topHeight: topHeight,
            height: height
        )
    }

    private func centered(_ child: CGFloat, in parent: CGFloat) -> CGFloat {
        max((parent - child) / 2, AppTheme.Spacing.none)
    }

    private func place(_ subview: LayoutSubview, at point: CGPoint, size: CGSize) {
        subview.place(
            at: point,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: size.width, height: size.height)
        )
    }

    private struct Measurements {
        let isHorizontal: Bool
        let icon: CGSize
        let copy: CGSize
        let actions: CGSize
        let topHeight: CGFloat
        let height: CGFloat
    }
}

private struct HomeSidebar: View {
    let onNewProject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                SidebarRowButton(
                    label: "New Project",
                    systemImage: "plus",
                    action: onNewProject
                )
                .reviewAcceptanceProbe("home.new")
                SidebarRowButton(
                    label: "Open Project",
                    systemImage: "folder",
                    action: { AppState.shared.openProjectFromPanel() }
                )
                .reviewAcceptanceProbe("home.open")
            }
            .padding(.horizontal, AppTheme.Spacing.smMd)
            .padding(.vertical, AppTheme.Spacing.md)

            Spacer(minLength: 0)

            SidebarRowButton(
                label: "Settings",
                systemImage: "gearshape",
                action: { SettingsWindowController.shared.show() }
            )
            .accessibilityIdentifier("home.settings")
            .background {
                if AppRelaunchSelfTest.isRequested {
                    AppRelaunchClickProbe(identifier: "home.settings")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.smMd)
            .padding(.bottom, AppTheme.Spacing.md)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Home window controller

@MainActor
final class HomeWindowController: NSWindowController, NSWindowDelegate {
    static let shared = HomeWindowController()

    private init() {
        AppRelaunchSelfTest.checkpoint("home-init-started")
        let rootView = HomeView().tint(AppTheme.Accent.primary)
        AppRelaunchSelfTest.checkpoint("home-root-ready")
        let hostingController = NSHostingController(rootView: rootView.interfaceStyle())
        // The window owns Home's screen-fitted minimum; content sizing must not override it or the chosen frame.
        hostingController.sizingOptions = []
        AppRelaunchSelfTest.checkpoint("home-hosting-ready")
        let window = NSWindow(contentViewController: hostingController)
        AppRelaunchSelfTest.checkpoint("home-window-ready")
        window.title = "NexGenVideo"
        // v4: bump the key so the taller screen-fraction default replaces frames saved by earlier,
        // too-short builds. A user-resized frame is still honored on later launches.
        let restored = window.setFrameUsingName("NexGenVideoHome-v4")
        window.setFrameAutosaveName("NexGenVideoHome-v4")
        let visible = Self.visibleFrame(of: window)
        Self.fitMinimum(window, visible: visible)
        if restored {
            window.setFrame(
                WindowGeometry.restoredFrame(window.frame, minimum: window.minSize, visible: visible),
                display: false
            )
        } else {
            window.setContentSize(Self.defaultContentSize(visible: visible))
            window.center()
        }
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = AppTheme.Background.surface
        window.isOpaque = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.styleMask.insert(.fullSizeContentView)
        window.collectionBehavior = [.fullScreenNone]

        super.init(window: window)
        window.delegate = self
        AppRelaunchSelfTest.checkpoint("home-init-finished")
    }

    /// A fraction of the visible screen (60% × 82%), capped at `homeDefault` and floored at `homeMin`,
    /// so the launcher opens tall enough on any display for the format sheet to fit its pack cards.
    private static func defaultContentSize(visible: NSRect) -> NSSize {
        let cap = AppTheme.Window.homeDefault
        let floor = AppTheme.Window.homeMin
        let w = min(max(visible.width * 0.60, floor.width), cap.width, visible.width)
        let h = min(max(visible.height * 0.82, floor.height), cap.height, visible.height)
        return NSSize(width: w, height: h)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// AppKit's order-in screen adjustment can reset a hidden window to its minimum even when its frame fits the screen.
    override func showWindow(_ sender: Any?) {
        guard let window else { return super.showWindow(sender) }
        let hidden = !window.isVisible, chosen = window.frame
        Self.place(window, frame: chosen, clamped: hidden)
        super.showWindow(sender)
        if hidden { Self.place(window, frame: chosen, clamped: true) }
    }

    private static func place(_ window: NSWindow, frame chosen: NSRect, clamped: Bool) {
        let visible = visibleFrame(of: window)
        let frame = clamped ? WindowGeometry.clampToScreen(chosen, visible: visible) : chosen
        fitMinimum(window, visible: visible, within: frame.size)
        if frame != window.frame { window.setFrame(frame, display: window.isVisible) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let window else { return }
        Self.fitMinimum(window, visible: Self.visibleFrame(of: window), within: window.frame.size)
    }

    private static func fitMinimum(_ window: NSWindow, visible: NSRect, within frame: NSSize? = nil) {
        let content = NSWindow.frameRect(forContentRect: NSRect(origin: .zero, size: AppTheme.Window.homeMin),
                                         styleMask: window.styleMask.subtracting(.fullSizeContentView)).size
        let bound = frame ?? visible.size
        window.minSize = NSSize(width: min(content.width, visible.width, bound.width),
                                height: min(content.height, visible.height, bound.height))
    }

    private static func visibleFrame(of window: NSWindow) -> NSRect {
        (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(origin: .zero, size: AppTheme.Window.fallbackVisibleFrame)
    }

    /// Closing the launch window ends the session — the app doesn't linger headless in the Dock.
    /// Opening a project HIDES this window with `orderOut` (not a close), so that path is unaffected.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AppTermination.request()
        return false
    }
}
