import AppKit
import NexGenEngine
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
    @State private var treatmentVersion: Int?
    @State private var shotCount: Int?
    @State private var packSurfaceRequest = UUID()
    @State private var dockVisibilityID = UUID()
    /// The shown surface itself shows the running work with its Stop; a surface that keeps its result leaves both to the dock.
    @State private var surfaceShowsWork = false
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
        let dockOwner = AgentSurfaceState.resolve(.init(
            hasSpendApproval: editor.agentService.pendingSpendApproval != nil || editor.generationBatchCoordinator.pending != nil,
            hasGateApproval: editor.agentService.pendingGateApproval != nil,
            hasDialog: editor.agentService.pendingDialog != nil)).dockOwner
        let center = production
            ? ProductionCenterContent.resolve(hasPipeline: editor.hasProductionPipeline, tab: editor.cockpitTab,
                showsPackSurface: selectedSurface != nil)
            : .phaseSurface
        let shownStatus = shownPhase.flatMap(headerStatus)
        // After a rewind a later phase keeps its document: it stays readable, and the dock names what comes first.
        let laterDocument = shownStatus == .upcoming && shownPhase.map(hasDocument) == true
        let futurePhase = shownStatus == .upcoming && !laterDocument
        let hostDecisionPending = editor.agentService.isComposerBlocked || editor.generationBatchCoordinator.pending != nil
        let paused = shownPhase.flatMap { phase in phase == editor.projectState?.nextPhaseName
            ? editor.generationBatchCoordinator.pausedBatch(phase: phase, projectID: editor.projectId) : nil }
        // Finished results stay in view while their batch is paused.
        let showsPause = shownStatus == .paused && editor.phaseApprovalReadiness.artifact == .missing
            && !(shownPhase.map { editor.generationBatchCoordinator.hasResults(phase: $0, projectID: editor.projectId) } ?? false)
        // Reviewing the inputs is how the first Render Review document is created.
        let showsReviewInputs = shownPhase == "render_review" && editor.cockpitTab == .renderReview && selectedSurface == nil
        let showsPhasePlaceholder = futurePhase || (showsPause && shownPhase != "brief") || ProductionCenterContent.replacesSurface(phase: shownPhase,
            status: shownStatus, tab: editor.cockpitTab, showsPackSurface: selectedSurface != nil)
        let showsDock = production && ProductionCenterContent.showsDock(hasPipeline: editor.hasProductionPipeline && !futurePhase,
            hostDecisionPending: hostDecisionPending,
            // Paid runs and generation batches, paused ones too, keep their progress in the dock.
            shownPhaseWorking: ((showsReviewInputs && editor.pendingInputReview != nil)
                || (editor.phaseWork(for: shownPhase) != nil && surfaceShowsWork))
                && editor.agentService.currentSpendRun == nil && editor.generationBatchCoordinator.activeBatchID == nil && paused == nil)
        let headerPhase = center == .startProduction ? nil : shownPhase

        return GeometryReader { geometry in
        let contentHeight = max(AppTheme.Spacing.none, geometry.size.height
            - AppTheme.Layout.workspaceHeaderHeight * interfaceScale - AppTheme.BorderWidth.thin)
        let noteOpen = shownPhase.map { $0 == editor.projectState?.nextPhaseName
            && (editor.decisionNoteDraft(phase: $0, action: .changes).isOpen
                || editor.decisionNoteDraft(phase: $0, action: .direction).isOpen) } ?? false
        let reviewsImages = dockOwner == .dialog && editor.agentService.pendingDialog?.generatedImageQuestion != nil
        // The large image viewer needs the height; the image question keeps its title and actions.
        let viewsImageInReview = reviewsImages && editor.productionImagePresentation?.isCurrent(editor) == true
        let dockHeights = ProductionDockHeights.resolve(contentHeight: contentHeight, scale: interfaceScale, owner: dockOwner,
            writesNote: noteOpen && (!hostDecisionPending
                || (dockOwner == .gateApproval && editor.agentService.pendingGateApproval?.isRewind == false)),
            hostDecisionPending: hostDecisionPending,
            // The first check of a phase without a document ends in its Start question, so the dock takes that height at once.
            showsPlaceholder: showsPhasePlaceholder || (shownPhase.map { editor.expectsPhaseStart($0) } == true
                && ProductionCenterContent.replacesSurface(phase: shownPhase, status: .notStarted, tab: editor.cockpitTab,
                                                           showsPackSurface: selectedSurface != nil)),
            reviewsImages: reviewsImages, viewsImage: viewsImageInReview)
        let dockLeads = ProductionCenterContent.dockLeadsContent(dockOwner)
        VStack(spacing: AppTheme.Spacing.none) {
            if production {
                HStack(spacing: AppTheme.Spacing.smMd) {
                    Text(center == .startProduction ? String(localized: "Production")
                        : headerPhase.map(PhaseDisplay.label) ?? selectedTitle)
                        .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .accessibilityAddTraits(.isHeader)
                    if headerPhase == "treatment", let treatmentVersion {
                        ValueChip("v\(treatmentVersion)", systemImage: "doc.text", label: String(localized: "Version"))
                            .reviewAcceptanceProbe("treatment.version", text: String(treatmentVersion))
                    } else if let headerPhase, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
                       let version = try? PhaseArtifactVersion.current(phase: headerPhase, dataRoot: root) {
                        ValueChip("v\(version)", systemImage: "doc.text", label: "Version")
                    }
                    if let shotCount, shotCount > 0, headerPhase == "shot_planning" || headerPhase == "shotlist" {
                        ValueChip(ProductionPlanPresentation.count(shotCount, "shot"), systemImage: "film", label: String(localized: "Planned"))
                            .reviewAcceptanceProbe("production.shot-count", text: String(shotCount))
                    }
                    if let headerPhase, let status = headerStatus(headerPhase), status.showsHeaderChip {
                        // A narrow header keeps the state as its glyph; VoiceOver reads the same words.
                        let chipText = laterDocument ? status.label : status.chipText
                        ViewThatFits(in: .horizontal) {
                            ValueChip(chipText, tint: status.glyphState.tint(accent: editor.projectPalette.accent)) {
                                PhaseStatusGlyph(state: status.glyphState, diameter: AppTheme.IconSize.xxs)
                            }
                            PhaseStatusGlyph(state: status.glyphState, label: chipText)
                        }
                        .reviewAcceptanceProbe("production.phase.header", text: chipText)
                    }
                    Spacer(minLength: AppTheme.Spacing.sm)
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
            if showsDock && dockLeads {
                decisionDock(maximumHeight: dockHeights.maximum, decisionHeight: dockHeights.decision)
            }
            if production, center != .startProduction {
                PhaseFailureBanner(phase: shownPhase)
                    .padding(AppTheme.Spacing.md)
            }
            Group {
                if center == .startProduction {
                    ProductionStartView()
                } else if production, showsPhasePlaceholder, let phase = shownPhase, let status = shownStatus {
                    phasePlaceholder(phase, status: status, pause: paused?.pause)
                } else if let surface = selectedSurface {
                    packSurfaceView(surface)
                } else {
                    switch editor.cockpitTab {
                    case .story, .treatment: StoryPanelView(document: editor.cockpitTab, drafts: editor.storyPanelDrafts)
                    case .productionDesign: ProductionDesignWorkspaceView()
                    case .script: ScriptPanelView()
                    case .storyboard:
                        StoryboardPlanningView(session: editor.openWorkingCopyGeneration).id(editor.openWorkingCopyGeneration)
                    case .shotPlanning: ShotPlanningView()
                    case .renderReview: ProductionRenderReviewView(draft: editor.renderReviewDraft)
                    case .bible: BiblePanelView()
                    case .pipeline:
                        if production {
                            // A phase without its own surface: its working state while it runs, else its empty state.
                            if let work = editor.phaseWork(for: editor.productionSelectedPhase ?? editor.runningWorkPhase) {
                                PhaseWorkingView(work: work)
                            } else {
                                CockpitStateView.empty(icon: "doc", title: editor.projectState?.isComplete == true ? "Production plan complete" : "No result yet",
                                    message: editor.productionSelectedPhase.map {
                                        "\(PhaseDisplay.label($0)) has no artifact to display yet."
                                    } ?? (editor.projectState?.isComplete == true ? "The production plan is complete." : "Select a workflow phase to review its result."))
                            }
                        } else {
                            PipelinePanelView()
                        }
                    case .shotlist: ProductionPlanView()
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
            .modifier(ProductionImageViewerHost(presentation: $editor.productionImagePresentation))
            if showsDock && !dockLeads {
                AppDivider()
                decisionDock(maximumHeight: dockHeights.maximum, decisionHeight: dockHeights.decision)
            }
        }
        }
        .onChange(of: selectedTitle) { _, title in acknowledgeReview(title: title) }
        .task(id: editor.projectURL) {
            applyPackSurfaces([])
            await resolvePackSurface()
        }
        .onChange(of: editor.engineStateRevision) { _, _ in Task { await resolvePackSurface() } }
        .onPreferenceChange(TreatmentDocumentVersionKey.self) { treatmentVersion = $0 }
        .onPreferenceChange(ProductionShotCountKey.self) { shotCount = $0 }
        .onPreferenceChange(PhaseWorkShownKey.self) { surfaceShowsWork = $0 }
    }

    private var shownPhase: String? { editor.shownProductionPhase }

    private func hasDocument(_ phase: String) -> Bool {
        editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
            .map { PhaseArtifactReadState.hasDocument(phase: phase, dataRoot: $0) } == true
    }

    private func decisionDock(maximumHeight: CGFloat, decisionHeight: CGFloat) -> some View {
        ScrollView {
            PipelinePanelView(presentation: .dock)
                .environment(\.productionDecisionCompact, true)
                .environment(\.generationDecisionMaximumHeight, decisionHeight)
                .fixedSize(horizontal: false, vertical: true)
        }
        .scrollBounceBehavior(.basedOnSize)
        // The dock is as tall as what it holds, up to the maximum, within the same layout pass: a height kept from the
        // decision before this one would cut off the new one's actions.
        .frame(maxHeight: maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
        .clipped()
        .onAppear { editor.productionDecisionDockOwners.insert(dockVisibilityID) }
        .onDisappear { editor.productionDecisionDockOwners.remove(dockVisibilityID) }
        .background {
            if GenerationBatchReviewSelfTest.isRequested || WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "production.dock")
            }
        }
    }

    private func headerStatus(_ phase: String) -> PipelinePhasePresentation? {
        guard let state = editor.projectState, let entry = state.phases.first(where: { $0.phase == phase }) else { return nil }
        return editor.phasePresentation(of: entry, current: state.nextPhaseName)
    }

    private func phasePlaceholder(_ phase: String, status: PipelinePhasePresentation,
                                  pause: GenerationBatchCoordinator.Pause?) -> some View {
        let label = PhaseDisplay.label(phase)
        let current = editor.projectState?.nextPhaseName
        let failure = editor.phaseApprovalReadiness.artifact.readFailure ?? .unavailable
        let unreadable = "\(failure.message) Use Repair to recover it before continuing."
        let message = status == .paused ? pause?.explanation ?? PhaseStartPresentation.message(phase)
            : status == .notStarted ? PhaseStartPresentation.message(phase)
            : status == .unreadable ? unreadable
            : current.map { "Starts after \(PhaseDisplay.label($0)) is approved." } ?? "The production plan is complete."
        return WorkspaceStateView(title: status == .paused ? "\(label) is paused"
            : status == .notStarted ? "\(label) is next"
            : status == .unreadable ? "\(label) can't be read" : "\(label) has not started",
            message: message, systemImage: status == .unreadable ? "exclamationmark.triangle" : status == .paused ? status.symbol : "doc") {
                if status == .upcoming, let current {
                    Button("Go to \(PhaseDisplay.label(current))", systemImage: "arrow.right") { editor.revealReviewSurface(for: current) }
                        .buttonStyle(.capsule(.secondary, size: .regular))
                        .reviewAcceptanceProbe("production.phase.go-current")
                }
            }
            .reviewAcceptanceProbe("production.phase.empty", text: message)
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

/// How the Production dock and the step's content share the height of the pane.
struct ProductionDockHeights: Equatable {
    let maximum: CGFloat
    let decision: CGFloat

    static func resolve(contentHeight: CGFloat, scale: CGFloat, owner: AgentSurfaceState.DockOwner, writesNote: Bool,
                        hostDecisionPending: Bool, showsPlaceholder: Bool, reviewsImages: Bool, viewsImage: Bool) -> Self {
        let shared = contentHeight * (viewsImage
            ? AppTheme.Layout.productionDockImageViewerFraction : AppTheme.Layout.productionDockMaximumFraction)
        // A note is written while looking at the step's content, such as a rendered camera, so it never takes more than half.
        let keepsContent = writesNote && !showsPlaceholder
        let needsDecisionHeight = !keepsContent && ((owner == .dialog && !reviewsImages) || owner == .gateApproval
            || (!hostDecisionPending && (writesNote || showsPlaceholder)))
        // A question or an approval is answered by looking at the step's content, so that keeps more than its title.
        let surfaceMinimum = owner == .dialog || owner == .gateApproval
            ? AppTheme.ComponentSize.productionArtifactMinHeight : AppTheme.Layout.productionSurfaceMinimumHeight
        let maximum = needsDecisionHeight ? max(shared, contentHeight - surfaceMinimum * scale) : shared
        // Image review shares the pane with the viewer, and the phase's own note stands alone: neither has a status row.
        let statusRow = reviewsImages ? AppTheme.Spacing.xs : writesNote && !hostDecisionPending ? AppTheme.Spacing.none
            : AppTheme.Layout.productionDockStatusLineHeight * scale + AppTheme.Spacing.sm
        let insets = AppTheme.Spacing.md * 2 + AppTheme.Spacing.xs + statusRow
        let available = max(AppTheme.Spacing.none, maximum - insets)
        // A question takes up to half of the area, so the step's content stays in view; a small window keeps the card's own limit.
        let decision = owner == .dialog
            ? min(available, max(shared - insets, AppTheme.ComponentSize.agentDecisionMaxHeight * scale)) : available
        return Self(maximum: maximum, decision: decision)
    }
}

extension ProductionCenterContent {
    /// Whether a state message replaces the surface of the current phase. An empty Treatment keeps its own surface,
    /// because that is where the user hands the writing to the AI; Render Review starts from its inputs.
    static func replacesSurface(phase: String?, status: PipelinePhasePresentation?, tab: CockpitTab, showsPackSurface: Bool) -> Bool {
        guard phase != "brief" else { return false }
        switch status {
        case .unreadable: return true
        case .notStarted:
            guard !showsPackSurface else { return true }
            return !((phase == "treatment" && tab == .treatment) || (phase == "render_review" && tab == .renderReview))
        default: return false
        }
    }
}

extension EditorViewModel {
    /// The running check of the current phase will end in its Start question.
    func expectsPhaseStart(_ phase: String) -> Bool {
        phase == projectState?.nextPhaseName && phaseApprovalReadiness.expectsStart(of: phase)
            && !generationBatchCoordinator.hasResults(phase: phase, projectID: projectId)
    }

    /// The selected phase while its own surface is shown in Production; a tab opened from elsewhere names itself.
    var shownProductionPhase: String? {
        guard let phase = productionSelectedPhase else { return nil }
        switch PipelineSurfaceRouting.route(for: phase, contract: uiContract,
            availablePackSurfaces: availableCockpitPackSurfaces)?.destination {
        case .tab(let tab): return cockpitPackSurfaceID == nil && cockpitTab == tab ? phase : nil
        case .pack(let id, _): return cockpitPackSurfaceID == id ? phase : nil
        case nil: return cockpitPackSurfaceID == nil && cockpitTab == .pipeline ? phase : nil
        }
    }

    /// An approval offers to open its review surface unless that surface is the one shown.
    func offersReviewSurface(for phase: String) -> Bool {
        workspaceFocus != .production || shownProductionPhase != phase
    }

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
