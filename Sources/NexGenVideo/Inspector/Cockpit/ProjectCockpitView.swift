import AppKit
import SwiftUI

enum CockpitTab: String, Hashable, CaseIterable {
    case pipeline = "Pipeline"
    case story = "Project Brief"
    case productionDesign = "Production Design"
    case treatment = "Treatment"
    case script = "Script"
    case storyboard = "Storyboard"
    case shotPlanning = "Shot Planning"
    case renderReview = "Render Review"
    case bible = "Bible"
    case shotlist = "Shotlist"
    case review = "Review"
    case project = "Project"

    var displayName: String {
        switch self {
        case .bible: PhaseDisplay.label("bible")
        case .shotlist: PhaseDisplay.label("shotlist")
        default: rawValue
        }
    }

    static let visibleTabs: [CockpitTab] = [.pipeline, .story, .treatment, .storyboard, .bible, .shotlist, .review]
}

enum CockpitReviewAttention {
    static func titles(approval: GateApproval?, acknowledged: Set<String>,
                       contract: ContractData?, surfaces: [CockpitSurfaceData]) -> Set<String> {
        guard let approval, !approval.isRewind, !acknowledged.contains(approval.id),
              let route = PipelineSurfaceRouting.route(for: approval.phase, contract: contract,
                availablePackSurfaces: surfaces) else { return [] }
        return [route.destinationLabel]
    }
}

struct ProjectCockpitView: View {
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var dockContentHeight: CGFloat = AppTheme.Spacing.none
    @State private var packSurfaceRequest = UUID()
    var production = false

    var body: some View {
        @Bindable var editor = editor
        let packSurfaces = editor.availableCockpitPackSurfaces
        var visibleTabs = CockpitTab.visibleTabs
        if editor.usesProductionPlanningV2, let index = visibleTabs.firstIndex(of: .storyboard) {
            visibleTabs.insert(.shotPlanning, at: index + 1)
            visibleTabs.insert(.script, at: index)
            if let reviewIndex = visibleTabs.firstIndex(of: .review) { visibleTabs.insert(.renderReview, at: reviewIndex) }
        }
        var titles = visibleTabs.map(\.displayName)
        titles.insert(contentsOf: packSurfaces.map(\.displayName), at: min(1, titles.count))
        let selectedSurface = packSurfaces.first { $0.id == editor.cockpitPackSurfaceID }
        let selectedTitle = selectedSurface?.displayName ?? editor.cockpitTab.displayName
        let dialogOwnsDock = production && AgentSurfaceState.resolve(.init(
            hasSpendApproval: editor.agentService.pendingSpendApproval != nil || editor.generationBatchCoordinator.pending != nil,
            hasGateApproval: editor.agentService.pendingGateApproval != nil,
            hasDialog: editor.agentService.pendingDialog != nil)).dockOwner == .dialog
        let center = production
            ? ProductionCenterContent.resolve(hasPipeline: editor.hasProductionPipeline, tab: editor.cockpitTab,
                showsPackSurface: selectedSurface != nil)
            : .phaseSurface
        let showsDock = production && ProductionCenterContent.showsDock(hasPipeline: editor.hasProductionPipeline,
            hostDecisionPending: editor.agentService.isComposerBlocked || editor.generationBatchCoordinator.pending != nil)

        return GeometryReader { geometry in
        let contentHeight = max(AppTheme.Spacing.none, geometry.size.height
            - AppTheme.Layout.workspaceHeaderHeight * interfaceScale - AppTheme.BorderWidth.thin)
        let sharedDockHeight = contentHeight * AppTheme.Layout.productionDockMaximumFraction
        // A pending question is the next step, so its card may take space from the artifact.
        let dockMaximumHeight = dialogOwnsDock
            ? max(sharedDockHeight, contentHeight - AppTheme.Layout.productionSurfaceMinimumHeight * interfaceScale)
            : sharedDockHeight
        VStack(spacing: AppTheme.Spacing.none) {
            if production {
                HStack {
                    Text(center == .startProduction ? String(localized: "Production")
                        : editor.productionSelectedPhase.map(PhaseDisplay.label) ?? selectedTitle)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    Spacer()
                    settingsButton
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .panelHeaderBar()
            } else {
                HStack(spacing: AppTheme.Spacing.none) {
                    SegmentedTabBar(
                        titles: titles,
                        selected: selectedTitle,
                        markedTitles: pendingReviewTitles,
                        acceptanceProbePrefix: WorkspaceUIAcceptance.isRequested ? "cockpit.tab" : nil
                    ) { title in
                        acknowledgeReview(title: title)
                        if let surface = packSurfaces.first(where: { $0.displayName == title }) {
                            editor.cockpitPackSurfaceID = surface.id
                        } else if let tab = visibleTabs.first(where: { $0.displayName == title }) {
                            editor.cockpitTab = tab
                            editor.cockpitPackSurfaceID = nil
                        }
                    }
                    settingsButton
                }
                .panelHeaderBar()
            }
            Group {
                if center == .startProduction {
                    ProductionStartView()
                } else if let surface = selectedSurface {
                    packSurfaceView(surface)
                } else {
                    switch editor.cockpitTab {
                    case .story, .treatment: StoryPanelView(document: editor.cockpitTab, drafts: editor.storyPanelDrafts)
                    case .productionDesign: ProductionDesignWorkspaceView()
                    case .script: ScriptPanelView()
                    case .storyboard:
                        if editor.usesProductionPlanningV2 {
                            StoryboardPlanningView(session: editor.openWorkingCopyGeneration).id(editor.openWorkingCopyGeneration)
                        } else { StoryboardPanelView() }
                    case .shotPlanning: ShotPlanningView()
                    case .renderReview: ProductionRenderReviewView(draft: editor.renderReviewDraft)
                    case .bible: BiblePanelView()
                    case .pipeline:
                        if production {
                            // A phase without its own surface: its working state while it runs, else its empty state.
                            if let work = editor.phaseWork(for: editor.productionSelectedPhase ?? editor.runningWorkPhase) {
                                PhaseWorkingView(work: work)
                            } else {
                                CockpitStateView.empty(icon: "doc", title: "No result yet",
                                    message: editor.productionSelectedPhase.map {
                                        "\(PhaseDisplay.label($0)) has no artifact to display yet."
                                    } ?? "Select a workflow phase to review its result.")
                            }
                        } else {
                            PipelinePanelView()
                        }
                    case .shotlist:
                        if editor.usesProductionPlanningV2 { ProductionPlanView() } else { ShotlistPanelView() }
                    case .review: ReviewPanelView()
                    case .project: ProjectSettingsView()
                    }
                }
            }
            .frame(minWidth: AppTheme.Spacing.none, maxWidth: .infinity, minHeight: AppTheme.Spacing.none, maxHeight: .infinity, alignment: .top)
            .background {
                if GenerationBatchReviewSelfTest.isRequested || WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested {
                    AppRelaunchClickProbe(identifier: "production.artifact", acceptanceText: selectedTitle)
                }
            }
            .clipped()
            if showsDock {
                AppDivider()
                ScrollView {
                    PipelinePanelView(presentation: .dock)
                        .environment(\.productionDecisionCompact, true)
                        .environment(\.generationDecisionMaximumHeight,
                            max(AppTheme.Spacing.none, dockMaximumHeight - AppTheme.Layout.productionDockStatusLineHeight * interfaceScale
                                - AppTheme.Spacing.md - AppTheme.Spacing.md - AppTheme.Spacing.sm - AppTheme.Spacing.xs))
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockContentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(dockContentHeight, dockMaximumHeight))
                .clipped()
                .background {
                    if GenerationBatchReviewSelfTest.isRequested || WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested {
                        AppRelaunchClickProbe(identifier: "production.dock")
                    }
                }
            }
        }
        }
        .onChange(of: selectedTitle) { _, title in acknowledgeReview(title: title) }
        .task(id: editor.projectURL) {
            applyPackSurfaces([])
            await resolvePackSurface()
        }
        .onChange(of: editor.engineStateRevision) { _, _ in Task { await resolvePackSurface() } }
    }

    private var pendingReviewTitles: Set<String> {
        CockpitReviewAttention.titles(approval: editor.agentService.pendingGateApproval,
            acknowledged: editor.acknowledgedReviewRequests, contract: editor.uiContract,
            surfaces: editor.availableCockpitPackSurfaces)
    }

    private func acknowledgeReview(title: String) {
        guard pendingReviewTitles.contains(title), let approval = editor.agentService.pendingGateApproval else { return }
        editor.acknowledgedReviewRequests.insert(approval.id)
    }

    private func packSurfaceView(_ surface: CockpitSurfaceData) -> some View {
        DeclarativePackSurfaceView(surface: surface, ownsSpaceShortcut: production) {
            applyPackSurfaces(
                editor.availableCockpitPackSurfaces.filter { $0.id != surface.id }
            )
        }
    }

    private func resolvePackSurface() async {
        let request = UUID()
        packSurfaceRequest = request
        let declared = editor.uiContract?.cockpitSurfaces ?? []
        guard !declared.isEmpty, let dir = editor.workingRoot else {
            applyPackSurfaces([])
            return
        }
        let available = await Task.detached { () -> [CockpitSurfaceData] in
            guard let root = NativeCockpitReader.dataRoot(of: dir) else { return [] }
            return Array(declared.prefix(1)).filter {
                guard let url = PackSurfaceDataResolver.resolve(
                    dataRoot: root,
                    pattern: $0.dataFile
                ), let bytes = try? Data(contentsOf: url) else { return false }
                return (try? PackSurfaceDocument(data: bytes)) != nil
            }
        }.value
        guard editor.workingRoot == dir, packSurfaceRequest == request else { return }
        applyPackSurfaces(available)
    }

    private func applyPackSurfaces(_ surfaces: [CockpitSurfaceData]) {
        editor.updateCockpitPackSurfaces(surfaces, production: production)
    }

    private var settingsButton: some View {
        let selected = editor.cockpitTab == .project
        return Button {
            editor.cockpitTab = .project
            editor.cockpitPackSurfaceID = nil
        } label: {
            Image(systemName: "gearshape")
                .interfaceFont(size: AppTheme.Typography.ui, weight: selected ? .semibold : .medium)
                .foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
                .contentShape(Rectangle())
                .hoverHighlight(cornerRadius: AppTheme.Radius.sm, isActive: selected)
        }
        .buttonStyle(.plain)
        .padding(.trailing, AppTheme.Spacing.sm)
        .reviewAcceptanceProbe("project.settings.open")
        .accessibilityLabel("Project settings")
        .help("Project settings")
    }
}

extension EditorViewModel {
    func updateCockpitPackSurfaces(_ surfaces: [CockpitSurfaceData], production: Bool) {
        availableCockpitPackSurfaces = surfaces
        if production, let phase = productionSelectedPhase {
            switch PipelineSurfaceRouting.route(for: phase, contract: uiContract,
                availablePackSurfaces: surfaces)?.destination {
            case .pack(let id, _): cockpitPackSurfaceID = id
            case .tab(let tab): cockpitTab = tab; cockpitPackSurfaceID = nil
            case nil: cockpitTab = .pipeline; cockpitPackSurfaceID = nil
            }
        } else if let selected = cockpitPackSurfaceID, !surfaces.contains(where: { $0.id == selected }) {
            cockpitPackSurfaceID = nil
        }
    }
}

/// Project-level settings: name/path/duration plus resolution, frame rate, and aspect ratio. Self
/// contained so it does not depend on the Inspector's private row helpers.
struct ProjectSettingsView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var showsPluginPicker = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                section("Project") {
                    if let url = editor.projectURL {
                        plainRow("Name", url.deletingPathExtension().lastPathComponent)
                        plainRow("Path", url.path, truncate: .middle)
                    }
                    plainRow("Duration", formatDuration(Double(editor.timeline.totalFrames) / Double(editor.timeline.fps)))
                }
                section("Settings") {
                    menuRow("Resolution", "\(editor.timeline.width) × \(editor.timeline.height)") { qualityMenuItems }
                    menuRow("Frame Rate", "\(editor.timeline.fps) fps") { fpsMenuItems }
                    menuRow("Aspect Ratio", formatAspectRatio(width: editor.timeline.width, height: editor.timeline.height)) { aspectMenuItems }
                }
                ProjectModelPreferencesSection()

                ProjectBudgetView().id(editor.workingRoot)
                pluginSection
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Format plugin (the activation surface — Epic #98 / #95 C3)

    /// Exactly one plugin is active per project ("installed ≠ active"); none = the generic
    /// workflow. The pane shows ONLY the project's state — the active pack with its global
    /// actions, or the choose entry. Browsing/activating lives in `PluginPickerView`.
    private var pluginSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Text("FORMAT PLUGIN")
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .foregroundStyle(AppTheme.Text.mutedColor)
            if let active = InstalledPack.named(editor.activePluginName) {
                activePluginCard(active)
            } else if let missing = editor.activePluginName {
                missingPluginRow(name: missing)
            } else {
                noPluginRow
            }
        }
        .sheet(isPresented: $showsPluginPicker) {
            PluginPickerView(editor: editor)
        }
    }

    /// The project names a format plugin that isn't installed (or failed the load
    /// gate) — don't pretend it's active; point at the library to install it.
    private func missingPluginRow(name: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Label("The \"\(name)\" plugin isn't installed", systemImage: "exclamationmark.triangle")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Status.warningColor)
                .fixedSize(horizontal: false, vertical: true)
            Text("This project was built with it. Open the plugin library to add it, or remove it to continue generically.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                Button("Open Plugins…") { showsPluginPicker = true }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                // Once production has started the format is locked — the recovery path is to install
                // the missing plugin, not to strand the pipeline by dropping to generic.
                if editor.canChangeFormat {
                    Button("Remove") { withAnimation { editor.setActivePlugin(nil) } }
                        .buttonStyle(.capsule(.secondary, size: .regular))
                        .help("Back to the generic workflow. Pipeline data stays in the project.")
                }
            }
        }
    }

    private var noPluginRow: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Text(editor.canChangeFormat
                 ? "Generic production workflow. Choose a format plugin to specialize this project."
                 : "Generic production workflow. Format is locked now that production has started.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if editor.canChangeFormat {
                Button("Choose Plugin…") { showsPluginPicker = true }
                    .buttonStyle(.capsule(.secondary, size: .regular))
            }
        }
    }

    /// The active pack: its badge, the state + entry point, and the pack-global actions
    /// (switch / remove). Activating installs nothing — it binds the project's workflow.
    /// Vertical, with a wrapping action row: this section also lives in the ~280pt Edit
    /// sidebar, where a badge-beside-buttons row would crush.
    private func activePluginCard(_ plugin: InstalledPack) -> some View {
        let initialized = editor.projectState != nil
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            PluginBadgeView(plugin: plugin)
                .frame(maxWidth: AppTheme.ComponentSize.pluginBadgeWidth, alignment: .leading)
            Text(initialized
                 ? "Active. Production runs the \(plugin.displayName) workflow. Continue in Pipeline."
                 : "Active and ready. Start production and the agent guides each phase.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                if initialized && editor.workspaceFocus == .production {
                    EmptyView()
                } else if initialized {
                    // Working the pipeline is Produce's job — land there, not in a sidebar tab.
                    Button("Open Pipeline") {
                        editor.cockpitTab = .pipeline
                        editor.cockpitPackSurfaceID = nil
                        editor.setWorkspaceFocus(.production)
                    }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                } else if editor.productionStarting {
                    // Genuine in-flight scaffold — a spinner, not a re-tappable button.
                    HStack(spacing: AppTheme.Spacing.xs) {
                        ProgressView().controlSize(.small)
                        Text("Starting…")
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                    }
                } else if editor.hasProductionPipeline && editor.workspaceFocus == .production {
                    EmptyView()
                } else if editor.hasProductionPipeline {
                    // The pipeline exists (e.g. the agent scaffolded it) but this view's state hasn't
                    // loaded — never offer Start again (double-start), never spin forever; the real
                    // state lives in Pipeline.
                    Button("Open Pipeline") {
                        editor.cockpitTab = .pipeline
                        editor.cockpitPackSurfaceID = nil
                        editor.setWorkspaceFocus(.production)
                    }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                } else {
                    Button("Start production") { editor.startProduction() }
                        .buttonStyle(.capsule(.prominent, size: .regular))
                }
                // Format is locked once production starts — its artifacts are format-specific.
                if editor.canChangeFormat {
                    Button("Switch…") { showsPluginPicker = true }
                        .buttonStyle(.capsule(.secondary, size: .regular))
                    Button("Remove") { withAnimation { editor.setActivePlugin(nil) } }
                        .buttonStyle(.capsule(.secondary, size: .regular))
                        .help("Back to the generic workflow. Pipeline data stays in the project.")
                }
            }
        }
    }

    // MARK: - Rows

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Text(title.uppercased())
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .foregroundStyle(AppTheme.Text.mutedColor)
            VStack(spacing: AppTheme.Spacing.sm) { content() }
        }
    }

    private func plainRow(_ label: String, _ value: String, truncate: Text.TruncationMode = .tail) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize()
            Spacer()
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .lineLimit(1)
                .truncationMode(truncate)
        }
    }

    private func menuRow<MenuContent: View>(
        _ label: String, _ value: String,
        @ViewBuilder menu: @escaping () -> MenuContent
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize()
            Spacer()
            Menu {
                menu()
            } label: {
                HStack(spacing: AppTheme.Spacing.xxs) {
                    Text(value)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                }
                .padding(.horizontal, AppTheme.Spacing.xs)
                .interfaceControlHeight()
                .hoverHighlight(cornerRadius: AppTheme.Radius.sm)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .reviewAcceptanceProbe("project.settings." + label, text: value)
        }
    }

    // MARK: - Menu items

    @ViewBuilder private var aspectMenuItems: some View {
        ForEach(AspectPreset.allCases, id: \.self) { preset in
            Button {
                editor.applyTimelineSettings(fps: editor.timeline.fps, width: preset.width, height: preset.height)
            } label: {
                HStack {
                    Text(preset.label)
                    Spacer()
                    if editor.timeline.width == preset.width && editor.timeline.height == preset.height {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    @ViewBuilder private var fpsMenuItems: some View {
        ForEach([24, 25, 30, 50, 60], id: \.self) { fps in
            Button {
                editor.applyTimelineSettings(fps: fps, width: editor.timeline.width, height: editor.timeline.height)
            } label: {
                HStack {
                    Text("\(fps) fps")
                    Spacer()
                    if editor.timeline.fps == fps { Image(systemName: "checkmark") }
                }
            }
        }
    }

    @ViewBuilder private var qualityMenuItems: some View {
        ForEach(QualityPreset.allCases, id: \.self) { preset in
            Button {
                let (w, h) = preset.resolution(currentWidth: editor.timeline.width, currentHeight: editor.timeline.height)
                editor.applyTimelineSettings(fps: editor.timeline.fps, width: w, height: h)
            } label: {
                HStack {
                    Text(preset.label)
                    Spacer()
                    if preset.matches(width: editor.timeline.width, height: editor.timeline.height) {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    // MARK: - Formatting

    private func formatAspectRatio(width: Int, height: Int) -> String {
        let d = greatestCommonDivisor(width, height)
        guard d > 0 else { return "\(width):\(height)" }
        return "\(width / d):\(height / d)"
    }

    private func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
