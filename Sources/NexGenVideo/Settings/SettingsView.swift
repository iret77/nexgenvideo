import SwiftUI

@MainActor
struct GeneralSettingsServices {
    let notifications: () -> Bool
    let saveNotifications: (Bool) -> Void
    let configureNotifications: () -> Void
    let telemetry: () -> Bool
    let launchTelemetry: Bool
    let saveTelemetry: (Bool) -> Void

    static var live: Self {
        .init(notifications: { AppNotifications.isEnabled }, saveNotifications: { AppNotifications.isEnabled = $0 },
            configureNotifications: { AppNotifications.configure() }, telemetry: { Telemetry.isEnabled },
            launchTelemetry: Telemetry.enabledForCurrentLaunch, saveTelemetry: { Telemetry.isEnabled = $0 })
    }
}

@MainActor
struct SettingsServices {
    let defaults: UserDefaults
    let catalog: ModelCatalog
    let preferences: ModelPreferences
    let research: ModelCapabilityResearchController
    let providers: ProviderSettingsConnections
    let agent: AgentSettingsServices
    let externalMCP: ExternalMcpServers.Dependencies
    let storage: StorageSettingsServices
    let plugins: PluginManager
    let pluginActions: PluginSettingsServices
    let providerActivation: () -> ProviderActivation
    let general: GeneralSettingsServices
    var modelDiscovery: ModelDiscoveryActions = .live

    static var live: Self {
        .init(defaults: .standard, catalog: .shared, preferences: .shared, research: .shared,
            providers: .live, agent: .live, externalMCP: .live, storage: .live,
            plugins: PluginManager(), pluginActions: .live, providerActivation: { .current() }, general: .live)
    }

    func activation() -> ProviderActivation {
        providerActivation()
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case agent
    case plugins
    case providers
    case models
    case storage

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return "General"
        case .models: return "Models"
        case .agent: return "Agent"
        case .plugins: return "Format Packs"
        case .providers: return "Providers"
        case .storage: return "Storage"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .models: return "square.stack.3d.up"
        case .agent: return "paperplane"
        case .plugins: return "puzzlepiece.extension"
        case .providers: return "key.horizontal"
        case .storage: return "internaldrive"
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            return "Choose how NexGenVideo communicates and shares diagnostics."
        case .agent:
            return "Configure the in-app agent, paid render approvals, and local automation."
        case .plugins:
            return "Manage installed workflow packs and apply available updates."
        case .providers:
            return "Connect the services that supply generation models."
        case .models:
            return "Choose which models appear in generation tools."
        case .storage:
            return "Manage project locations, temporary files, and on-device search data."
        }
    }
}

/// Whether the Settings window is open; a closed window drops its page so model and catalog changes stop rebuilding it.
@MainActor
@Observable
final class SettingsWindowPresence {
    var isOpen = true
}

struct SettingsView: View {
    @State private var selectedTab: SettingsTab
    @State private var pluginManager: PluginManager
    private let services: SettingsServices
    private let presence: SettingsWindowPresence?

    init(initialTab: SettingsTab = .general, services: SettingsServices = .live, presence: SettingsWindowPresence? = nil) {
        self.services = services
        self.presence = presence
        _selectedTab = State(initialValue: initialTab)
        _pluginManager = State(initialValue: services.plugins)
    }

    private var visibleTabs: [SettingsTab] {
        SettingsTab.allCases
    }

    var body: some View {
        SettingsWindowShell {
            SettingsSidebar(
                selectedTab: $selectedTab,
                visibleTabs: visibleTabs,
                pluginManager: pluginManager
            )
        } detail: {
            if presence?.isOpen ?? true {
                SettingsDetail(tab: selectedTab, services: services, openProviders: { selectedTab = .providers })
                    .id(selectedTab)
            } else {
                AppTheme.Background.clearColor
            }
        }
        .defaultAppStorage(services.defaults)
        .onAppear {
            if !visibleTabs.contains(selectedTab) {
                selectedTab = visibleTabs.first ?? .general
            }
        }
        .task {
            await pluginManager.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pluginInstallationChanged)) { _ in
            pluginManager.reloadInstalled()
        }
    }
}

struct SettingsWindowShell<Sidebar: View, Detail: View>: View {
    let sidebar: Sidebar
    let detail: Detail

    init(
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.sidebar = sidebar()
        self.detail = detail()
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.none) {
            sidebar
                .frame(width: AppTheme.ComponentSize.settingsSidebarWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(AppTheme.Background.surfaceColor)

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.Background.surfaceColor)
        }
        .frame(
            minWidth: AppTheme.Window.settingsMin.width,
            idealWidth: AppTheme.Window.settingsDefault.width,
            minHeight: AppTheme.Window.settingsMin.height,
            idealHeight: AppTheme.Window.settingsDefault.height
        )
        .background(AppTheme.Background.surfaceColor)

    }
}

private struct SettingsSidebar: View {
    @Binding var selectedTab: SettingsTab
    let visibleTabs: [SettingsTab]
    let pluginManager: PluginManager

    private var packAttention: PluginSettingsAttention? {
        PluginSettingsAttention.resolve(pluginManager.rows(activePluginName: nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            tabList
            Spacer(minLength: AppTheme.Spacing.none)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(AppTheme.Background.surfaceColor)  // opaque: previous panes ghosted through the material
    }

    private var tabList: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            ForEach(visibleTabs) { tab in
                let attention = tab == .plugins ? packAttention : nil
                SidebarRowButton(
                    label: tab.label,
                    systemImage: tab.systemImage,
                    isSelected: selectedTab == tab,
                    trailingSystemImage: attention?.systemImage,
                    trailingColor: attention?.color ?? AppTheme.Text.tertiaryColor,
                    trailingHelp: attention?.help ?? "",
                    action: { selectedTab = tab }
                )
                .reviewAcceptanceProbe("settings.tab." + tab.rawValue, text: String(selectedTab == tab))
            }
        }
        .padding(.horizontal, AppTheme.Spacing.smMd)
        .padding(.vertical, AppTheme.Spacing.md)
    }
}

private struct SettingsDetail: View {
    let tab: SettingsTab
    let services: SettingsServices
    let openProviders: @MainActor () -> Void

    var body: some View {
        SettingsPage(title: tab.label, subtitle: tab.subtitle) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                switch tab {
                case .general:
                    AppearancePane()
                    NotificationsPane(enabled: services.general.notifications(), save: { services.general.saveNotifications($0) },
                        configure: { services.general.configureNotifications() })
                    PrivacyPane(enabled: services.general.telemetry(), launchEnabled: services.general.launchTelemetry,
                        save: services.general.saveTelemetry)
                case .models:
                    ModelsPane(catalog: services.catalog, preferences: services.preferences, research: services.research,
                        activation: { services.activation() }, openProviders: openProviders, discovery: services.modelDiscovery)
                case .agent:
                    AgentPane(services: services.agent, mcpDependencies: services.externalMCP, defaults: services.defaults)
                case .plugins:
                    PluginsPane(manager: services.plugins, services: services.pluginActions)
                case .providers:
                    ProvidersPane(catalog: services.catalog, connections: services.providers, discovery: services.modelDiscovery)
                case .storage:
                    StoragePane(services: services.storage, defaults: services.defaults)
                }
            }
        }
        .buttonStyle(.capsule(.secondary, size: .regular))
    }
}

struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    init(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
                    .tracking(AppTheme.Tracking.tight)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                Text(subtitle)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AppTheme.Spacing.xlXxl)
            .padding(.top, AppTheme.Spacing.xxl)
            .padding(.bottom, AppTheme.Spacing.lgXl)

            ScrollView {
                content
                .frame(maxWidth: AppTheme.ComponentSize.settingsContentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppTheme.Spacing.xlXxl)
                .padding(.bottom, AppTheme.Spacing.xlXxl)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
}

private extension PluginSettingsAttention {
    var systemImage: String {
        switch self {
        case .updateAvailable: return "arrow.clockwise.circle"
        case .restartRequired: return "exclamationmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .updateAvailable: return AppTheme.Accent.primary
        case .restartRequired: return AppTheme.Status.warningColor
        }
    }

    var help: String {
        switch self {
        case .updateAvailable: return "A format pack update is available."
        case .restartRequired: return "Restart NexGenVideo to activate a format pack update."
        }
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let subtitle: String?
    let content: Content

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                if let subtitle {
                    Text(subtitle)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
    }
}

struct SettingsCard<Content: View>: View {
    let minHeight: CGFloat?
    let content: Content

    init(minHeight: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.minHeight = minHeight
        self.content = content()
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            content
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Background.raisedColor)
        )
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.thin)
        )
    }
}

struct SettingsRow<Accessory: View>: View {
    @Environment(\.interfaceScale) private var textScale
    let title: String
    let subtitle: String?
    let accessory: Accessory

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
    }

    var body: some View {
        SettingsRowLayout(minimumLabelWidth: AppTheme.ComponentSize.settingsRowLabelMinWidth * textScale) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                if let subtitle {
                    Text(subtitle)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: AppTheme.Spacing.sm) { accessory }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppTheme.Spacing.lgXl)
    }
}

struct SettingsRowLayout: Layout {
    let minimumLabelWidth: CGFloat
    private let gap = AppTheme.Spacing.lgXl

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil }
            ?? AppTheme.ComponentSize.settingsContentMaxWidth
        let sizes = measurements(width: width, subviews: subviews)
        return CGSize(width: width, height: sizes.stacked
            ? sizes.label.height + gap + sizes.control.height
            : max(sizes.label.height, sizes.control.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let sizes = measurements(width: bounds.width, subviews: subviews)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(sizes.label))
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - sizes.control.width,
                        y: bounds.minY + (sizes.stacked ? sizes.label.height + gap : 0)),
            anchor: .topLeading, proposal: ProposedViewSize(sizes.control)
        )
    }

    private func measurements(width: CGFloat, subviews: Subviews) -> (label: CGSize, control: CGSize, stacked: Bool) {
        guard subviews.count == 2 else { return (.zero, .zero, false) }
        let control = subviews[1].sizeThatFits(.unspecified)
        let stacked = width < minimumLabelWidth + gap + control.width
        let labelWidth = stacked ? width : max(0, width - gap - control.width)
        let label = subviews[0].sizeThatFits(ProposedViewSize(width: labelWidth, height: nil))
        return (label, subviews[1].sizeThatFits(ProposedViewSize(width: min(width, control.width), height: nil)), stacked)
    }
}

struct SettingsDivider: View {
    var body: some View {
        AppDivider()
            .overlay(AppTheme.Border.subtleColor)
    }
}

enum SettingsTone {
    case neutral
    case success
    case warning
    case error

    var color: Color {
        switch self {
        case .neutral: return AppTheme.Text.tertiaryColor
        case .success: return AppTheme.Status.successColor
        case .warning: return AppTheme.Status.warningColor
        case .error: return AppTheme.Status.errorColor
        }
    }
}

struct SettingsStatusBadge: View {
    let text: String
    let tone: SettingsTone

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Circle()
                .fill(tone.color)
                .frame(
                    width: AppTheme.ComponentSize.statusDotDiameter,
                    height: AppTheme.ComponentSize.statusDotDiameter
                )
            Text(text)
        }
        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
        .foregroundStyle(tone.color)
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xs)
        .background(Capsule().fill(tone.color.opacity(AppTheme.Opacity.faint)))
        .fixedSize()
    }
}

struct SettingsNotice: View {
    let text: String
    let systemImage: String
    let tone: SettingsTone

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Image(systemName: systemImage)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .foregroundStyle(tone.color)
        .padding(.horizontal, AppTheme.Spacing.mdLg)
        .padding(.vertical, AppTheme.Spacing.smMd)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.color.opacity(AppTheme.Opacity.subtle))
    }
}

struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var probe: String?

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Group {
                if let probe {
                    Toggle("", isOn: $isOn).reviewAcceptanceProbe(probe, text: String(isOn))
                } else {
                    Toggle("", isOn: $isOn)
                }
            }
                .reviewAcceptanceProbe("settings.toggle." + title, text: String(isOn))
                .labelsHidden()
                .accessibilityLabel(title)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.top, AppTheme.Spacing.xxs)
        }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var hosting: NSHostingController<AnyView>?
    private let services: SettingsServices
    private let presence: SettingsWindowPresence

    init(services: SettingsServices = .live, savesFrame: Bool = true) {
        self.services = services
        let presence = SettingsWindowPresence()
        let initialView = SettingsView(services: services, presence: presence).interfaceStyle()
        let hosting = NSHostingController(rootView: AnyView(initialView.defaultAppStorage(services.defaults)))
        let window = NSWindow(contentViewController: hosting)
        window.setContentSize(AppTheme.Window.settingsDefault)
        window.minSize = AppTheme.Window.settingsMin
        window.title = "Settings"
        if savesFrame { window.setFrameAutosaveName("NexGenVideoSettings-v2") }
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = AppTheme.Background.surface
        window.isOpaque = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.styleMask.insert(.fullSizeContentView)
        window.center()
        self.hosting = hosting
        self.presence = presence
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        presence.isOpen = true
        super.showWindow(sender)
    }

    func windowWillClose(_ notification: Notification) {
        presence.isOpen = false
    }

    func show(tab: SettingsTab? = nil) {
        if let tab {
            hosting?.rootView = AnyView(
                SettingsView(initialTab: tab, services: services, presence: presence)
                    .id(UUID())
                    .interfaceStyle()
                    .defaultAppStorage(services.defaults)
            )
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

#Preview {
    SettingsView()
}
