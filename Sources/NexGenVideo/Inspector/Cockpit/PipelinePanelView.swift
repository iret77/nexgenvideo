import SwiftUI
import NexGenEngine

enum PipelineApprovalControl {
    static func isEnabled(
        approvalReady: Bool,
        controlsAvailable: Bool,
        gateWriting: Bool,
        pipelineIsRunning: Bool,
        hostDecisionPending: Bool
    ) -> Bool {
        approvalReady
            && controlsAvailable
            && !gateWriting
            && !pipelineIsRunning
            && !hostDecisionPending
    }
}

enum PipelineSurfaceRouting {
    enum Destination: Equatable {
        case tab(CockpitTab)
        case pack(id: String, title: String)
    }

    struct Route: Equatable {
        let icon: String
        let taskClass: String
        let destination: Destination

        var destinationLabel: String {
            switch destination {
            case .tab(let tab): tab.displayName
            case .pack(_, let title): title
            }
        }
    }

    static let belowCurrentPhase = "below the current phase"
    static let decisionLocationSentence = String(localized: "Respond in Production, below the current phase.")

    /// Where the agent tells the user to answer an approval: the Production workspace's decision dock.
    static var agentApprovalSurface: String {
        "\(EditorViewModel.WorkspaceFocus.production.label) · decision \(belowCurrentPhase)"
    }

    /// The title of the Production pane that `revealReviewSurface` opens for a phase.
    static func reviewPaneTitle(for phase: String) -> String { PhaseDisplay.label(phase) }

    /// Where the agent and the approval card tell the user to review a phase.
    static func agentReviewSurface(for phase: String) -> String {
        "\(EditorViewModel.WorkspaceFocus.production.label) · \(reviewPaneTitle(for: phase))"
    }

    static func route(
        for phase: String,
        contract: ContractData?,
        availablePackSurfaces: [CockpitSurfaceData]
    ) -> Route? {
        guard let entry = contract?.phases[phase] else { return nil }
        if let surface = availablePackSurfaces.first(where: { $0.phase == phase }) {
            return Route(
                icon: surface.symbol,
                taskClass: entry.taskClass,
                destination: .pack(id: surface.id, title: surface.displayName)
            )
        }
        if contract?.cockpitSurfaces.contains(where: { $0.phase == phase }) == true { return nil }
        return switch entry.surface {
        case "review": reviewRoute(for: phase, taskClass: entry.taskClass)
        case "prose": Route(icon: "text.cursor", taskClass: entry.taskClass,
            destination: .tab(phase == "script" ? .script : phase == "treatment" ? .treatment : .story))
        case "choice": choiceRoute(for: phase, taskClass: entry.taskClass)
        default: nil
        }
    }

    private static func choiceRoute(for phase: String, taskClass: String) -> Route? {
        switch phase {
        case "project_init": Route(icon: "doc", taskClass: taskClass, destination: .tab(.project))
        case "production_design": Route(icon: "paintpalette", taskClass: taskClass, destination: .tab(.productionDesign))
        case "shot_planning": Route(icon: "list.bullet.rectangle", taskClass: taskClass, destination: .tab(.shotPlanning))
        case "render": Route(icon: "film", taskClass: taskClass, destination: .tab(.review))
        default: nil
        }
    }

    private static func reviewRoute(for phase: String, taskClass: String) -> Route? {
        switch phase {
        case "script":
            Route(icon: "doc.text", taskClass: taskClass, destination: .tab(.script))
        case "storyboard":
            Route(icon: "eye", taskClass: taskClass, destination: .tab(.storyboard))
        case "shot_planning":
            Route(icon: "list.bullet.rectangle", taskClass: taskClass, destination: .tab(.shotPlanning))
        case "bible":
            Route(icon: "eye", taskClass: taskClass, destination: .tab(.bible))
        case "shotlist":
            Route(icon: "eye", taskClass: taskClass, destination: .tab(.shotlist))
        case "render_review":
            Route(icon: "checklist", taskClass: taskClass, destination: .tab(.renderReview))
        case "sanity", "frames", "render":
            Route(icon: "eye", taskClass: taskClass, destination: .tab(.review))
        default:
            choiceRoute(for: phase, taskClass: taskClass)
        }
    }
}

// Pipeline cockpit panel: the project's phase gates as a vertical checklist, with the next open phase
// highlighted and gate mutations routed through NativeGateWriter.

enum PipelinePanelPresentation { case overview, sidebar, dock }

struct PipelinePanelView: View {
    /// The acceptance id of the one Start production action (ProductionStartView in the workspace center).
    /// The id keeps its historical name because recorded evidence and drivers match it.
    static let startProductionProbeID = "pipeline.overview.dock.start"

    var presentation: PipelinePanelPresentation = .overview
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var interfaceScale

    private enum LoadState: Equatable {
        case idle
        case loading
        case loaded(ProjectStateData?)
        case failed(CockpitError)
    }

    @State private var state: LoadState = .idle
    /// Guards against a stale reload result overwriting a newer one when the project changes mid-flight.
    @State private var loadToken = 0
    /// True while a gate mutation (approve / needs-revision / rewind) is being written + reloaded.
    @State private var gateWriting = false
    @State private var dataRoot: URL?
    @State private var loadedRoot: URL?
    private var sharedReadiness: PhaseApprovalReadinessModel { editor.phaseApprovalReadiness }
    private var readinessRevision: Int? { sharedReadiness.revision }
    private var approvalPhase: String? { sharedReadiness.phase }
    private var approvalReadiness: NativeGateApprovalReadiness { sharedReadiness.approval }
    private var mutationReadiness: PhaseControlReadiness { sharedReadiness.mutation }
    private var settledReadiness: PhaseDockReadiness? { sharedReadiness.settled }
    @State private var pendingRewind: RewindRequest?
    @State private var showsReadinessDiagnostics = false

    private struct RewindRequest {
        let home: URL
        let revision: Int
        let phase: String
        let affected: [String]
        let gatesSHA256: String
    }

    /// A user-safe error plus an agent-only diagnostic for click-time races or write failures.
    @State private var gateError: GateErrorState?

    private struct GateErrorState: Equatable {
        let message: String
        let diagnostic: String
    }

    private var runningPhase: String? {
        guard let dataRoot else { return nil }
        return editor.pipelinePhaseRunCoordinator.runningPhase(
            projectRoot: dataRoot
        )
    }

    private var activeGenerationPhase: String? {
        let coordinator = editor.generationBatchCoordinator
        return coordinator.snapshots.first { $0.batch.id == coordinator.activeBatchID }?.batch.payload.phase
    }

    private var workIsRunning: Bool {
        runningPhase != nil || editor.agentService.isStreaming
            || editor.agentService.currentSpendRun != nil || editor.generationBatchCoordinator.activeBatchID != nil
    }

    private var nativeEdit: String? {
        dataRoot.flatMap { editor.pipelinePhaseRunCoordinator.activeMutation(projectRoot: $0) }
    }

    // Native edits are short host operations: the dock shows them as settling instead of removing its controls.
    private var phaseWorkIsRunning: Bool {
        (runningPhase != nil && nativeEdit == nil) || editor.agentService.isStreaming
            || editor.agentService.currentSpendRun != nil || editor.generationBatchCoordinator.activeBatchID != nil
    }

    private func dockLayout(for phase: String) -> PhaseDockLayout {
        let current = PhaseDockReadiness(phase: approvalPhase,
            mutation: nativeEdit.map(PhaseControlReadiness.busy) ?? mutationReadiness, approval: approvalReadiness, artifact: sharedReadiness.artifact)
        return PhaseDockLayout.resolve(phase: phase, current: current, settled: settledReadiness, saving: gateWriting)
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: presentation == .dock ? nil : .infinity, alignment: .top)
        .background { acceptanceProbe("root") }
        .task(id: editor.projectURL) { await load(keepsShownWorkflow: true) }
        // Re-read when the engine state changes (e.g. production just started) — projectURL is unchanged
        // then, so without this the panel would keep showing the stale "Start production" state.
        .onChange(of: editor.engineStateRevision) { _, revision in
            Task { await load(showProgress: false, revision: revision) }
        }
        .onChange(of: editor.projectURL) { _, _ in
            pendingRewind = nil
            gateError = nil
            sharedReadiness.reset()
        }
        .onChange(of: approvalPhase == "render" ? editor.timeline : nil) { _, _ in refreshApprovalReadiness() }
        .onChange(of: approvalPhase == "render" ? editor.mediaAssets.map(\.url) : nil) { _, _ in refreshApprovalReadiness() }
        .onChange(of: runningPhase) { _, _ in refreshApprovalReadiness() }
        .onChange(of: editor.agentService.isStreaming) { _, _ in refreshApprovalReadiness() }
        .confirmationDialog("Rewind pipeline?", isPresented: Binding(
            get: { pendingRewind != nil }, set: { if !$0 { pendingRewind = nil } }
        ), presenting: pendingRewind) { request in
            Button("Rewind to \(PhaseDisplay.label(request.phase))", role: .destructive) {
                confirmRevision(request, needsRevision: false)
            }
            if presentation == .dock {
                Button("Needs revision", role: .destructive) {
                    confirmRevision(request, needsRevision: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            let reset = "Reset approvals for \(request.affected.map(PhaseDisplay.label).joined(separator: ", ")). Existing media, takes and timeline clips remain in the project."
            Text(presentation == .dock ? reset + " Choose Needs revision to also flag \(PhaseDisplay.label(request.phase)) for changes." : reset)
        }

    }

    private func requestRevision(of phase: String, in data: ProjectStateData) {
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home),
              let index = data.phases.firstIndex(where: { $0.phase == phase }),
              let hash = try? FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.gatesFile, in: root)) else {
            gateError = GateErrorState(message: "Couldn't read the approvals. Try again.", diagnostic: "Missing phase or gate state.")
            return
        }
        pendingRewind = RewindRequest(home: home, revision: editor.engineStateRevision,
            phase: phase, affected: data.phases[index...].map(\.phase), gatesSHA256: hash)
    }

    private func confirmRevision(_ request: RewindRequest, needsRevision: Bool) {
        guard editor.workingRoot == request.home, editor.engineStateRevision == request.revision,
              let root = DataRootResolver.dataRoot(of: request.home),
              (try? FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.gatesFile, in: root))) == request.gatesSHA256,
              !workIsRunning, !hasHostDecision,
              presentation != .dock || (editor.shownProductionPhase == request.phase
                && editor.projectState?.phases.first(where: { $0.phase == request.phase })?.approved == true) else {
            gateError = GateErrorState(message: "The pipeline changed. Review the rewind again.", diagnostic: "Rewind confirmation no longer matches the project revision.")
            return
        }
        apply(failureMessage: "Couldn't revise the phase. Try again.") { home in
            guard home == request.home,
                  try FileDigest.sha256(of: PipelineLayout.url(PipelineLayout.gatesFile, in: root)) == request.gatesSHA256 else { throw NativeGateWriter.WriteError.notInitialized }
            let decision = editor.agentService.nativeGateDecision(phase: request.phase,
                action: .rewind(gatesSHA256: request.gatesSHA256, phases: request.affected))
            if needsRevision {
                try await markNeedsRevision(request.phase, in: home)
            } else {
                try NativeGateWriter.rewind(projectDir: home, targetPhase: request.phase,
                    declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
                    declaredProductionContract: editor.declaredProductionContract,
                    executionCoordinator: editor.pipelinePhaseRunCoordinator)
            }
            if let decision {
                editor.agentService.recordGateDecision(decision, state: .rewound,
                    note: needsRevision ? "Marked for revision by the user." : "Reopened by the user.")
            }
        }
    }

    private func markNeedsRevision(_ phase: String, in home: URL) async throws {
        try await NativeGateWriter.setState(projectDir: home, phase: phase, state: .needsRevision,
            declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract, editor: editor,
            executionCoordinator: editor.pipelinePhaseRunCoordinator)
    }

    private var hostsQuestion: Bool {
        AgentSurfaceState.resolve(.init(
            hasSpendApproval: editor.agentService.pendingSpendApproval != nil || editor.generationBatchCoordinator.pending != nil,
            hasGateApproval: editor.agentService.pendingGateApproval != nil,
            hasDialog: editor.agentService.pendingDialog != nil)).dockOwner == .dialog
    }

    private var hasHostDecision: Bool {
        editor.agentService.isComposerBlocked || editor.generationBatchCoordinator.pending != nil
    }

    private var loadedData: ProjectStateData? {
        if case .loaded(let data) = state { return data }
        return nil
    }

    // Unapplied Brief edits are answered in place of the Brief's own approval.
    private func briefEditsCommand(for phase: String?) -> String? {
        guard phase == "brief", !hasHostDecision || (editor.agentService.pendingGateApproval?.phase == "brief"
            && editor.agentService.pendingSpendApproval == nil && editor.generationBatchCoordinator.pending == nil) else { return nil }
        return editor.pendingBriefEdits
    }

    @ViewBuilder
    private var content: some View {
        if presentation == .dock && hasHostDecision && briefEditsCommand(for: loadedData?.nextPhaseName) == nil {
            decisionDock
        } else {
            switch state {
            case .idle, .loading:
                centeredProgress()
            case .failed(let error):
                if presentation == .dock && error == .notInitialized {
                    bootstrapDock
                } else if presentation == .sidebar {
                    CockpitStateView.empty(icon: "list.bullet.rectangle", title: "Workflow",
                        message: error == .notInitialized && (editor.productionStarting || !editor.hasProductionPipeline)
                            ? sidebarSetupMessage : error.message)
                } else {
                    CockpitStateView.error(error, title: "Couldn't load the pipeline",
                        subject: "the pipeline", activePack: InstalledPack.named(editor.activePluginName),
                        startProduction: { editor.startProduction() }, isStarting: editor.productionStarting,
                        hasProduction: editor.hasProductionPipeline) { Task { await load() } }
                }
            case .loaded(nil):
                if presentation == .dock { bootstrapDock }
                else if presentation == .sidebar {
                    CockpitStateView.empty(icon: "list.bullet.rectangle", title: "Workflow", message: sidebarSetupMessage)
                } else {
                    CockpitStateView.empty(icon: "list.bullet.rectangle", title: editor.productionStarting ? "Setting up production…" : "No pipeline yet",
                        message: editor.productionStarting ? "The workflow will appear when setup is complete." : "Start production to prepare this project's workflow.")
                }
            case .loaded(.some(let data)):
                switch presentation {
                case .overview: loadedBody(data)
                case .sidebar: workflowSidebar(data)
                case .dock:
                    if data.phases.isEmpty && data.confirmedIdentityRecovery == nil { bootstrapDock }
                    else { phaseDock(data) }
                }
            }
        }
    }

    // The sidebar only reports the workflow's absence; starting production is the workspace's one action.
    private var sidebarSetupMessage: String {
        editor.productionStarting
            ? String(localized: "The workflow appears here when setup is complete.")
            : String(localized: "The workflow appears here after production starts.")
    }

    private var bootstrapDock: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Production")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            if editor.productionStarting {
                HStack(spacing: AppTheme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Setting up production…")
                }
            } else if editor.projectURL == nil {
                Text("Open a project to start production.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            } else if editor.hasProductionPipeline {
                Text("The existing workflow could not be loaded.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Button("Retry") { Task { await load() } }
                    .buttonStyle(.inlineAction(.neutral))
            } else {
                // Start production lives in the workspace center; the dock never offers a competing action.
                Text("Start production above to prepare this project's workflow.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Background.raisedColor)
    }

    @ViewBuilder
    private func workflowSidebar(_ data: ProjectStateData) -> some View {
        let statuses = data.phases.map { editor.phasePresentation(of: $0, current: data.nextPhaseName) }
        let summary = WorkflowProgressSummary.resolve(statuses: statuses,
            currentIndex: data.phases.firstIndex { $0.phase == data.nextPhaseName }, hostDecisionPending: hasHostDecision)
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                WorkflowProgressHeader(summary: summary)
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .padding(.bottom, AppTheme.Spacing.smMd)
                ForEach(Array(data.phases.enumerated()), id: \.element.id) { index, phase in
                    workflowRow(phase, status: statuses[index])
                }
            }
            .padding(AppTheme.Spacing.sm)
        }
    }

    // One line per phase: its glyph and name; only the current or a blocked phase adds a word.
    private func workflowRow(_ phase: ProjectPhase, status: PipelinePhasePresentation) -> some View {
        let hasSurface = PipelineSurfaceRouting.route(for: phase.phase, contract: editor.uiContract,
            availablePackSurfaces: editor.availableCockpitPackSurfaces) != nil
        let selected = editor.productionSelectedPhase == phase.phase
        let word = status.rowWord(phase: phase.phase)
        return Button { selectPhase(phase.phase) } label: {
            HStack(spacing: AppTheme.Spacing.smMd) {
                PhaseStatusGlyph(state: status.glyphState, label: status.chipText)
                Text(PhaseDisplay.label(phase.phase))
                    .interfaceFont(size: AppTheme.Typography.ui,
                                   weight: selected ? AppTheme.FontWeight.semibold : AppTheme.FontWeight.medium)
                    .foregroundStyle(status == .upcoming ? AppTheme.Text.secondaryColor : AppTheme.Text.primaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: AppTheme.Spacing.sm)
                // The glyph carries the state's colour; the word and the row stay neutral (#1344).
                if let word {
                    Text(word)
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize()
                }
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? editor.projectPalette.accent.opacity(AppTheme.Opacity.subtle) : AppTheme.Background.clearColor,
                        in: RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .contentShape(Rectangle())
        }
        .buttonStyle(.inlineAction(.neutral))
        .disabled(!hasSurface)
        .accessibilityLabel("\(PhaseDisplay.label(phase.phase)), \(status.chipText)")
        .background { acceptanceProbe("select.\(phase.phase)", text: status.label) }
    }

    private func selectPhase(_ phase: String) {
        editor.revealReviewSurface(for: phase)
    }

    @ViewBuilder
    private func phaseDock(_ data: ProjectStateData) -> some View {
        let hasDecision = hasHostDecision
        let selected = hasDecision ? data.nextPhaseName : (editor.productionSelectedPhase ?? data.nextPhaseName)
        let phase = data.phases.first { $0.phase == selected }
        let awaitsApproval = editor.agentService.pendingGateApproval != nil
            || (!hasDecision && !phaseWorkIsRunning && phase?.phase == data.nextPhaseName
                && approvalPhase == phase?.phase && approvalReadiness.isReady)
        dockBand(awaitsApproval: awaitsApproval) {
            if let phase {
                let isCurrent = phase.phase == data.nextPhaseName
                let layout = dockLayout(for: phase.phase)
                let status = editor.phasePresentation(of: phase, current: data.nextPhaseName)
                let generating = activeGenerationPhase == phase.phase && editor.generationBatchCoordinator.activeBatchID != nil
                let hostOwned = hasDecision || data.confirmedIdentityRecovery != nil || generating
                let changes = editor.decisionNoteDraft(phase: phase.phase, action: .changes)
                let direction = editor.decisionNoteDraft(phase: phase.phase, action: .direction)
                let draft = direction.isOpen ? direction : changes
                if let command = briefEditsCommand(for: phase.phase) {
                    BriefEditsDecision(command: command)
                } else if draft.isOpen && !hostOwned && isCurrent {
                    DecisionNoteEditor(draft: draft, phaseLabel: editor.decisionPhaseLabel(phase.phase),
                        currentBase: editor.decisionBase(phase: phase.phase), blockingReason: editor.agentService.newWorkBlockReason,
                        primaryTitle: draft.action == .direction && status == .unreadable ? "Repair with direction" : nil,
                        cancel: { draft.isOpen = false }, submit: { await editor.submitDecisionNote(draft) })
                } else if !hostOwned && isCurrent && editor.agentService.currentSpendRun == nil {
                    PhaseDockCurrentPhaseView(phase: phase.phase, status: status, layout: layout,
                        activity: gateWriting ? nil : activityDescription(for: phase.phase),
                        showsActions: !phaseWorkIsRunning,
                        approveEnabled: approvalIsEnabled(for: phase.phase, isNext: true, runningPhase: runningPhase),
                        controlsReady: mutationReadiness.isReady, checkInFlight: sharedReadiness.isRefreshing,
                        showsDiagnostics: $showsReadinessDiagnostics,
                        approve: { approve(phase) }, continuePhase: { continuePhase(phase.phase) },
                        retry: { refreshApprovalReadiness(force: true) },
                        requestChanges: { changes.open(base: editor.decisionBase(phase: phase.phase)) },
                        addDirection: { direction.open(base: editor.decisionBase(phase: phase.phase)) },
                        versionedLabel: editor.decisionPhaseLabel(phase.phase),
                        postponed: editor.agentService.approvalWasPostponed(phase: phase.phase, dataRoot: dataRoot),
                        sendBlockReason: editor.agentService.newWorkBlockReason)
                } else if !hostOwned && !isCurrent && phase.approved {
                    PhaseDockRevisionView(phase: phase.phase, status: status, layout: revisionLayout,
                        reviseEnabled: !gateWriting && !workIsRunning && mutationReadiness.isReady,
                        checkInFlight: sharedReadiness.isRefreshing,
                        revise: { requestRevision(of: phase.phase, in: data) },
                        retry: { refreshApprovalReadiness(force: true) })
                } else {
                    // The phase's state shows in the workflow and the header; the dock holds only what needs the user.
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        if let recovery = data.confirmedIdentityRecovery {
                            ScrollView { confirmedIdentityRecoveryCard(recovery) }
                                .frame(maxHeight: AppTheme.ComponentSize.agentDecisionMaxHeight)
                        } else if generating, let batchID = editor.generationBatchCoordinator.activeBatchID {
                            GenerationBatchProgressView(editor: editor, batchID: batchID)
                        } else if isCurrent, let run = editor.agentService.currentSpendRun {
                            Label("\(run.actionLabel) · \(run.modelName)", systemImage: "sparkles")
                                .interfaceFont(size: AppTheme.Typography.ui)
                            Text("The result will appear here for review.")
                                .interfaceFont(size: AppTheme.Typography.metadata)
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        } else if let current = data.nextPhaseName {
                            upcomingPhaseRow(current: current)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { acceptanceProbe("dock.status", text: status.label) }
                }
            }
            if phase == nil {
                if let recovery = data.confirmedIdentityRecovery {
                    ScrollView { confirmedIdentityRecoveryCard(recovery) }
                        .frame(maxHeight: AppTheme.ComponentSize.agentDecisionMaxHeight)
                } else {
                    Text(data.isComplete ? "All phases are approved." : "Select a phase to review its result.")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
        }
    }

    // The open decision has one place in the dock, whether or not the phases are loaded yet: a load finishing behind it
    // must not rebuild the card, move its actions or take its input focus while the user answers.
    private var decisionDock: some View {
        let phase = loadedData.flatMap { data in data.phases.first { $0.phase == data.nextPhaseName } }
        return dockBand(awaitsApproval: editor.agentService.pendingGateApproval != nil) {
            AgentPanelView(presentation: .decision)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if let phase {
                        acceptanceProbe("dock.status", text: editor.phasePresentation(of: phase, current: phase.phase).label)
                    }
                }
        }
    }

    private func dockBand<Content: View>(awaitsApproval: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            content()
            if let gateError { gateErrorBanner(gateError) }
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            acceptanceProbe("dock.readiness", enabled: loadedData != nil && !sharedReadiness.isRefreshing
                && mutationReadiness.isReady && runningPhase == nil
                && readinessRevision == editor.engineStateRevision, text: readinessRevision.map(String.init))
        }
        // An open question leads the step on the workspace surface; other decisions keep the raised dock band.
        .background(hostsQuestion ? AppTheme.Background.clearColor : AppTheme.Background.raisedColor)
        .overlay(alignment: .top) {
            if awaitsApproval {
                Rectangle().fill(AppTheme.Status.warningColor).frame(height: AppTheme.BorderWidth.medium)
            }
        }
    }

    // A phase after the current one: the status line and the direct way to the step that comes first.
    private func upcomingPhaseRow(current: String) -> some View {
        WrapLayout(spacing: AppTheme.Spacing.sm) {
            Text("Complete \(PhaseDisplay.label(current)) before starting this phase.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if PipelineSurfaceRouting.route(for: current, contract: editor.uiContract,
                availablePackSurfaces: editor.availableCockpitPackSurfaces) != nil {
                Button("Go to \(PhaseDisplay.label(current))") { selectPhase(current) }
                    .buttonStyle(.capsule(.secondary, size: .regular))
            }
        }
    }

    private var revisionLayout: PhaseDockRevisionLayout {
        if gateWriting { return PhaseDockRevisionLayout(reason: PhaseDockReadiness.savingMessage) }
        if phaseWorkIsRunning {
            return PhaseDockRevisionLayout(reason: "Wait for the current operation to finish before revising this phase.")
        }
        return .resolve(mutation: nativeEdit.map(PhaseControlReadiness.busy) ?? mutationReadiness,
                        settled: settledReadiness?.mutation)
    }

    private func continuePhase(_ phase: String) {
        editor.continueProductionPhase(phase, diagnostic: approvalReadiness.blocker, approvable: approvalReadiness.isReady)
    }

    @ViewBuilder
    private func loadedBody(_ data: ProjectStateData) -> some View {
        let activeRunningPhase = runningPhase
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                summaryHeader(data)
                if let gateError {
                    gateErrorBanner(gateError)
                }
                if let recovery = data.confirmedIdentityRecovery {
                    confirmedIdentityRecoveryCard(recovery)
                }
                if data.phases.isEmpty {
                    CockpitStateView.empty(icon: "list.bullet.rectangle", title: "No phases",
                                           message: "This project has no defined phases.")
                } else {
                    VStack(spacing: AppTheme.Spacing.none) {
                        ForEach(Array(data.phases.enumerated()), id: \.element.id) { index, phase in
                            phaseRow(phase, isNext: phase.phase == data.nextPhaseName,
                                     isLast: index == data.phases.count - 1,
                                     runningPhase: activeRunningPhase)
                        }
                    }
                    .padding(AppTheme.Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                            .fill(AppTheme.Background.raisedColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                            .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
                    )
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func summaryHeader(_ data: ProjectStateData) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(data.isComplete ? "All phases complete" : "\(data.currentApprovalCount) of \(data.phases.count) approvals current")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
            if let runningPhase {
                Text("Running: \(PhaseDisplay.label(runningPhase)). Approval and rewind are unavailable until it finishes.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            } else if let next = data.nextPhaseName {
                Text("Current step: \(PhaseDisplay.label(next))")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                Text(nextActionDescription(for: next))
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProgressView(value: data.progress)
                .tint(AppTheme.Status.successColor)
                .accessibilityLabel("Current phase approvals")
                .accessibilityValue("\(data.currentApprovalCount) of \(data.phases.count)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func confirmedIdentityRecoveryCard(
        _ recovery: ConfirmedIdentityRecoveryData
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Label(
                "Recover identity references",
                systemImage: "exclamationmark.triangle.fill"
            )
            .interfaceFont(
                size: AppTheme.Typography.ui,
                weight: AppTheme.FontWeight.semibold
            )
            .foregroundStyle(AppTheme.Status.warningColor)
            Text(
                "Legacy staging records changed upstream lineage. Recovery separates valid exact-hash proofs from confirmed intake and audits rejected references."
            )
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                ForEach(recovery.affectedTargets, id: \.self) { path in
                    Text(path)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .monospaced()
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .textSelection(.enabled)
                }
            }
            if !recovery.discardedTargets.isEmpty {
                Text("Altered or unsupported proofs to discard")
                    .interfaceFont(
                        size: AppTheme.Typography.metadata,
                        weight: AppTheme.FontWeight.semibold
                    )
                    .foregroundStyle(AppTheme.Status.warningColor)
                ForEach(recovery.discardedTargets, id: \.self) { path in
                    Text(path)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .monospaced()
                        .foregroundStyle(AppTheme.Status.warningColor)
                        .textSelection(.enabled)
                }
            }
            if let blocker = recovery.blocker {
                Text(blocker)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Recover provenance") {
                apply(
                    failureMessage: "Couldn't recover identity-reference provenance."
                ) { project in
                    _ = try await ConfirmedIdentityProvenanceRecovery.recover(
                        editor: editor,
                        projectDir: project
                    )
                }
            }
            .buttonStyle(.inlineAction(.approval))
            .disabled(
                !recovery.eligible || gateWriting || workIsRunning
            )
            .help(
                recovery.eligible
                    ? "Separate legacy staging proofs without changing gate states"
                    : "Resolve the reported blocker before recovery"
            )
            Text(
                "Recovery does not reapprove phases. Real upstream edits still require Rewind."
            )
            .interfaceFont(size: AppTheme.Typography.metadata)
            .foregroundStyle(AppTheme.Text.mutedColor)
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(
                    AppTheme.Status.warningColor.opacity(
                        AppTheme.Opacity.faint
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(
                    AppTheme.Status.warningColor.opacity(
                        AppTheme.Opacity.muted
                    ),
                    lineWidth: AppTheme.BorderWidth.hairline
                )
        )
    }

    private func nextActionDescription(for phase: String) -> String {
        (gateWriting ? nil : activityDescription(for: phase)) ?? dockLayout(for: phase).message
    }

    private func activityDescription(for phase: String) -> String? {
        if runningPhase == phase { return "AI is working on \(PhaseDisplay.label(phase)). The result will appear here for review." }
        if let failure = editor.agentService.currentPipelineRepairFailure {
            return failure.kind == .unrequestedRevision
                ? "Revision paused. The agent asked to revise approved work without new direction. Continue in the decision below."
                : "Planning paused after repeated attempts without progress. Retry in the decision below."
        }
        if let dialog = editor.agentService.pendingDialog {
            return "Complete ‘\(dialog.title)’ in the decision below."
        }
        if editor.agentService.pendingSpendApproval != nil { return "Choose whether to generate the requested result." }
        if editor.generationBatchCoordinator.pending != nil { return "Choose whether to generate the requested results." }
        if editor.agentService.pendingGateApproval != nil { return "Review the phase decision below." }
        if editor.agentService.isComposerBlocked { return "Your input is needed in the decision below." }
        if editor.agentService.currentTaskPhase == phase { return "AI is working on \(PhaseDisplay.label(phase)). The result will appear here for review." }
        return nil
    }

    private func approvalIsEnabled(for phase: String, isNext: Bool, runningPhase: String?) -> Bool {
        PipelineApprovalControl.isEnabled(
            approvalReady: isNext && approvalPhase == phase && approvalReadiness.isReady,
            controlsAvailable: mutationReadiness.isReady,
            gateWriting: gateWriting,
            pipelineIsRunning: workIsRunning,
            hostDecisionPending: editor.agentService.isComposerBlocked

        )
    }

    @ViewBuilder
    private func phaseRow(
        _ phase: ProjectPhase,
        isNext: Bool,
        isLast: Bool,
        runningPhase: String?
    ) -> some View {
        let isRunning = runningPhase == phase.phase
        let pipelineIsRunning = workIsRunning
        let hostDecisionPending = editor.agentService.isComposerBlocked
        let readiness = isNext && approvalPhase == phase.phase
            ? approvalReadiness
            : .blocked("This phase is not current.")
        let approvalEnabled = approvalIsEnabled(for: phase.phase, isNext: isNext, runningPhase: runningPhase)
        let actionHeight = (AppTheme.Control.compactHeight + AppTheme.Spacing.xs) * interfaceScale
        let actions = Group {
            surfaceIcon(for: phase.phase)
                .frame(minWidth: AppTheme.ComponentSize.pipelineSurfaceMinWidth * interfaceScale,
                       minHeight: actionHeight, alignment: .leading)
            Group {
                if isNext && !isRunning {
                    approveButton(phase, enabled: approvalEnabled)
                } else {
                    AppTheme.Background.clearColor
                        .frame(height: AppTheme.Control.compactHeight * interfaceScale)
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
            .frame(minWidth: AppTheme.ComponentSize.pipelineApprovalMinWidth * interfaceScale,
                   minHeight: actionHeight)
            phaseStatus(phase, isCurrent: isNext, isRunning: isRunning || (editor.agentService.currentTaskPhase == phase.phase), awaitingApproval: isNext && readiness.isReady)
                .frame(width: AppTheme.Control.iconTarget * interfaceScale)
                .frame(minHeight: actionHeight)
            gateMenu(
                phase,
                isNext: isNext,
                canApprove: approvalEnabled,
                controlsAvailable: mutationReadiness.isReady && !hostDecisionPending,
                pipelineIsRunning: pipelineIsRunning
            )
            .frame(width: AppTheme.IconSize.md)
            .frame(minHeight: actionHeight)
        }
        VStack(spacing: AppTheme.Spacing.none) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    phaseIdentity(phase, isNext: isNext)
                        .fixedSize(horizontal: true, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: AppTheme.Spacing.sm) { actions }
                        .fixedSize(horizontal: true, vertical: true)
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    phaseIdentity(phase, isNext: isNext)
                    WrapLayout(spacing: AppTheme.Spacing.sm) { actions }
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.smMd)
            .frame(minHeight: AppTheme.ComponentSize.pipelineRowMinHeight)
            .background { acceptanceProbe("row.\(phase.phase)") }
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(isNext
                          ? editor.projectPalette.accent.opacity(AppTheme.Opacity.subtle)
                          : AppTheme.Background.clearColor)
            )
            if !isLast {
                Rectangle()
                    .fill(AppTheme.Border.subtleColor)
                    .frame(height: AppTheme.BorderWidth.hairline)
                    .padding(.horizontal, AppTheme.Spacing.sm)
            }
        }
    }

    private func phaseIdentity(_ phase: ProjectPhase, isNext: Bool) -> some View {
        Text(PhaseDisplay.label(phase.phase))
            .interfaceFont(size: AppTheme.Typography.ui,
                           weight: isNext ? AppTheme.FontWeight.semibold : AppTheme.FontWeight.medium)
            .foregroundStyle(isNext ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .background { acceptanceProbe("phase.\(phase.phase)", text: PhaseDisplay.label(phase.phase)) }
    }

    private func acceptanceProbe(_ part: String, enabled: Bool? = nil, text: String? = nil) -> some View {
        acceptanceProbe(id: "pipeline.overview.\(part)", enabled: enabled, text: text)
    }

    private func acceptanceProbe(id: String, enabled: Bool? = nil, text: String? = nil) -> some View {
        PipelineAcceptanceProbe(id: id, enabled: enabled, text: text)
    }

    private func approveButton(_ phase: ProjectPhase, enabled: Bool) -> some View {
        PhaseApproveButton(phase: phase.phase, enabled: enabled) { approve(phase) }
    }

    private func approve(_ phase: ProjectPhase) {
        guard editor.pendingBriefEdits == nil || phase.phase != "brief" else { return }
        let decision = editor.agentService.nativeGateDecision(phase: phase.phase)
        apply(failureMessage: "\(PhaseDisplay.label(phase.phase)) isn't ready for approval yet.") {
            try await NativeGateWriter.approve(
                projectDir: $0,
                phase: phase.phase,
                declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding,
                declaredProductionContract: editor.declaredProductionContract,
                editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator
            )
            if let decision { editor.agentService.recordGateDecision(decision, state: .approved, note: nil) }
        }
    }

    /// Direct gate controls (docs/UI_UX_CONCEPT.md §4) — approve / send back / rewind, wired to the
    /// in-process engine (NativeGateWriter), no agent round-trip. State-aware so the actions match where
    /// the phase sits: a FUTURE phase (not reached) offers nothing; the ACTIVE (next) phase can be
    /// approved; a COMPLETED phase can be sent back or rewound to. A future phase can't be approved
    /// out of order or "rewound to" — that would be meaningless.
    @ViewBuilder
    private func gateMenu(
        _ phase: ProjectPhase,
        isNext: Bool,
        canApprove: Bool,
        controlsAvailable: Bool,
        pipelineIsRunning: Bool
    ) -> some View {
        // The first not-yet-approved phase is the frontier: everything before it is done, it is active,
        // everything after is in the future.
        let isFuture = !phase.approved && !isNext
        Menu {
            // Only the active (next) phase is approvable — no approving out of order.
            Button("Approve") {
                apply(
                    failureMessage: "\(PhaseDisplay.label(phase.phase)) isn't ready for approval yet."
                ) {
                    try await NativeGateWriter.approve(
                        projectDir: $0,
                        phase: phase.phase,
                        declaredPack: editor.declaredPluginName,
                        declaredBinding: editor.declaredPluginBinding,
                        declaredProductionContract: editor.declaredProductionContract,
                        editor: editor, executionCoordinator: editor.pipelinePhaseRunCoordinator
                    )
                }
            }
            .disabled(!isNext || !canApprove || pipelineIsRunning)
            // Only a completed phase can be sent back for revision.
            Button("Needs revision") {
                apply(
                    failureMessage: "Couldn't update \(PhaseDisplay.label(phase.phase)). Try again."
                ) {
                    try await markNeedsRevision(phase.phase, in: $0)
                }
            }
            .disabled(!phase.approved || !controlsAvailable)
            Divider() // app-theme: native-menu-divider
            // Rewind to a phase already reached (active or completed) — never to the future.
            Button("Rewind to here…", role: .destructive) {
                guard case .loaded(.some(let data)) = state else { return }
                requestRevision(of: phase.phase, in: data)
            }
            .disabled(isFuture || !controlsAvailable)
        } label: {
            Image(systemName: "ellipsis.circle")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.mutedColor)
        }
        .accessibilityLabel("Actions for \(PhaseDisplay.label(phase.phase))")
        .background { acceptanceProbe("actions.\(phase.phase)", enabled: !gateWriting && !isFuture && !pipelineIsRunning && controlsAvailable) }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // A borderless Menu overrides its label's foreground style with the control tint.
        .tint(AppTheme.Text.mutedColor)
        .fixedSize()
        .disabled(
            gateWriting || isFuture || pipelineIsRunning || !controlsAvailable
        )
        .help(
            pipelineIsRunning
                ? "A pipeline phase is still running"
                : (!controlsAvailable
                    ? "Pipeline gate controls are unavailable"
                    : (isFuture
                        ? "Not reached yet — approve earlier phases first"
                        : "Gate: approve, send back for revision, or rewind the pipeline to this phase"))
        )
    }

    /// Run a gate mutation against the project dir, then reload this panel and the shared engine state.
    private func apply(
        failureMessage: String,
        _ write: @escaping @MainActor (URL) async throws -> Void
    ) {
        guard !gateWriting else { return }
        guard let mutationID = editor.agentService.beginNativeGateMutation() else {
            gateError = GateErrorState(
                message: "Resolve the open decision first.",
                diagnostic: "A host-owned decision already controls the Agent composer."
            )
            return
        }
        guard let dir = editor.workingRoot else {
            editor.agentService.endNativeGateMutation(mutationID)
            gateError = GateErrorState(
                message: "No project is open.",
                diagnostic: "No open project to update."
            )
            return
        }
        gateWriting = true
        Task { @MainActor in
            defer {
                editor.agentService.endNativeGateMutation(mutationID)
                gateWriting = false
            }
            do {
                try await write(dir)
                gateError = nil
                if editor.workingRoot == dir {
                    editor.onPipelineChanged?()
                }
            } catch {
                gateError = GateErrorState(
                    message: failureMessage,
                    diagnostic: error.localizedDescription
                )
            }
            await editor.refreshEngineState()
            if editor.workingRoot == dir {
                await load(showProgress: false)
            }
        }
    }

    /// Dismissible user-safe feedback for the rare race where a ready control becomes blocked on click.
    private func gateErrorBanner(_ error: GateErrorState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Status.errorColor)
            Text(error.message)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AppTheme.Spacing.sm)
            Button {
                if editor.agentService.newWorkBlockReason == nil,
                   editor.agentService.send(text: "Resolve this pipeline gate failure before requesting approval again: \(error.diagnostic)",
                    mentions: [], hidden: true) { gateError = nil }
            } label: {
                Text("Ask the agent")
            }
            .buttonStyle(.inlineAction(.pack))
            .help("Hand this refusal to the agent so it can resolve it")
            .disabled(editor.agentService.newWorkBlockReason != nil)
            if let reason = editor.agentService.newWorkBlockReason {
                Text(reason).interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Text.secondaryColor)
            }
            Button { gateError = nil } label: {
                Image(systemName: "xmark")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(AppTheme.Status.errorColor.opacity(AppTheme.Opacity.faint))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Status.errorColor.opacity(AppTheme.Opacity.muted), lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    @ViewBuilder
    /// The route to a phase's artifact. It carries a visible LABEL, not just an icon: this is the only
    /// way to read what a gate is about to approve, and a bare glyph made it unfindable in the field.
    /// A tooltip doesn't fix that — it appears on hover, so you must already suspect the control exists.
    private func surfaceIcon(for phase: String) -> some View {
        if let route = PipelineSurfaceRouting.route(
            for: phase,
            contract: editor.uiContract,
            availablePackSurfaces: editor.availableCockpitPackSurfaces
        ) {
            let isEnabled = true
            Button {
                editor.revealReviewSurface(for: phase)
            } label: {
                ActionLabel(title: route.destinationLabel, systemImage: route.icon,
                    acceptanceTextIdentifier: "pipeline.overview.surfaceText.\(phase)")
                    .background {
                        acceptanceProbe("surface.\(phase)", enabled: isEnabled, text: route.destinationLabel)
                    }
            }
            .buttonStyle(.inlineAction(.neutral))
            .disabled(!isEnabled)
            .help(isEnabled
                  ? "Open \(route.destinationLabel)"
                  : "Tasks are available for the current step")
        }
    }

    private func phaseStatus(_ phase: ProjectPhase, isCurrent: Bool, isRunning: Bool, awaitingApproval: Bool) -> some View {
        let status = editor.phasePresentation(of: phase, current: editor.projectState?.nextPhaseName)
        let label = status.label
        let symbol = status.symbol
        let color = isRunning ? editor.projectPalette.accent
            : phase.approvalCurrent ? AppTheme.Status.successColor
            : phase.approved ? AppTheme.Status.warningColor
            : phase.state == "needs_revision" ? AppTheme.Status.errorColor : AppTheme.Text.mutedColor
        let help = phase.approved && !phase.approvalCurrent
            ? "Approval outdated. Recover reported identity provenance or rewind to this phase."
            : phase.notes.map { "\(label): \($0)" } ?? label
        return Image(systemName: symbol)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(color)
            .accessibilityLabel(label)
            .help(help)
    }

    private func centeredProgress() -> some View {
        VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refreshApprovalReadiness(force: Bool = false) {
        // The shared check serves every panel; only a loaded panel knows the current phase.
        guard case .loaded(let data) = state, let data, editor.workingRoot != nil else { return }
        sharedReadiness.refresh(phase: data.nextPhaseName, editor: editor, force: force)
    }

    // A reappearing panel keeps this project's shown workflow while it refreshes instead of blanking its rows.
    private func load(showProgress: Bool = true, keepsShownWorkflow: Bool = false, revision: Int? = nil) async {
        if ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] != nil {
            dataRoot = nil
            loadedRoot = nil
            state = .loaded(editor.projectState)
            return
        }
        guard let dir = editor.workingRoot else {
            dataRoot = nil
            loadedRoot = nil
            state = .failed(.noProject)
            return
        }
        let root = DataRootResolver.dataRoot(of: dir)
        let showsThisProject: Bool
        if keepsShownWorkflow, case .loaded = state { showsThisProject = loadedRoot == root } else { showsThisProject = false }
        dataRoot = root
        loadToken += 1
        let token = loadToken
        if showProgress, !showsThisProject {
            state = .loading
        }
        let declaration = ProjectPackGate.MutationDeclaration(packName: editor.declaredPluginName,
            binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract)
        let result: Result<ProjectStateData?, CockpitError>
        if let revision, let shared = editor.revisionProjectState, shared.revision == revision,
           revision == editor.engineStateRevision, shared.root == dir, shared.declaration == declaration {
            result = shared.result
        } else {
            result = await CockpitDataService.projectState(projectDir: dir, declaration: declaration)
        }
        guard token == loadToken else { return }
        switch result {
        case .success(let data):
            loadedRoot = root
            state = .loaded(data)
            if presentation == .sidebar, editor.productionSelectedPhase == nil, let phase = data?.nextPhaseName {
                selectPhase(phase)
            }
            refreshApprovalReadiness()
        case .failure(let error):
            loadedRoot = nil
            state = .failed(error)
        }
    }
}

enum PhaseControlReadiness: Equatable {
    case checking
    case busy(String)
    case failed(String)
    case ready

    static let failurePrefix = "Phase controls are unavailable."

    init(_ controls: NativeGateControlReadiness) {
        if let operation = controls.activeOperation { self = .busy(operation) }
        else if let reason = controls.mutations.blocker { self = .failed(reason) }
        else { self = .ready }
    }

    var isReady: Bool { self == .ready }

    var isTransient: Bool { self == .checking || isBusy }

    var isBusy: Bool {
        if case .busy = self { return true }
        return false
    }

    var revisionMessage: String? {
        switch self {
        case .ready: nil
        case .checking: "Checking whether this phase can be revised…"
        case .busy: dockMessage
        case .failed: "The saved workflow could not be verified. Retry the check. If it still fails, reopen the project."
        }
    }

    var failure: String? {
        if case .failed(let reason) = self { return reason }
        return nil
    }

    var dockMessage: String? {
        switch self {
        case .ready: nil
        case .checking: "Checking phase readiness…"
        case .busy(let operation): "Wait for \(Self.operationName(operation)) to finish."
        case .failed: Self.failurePrefix + " Open Details for the reason, then retry."
        }
    }

    // Phase jobs and gate writes report phase IDs; native edits report a readable label that stays as written.
    static func operationName(_ label: String) -> String {
        let parts = label.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 1 { return PhaseDisplay.label(label) }
        guard ["Approve", "Rewind"].contains(parts[0]) || PhaseDisplay.knownLabel(parts[1]) != nil else { return label }
        return parts[0] + " " + PhaseDisplay.label(parts[1])
    }
}
