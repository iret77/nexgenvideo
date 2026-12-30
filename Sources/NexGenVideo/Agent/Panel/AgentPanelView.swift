import NexGenEngine
import SwiftUI

struct AgentPanelView: View {
    @Environment(EditorViewModel.self) var editor
    @Environment(\.interfaceScale) private var interfaceScale
    var presentation: AgentPanelPresentation = .tasks
    var replayTranscriptOnly = false
    var onClose: (() -> Void)?

    private static let starterPrompts: [AgentStarterPrompt] = [
        AgentStarterPrompt(
            title: "Develop or revise the project brief",
            systemImage: "doc.text",
            prompt: "Develop or revise this project's brief from the supplied instructions. Use the existing project tools, preserve approved artifacts, and request explicit rewind when phase gates require it.",
            requiresDirection: true
        ),
        AgentStarterPrompt(
            title: "Apply a project change",
            systemImage: "pencil",
            prompt: "Apply the supplied change to this project through its existing tools. Confirm ambiguous targets through a structured dialog, preserve approved artifacts, and obtain required phase and spending approvals.",
            requiresDirection: true
        ),
        AgentStarterPrompt(
            title: "Generate an AI video",
            systemImage: "sparkles",
            prompt: "Generate an AI video from the supplied direction.",
            requiresDirection: true
        ),
        AgentStarterPrompt(
            title: "Generate B-roll",
            systemImage: "film",
            prompt: "Generate B-roll for my timeline. Inspect the current edit, identify sections that would benefit from cutaways, generate suitable B-roll, and place it where it supports the story."
        ),
        AgentStarterPrompt(
            title: "Create a letterbox opening",
            systemImage: "camera.aperture",
            prompt: "Create a cinematic opening for my timeline. Use the first visual clip, animate a subtle letterbox matte with top and bottom crop keyframes, starting from crop to uncrop, and keep the motion restrained and polished."
        ),
        AgentStarterPrompt(
            title: "Add captions to my timeline",
            systemImage: "captions.bubble",
            prompt: "Add captions to my timeline. Transcribe spoken audio in timeline clips, build readable caption phrases on word boundaries, and place them as text clips aligned to the edit."
        ),
        AgentStarterPrompt(
            title: "Create a voiceover",
            systemImage: "waveform",
            prompt: "Create a voiceover for my timeline. Draft concise narration for the current edit, generate the voiceover, and add it to an audio track aligned with the timeline."
        ),
        AgentStarterPrompt(
            title: "Generate music and sync to my timeline",
            systemImage: "music.note",
            prompt: "Score my timeline with music. Inspect the edit's mood and pacing, generate music for the full timeline, and place it on an audio track aligned to the edit."
        ),
        AgentStarterPrompt(
            title: "Organize my media into structured folders",
            systemImage: "folder",
            prompt: "Inspect my media and use propose_media_organization to prepare a selectable plan for folder paths and display names. Wait for native approval before any change.",
            mediaOrganization: true
        ),
    ]

    private var service: AgentService { editor.agentService }

    private var pendingGateIsBlockedByPhaseRun: Bool {
        _ = editor.activityPhaseSnapshot
        guard let root = service.pendingGateApproval?.dataRoot else {
            return false
        }
        return editor.pipelinePhaseRunCoordinator.runningPhase(
            projectRoot: root
        ) != nil
    }

    private var canSend: Bool {
        // A pending dialog card (or spend / gate approval) owns the input — the composer is locked, so
        // neither the Send button, Return-to-send, nor submit() may fire a stale draft past the card.
        !service.isComposerBlocked &&
        !service.isStreaming &&
        service.canStream &&
        (service.pendingFunction.map { !$0.requiresDirection || AgentService.hasWorkOrderDirection(service.draft, mentions: service.mentions) }
            ?? false)
    }

    @ViewBuilder var body: some View {
        if replayTranscriptOnly {
            diagnosticReplayTranscript
        } else {
            panelContents
        }
    }

    private var panelContents: some View {
        let items = service.transcript.taskItems
        return VStack(spacing: AppTheme.Spacing.none) {
            if presentation == .activity {
                taskHeader
                activityPanel(items: items)
            } else {
                if presentation != .decision {
                    taskHeader
                    statusRegion(items: items)
                }
                if surfaceState.dockOwner != .composer && surfaceState.dockOwner != .backendRecovery {
                    composerDock.layoutPriority(2)
                }
                if presentation != .decision {
                    taskResult(items: items)
                    if surfaceState.dockOwner == .composer || surfaceState.dockOwner == .backendRecovery {
                        composerDock.layoutPriority(2)
                    }
                    GenerationBatchScrolledList(editor: editor)
                }
            }
        }
        // A zero minimum keeps an overflowing panel anchored at the header instead of pushing the live status above it.
        .frame(minHeight: presentation == .decision ? nil : AppTheme.Spacing.none,
               maxHeight: presentation == .decision ? nil : CGFloat.infinity, alignment: .top)
        .reviewAcceptanceProbe("agent.panel")
        .sheet(isPresented: $showDecisionHistory) {
            AgentDecisionHistoryView(messages: service.messages)
        }
        .sheet(isPresented: $showDiagnostics) { diagnosticTranscript }
        .onAppear {
            guard presentation != .decision else { return }
            refreshDiscoveredPlugins()
            service.refreshBackendStatus()
        }
        // A pack activating AFTER the panel appeared (project open, Start production) must swap the
        // generic starters for the pack's own — otherwise the chips stay stale-generic.
        .onChange(of: editor.activePluginName) { _, _ in refreshDiscoveredPlugins() }
        // The project state loads ASYNCHRONOUSLY after the panel appears — and again after every gate
        // approval. Without this the chip is built while progress is still unknown and then never
        // updated, so a reopened project keeps offering "start" for the rest of the session.
        .onChange(of: packProgress) { _, _ in refreshDiscoveredPlugins() }
        .onChange(of: hangContext, initial: true) { _, context in
            guard presentation != .decision else { return }
            MainThreadHangWatchdog.shared.update(context: context)
            HangDiagnosticRecorder.shared.record(.context, values: [
                context.isStreaming ? 1 : 0, context.hasDialog ? 1 : 0,
                context.hasGateApproval ? 1 : 0, context.hasSpendApproval ? 1 : 0,
            ])
            service.captureDiagnosticTranscript()
        }
        .onChange(of: surfaceState.dockOwner) { previous, current in
            if previous != .composer, current == .composer {
                service.restoreComposerFocus()
            }
        }
        .onDisappear {
            if presentation != .decision { MainThreadHangWatchdog.shared.resetContext() }
        }
    }

    private func refreshDiscoveredPlugins() {
        // Installed ≠ active: chips and launcher surface only the project's ACTIVE pack. Native pack
        // starters are plain-text prompts, so they work under either backend (no runtime gate).
        // The pack gets the project's real progress so a reopened, half-finished project is offered
        // "continue with <phase>" instead of a chip that restarts it.
        discoveredPlugins = PluginCommandCatalog.discover(progress: packProgress)
            .filter { $0.name == editor.activePluginName }
    }

    private var packProgress: PackProgress {
        guard let state = editor.projectState else { return .untouched }
        return PackProgress(
            nextPhase: state.nextPhaseName,
            approvedPhases: state.phases.filter(\.approved).count,
            totalPhases: state.phases.count
        )
    }

    private var hangContext: MainThreadHangContext {
        let execution = editor.activityPhaseSnapshot
        return MainThreadHangContext(
            surface: "agentTranscript",
            phase: execution?.phase ?? editor.projectState?.nextPhaseName,
            stage: execution?.stageID,
            isStreaming: service.isStreaming,
            hasDialog: service.pendingDialog != nil,
            hasGateApproval: service.pendingGateApproval != nil,
            hasSpendApproval: service.pendingSpendApproval != nil
                || editor.generationBatchCoordinator.pending != nil
                || service.currentSpendRun != nil
        )
    }

    private var surfaceState: AgentSurfaceState {
        AgentSurfaceState.resolve(.current(editor: editor))
    }

    private var outdatedApprovalPhases: [String] {
        (editor.projectState?.phases ?? [])
            .filter { $0.approved && !$0.approvalCurrent }
            .map { PhaseDisplay.label($0.phase) }
    }

    private var liveStatus: AgentLiveStatus {
        let notices = editor.generationBatchCoordinator.activityNotices(projectID: editor.projectId)
        let input = AgentSurfaceState.Input.current(editor: editor)
        // The activity panel links to an open decision with its own card instead of describing where it is.
        let attention = presentation == .activity && WorkbenchActivityState.hasUsableDecision(input)
            ? nil
            : WorkbenchActivityState.attentionDetail(input,
                batchPaused: notices.contains { $0.needsAttention }, decisionLocation: decisionLocation)
        if surfaceState.statusOwner == .ready || surfaceState.statusOwner == .hostFollowUp {
            let batches = editor.generationBatchCoordinator
            if let pause = notices.last(where: { $0.pause != nil })?.pause {
                return AgentLiveStatus(state: .waiting, title: String(localized: "Generation paused"),
                    detail: pause.explanation + " " + String(localized: "Decide in Production or in Generation batches below."))
            }
            if !notices.isEmpty || batches.activityError != nil {
                return AgentLiveStatus(state: notices.contains { $0.needsAttention } ? .waiting : .failed,
                    title: notices.contains { $0.refused }
                        ? String(localized: "Refused by the provider's content check") : "Generation needs attention",
                    detail: "Review Generation batches below. Dismissing an activity alert keeps the job and its results unchanged.")
            }
        }

        switch surfaceState.statusOwner {
        case .repairPaused:
            guard let failure = service.currentPipelineRepairFailure else {
                return AgentLiveStatus(state: .ready, title: "No task running")
            }
            return failure.kind == .unrequestedRevision
                ? AgentLiveStatus(state: .waiting, title: "Revision paused",
                    detail: "The agent asked to revise approved work again without new direction. Choose how to continue below.")
                : AgentLiveStatus(state: .failed, title: "Planning needs repair",
                    detail: "Repeated attempts stopped. Review the recovery action below.")
        case .approvalOutdated:
            let phases = outdatedApprovalPhases
            let affected: String? = phases.isEmpty ? nil : phases.count == 1
                ? String(localized: "Affected phase: \(phases[0]).")
                : String(localized: "Affected phases: \(phases.joined(separator: ", ")).")
            return AgentLiveStatus(state: .waiting, title: String(localized: "Approval outdated"),
                detail: [affected, String(localized: "An approved artifact no longer matches its approval. Check Production for the next step.")]
                    .compactMap { $0 }.joined(separator: " "))
        case .spendRun:
            guard let run = service.currentSpendRun else {
                return AgentLiveStatus(state: .working, title: "Generation in progress")
            }
            return AgentLiveStatus(
                state: .working,
                title: run.cancellationRequested
                    ? "Cancelling generation"
                    : "Generation in progress",
                detail: [attention, "\(run.actionLabel) · \(run.modelName) via \(run.providerName)"].compactMap { $0 }.joined(separator: " · "),
                canCancel: true,
                cancellationRequested: run.cancellationRequested,
                stopLabel: String(localized: "Stop generation")
            )
        case .batchRun:
            let coordinator = editor.generationBatchCoordinator
            let hasQueued = coordinator.snapshots.first { $0.batch.id == coordinator.activeBatchID }?
                .journal.executions.contains { $0.state == .queued } == true
            // The activity card counts the batch itself and explains Stop in its help.
            let explanation: String? = presentation == .activity ? nil : hasQueued
                ? String(localized: "Stop requests that have not been submitted. Accepted provider jobs continue.")
                : String(localized: "No queued requests remain. Accepted provider jobs continue; results appear in Generation batches.")
            let detail = [attention, explanation].compactMap { $0 }.joined(separator: " · ")
            return AgentLiveStatus(state: .working, title: String(localized: "Generation batch in progress"),
                detail: detail.isEmpty ? nil : detail,
                canCancel: hasQueued, stopLabel: String(localized: "Stop remaining requests"))
        case .decisionWorking:
            return AgentLiveStatus(state: .working,
                title: surfaceState.dockOwner == .gateApproval
                    ? String(localized: "Recording approval") : String(localized: "Preparing generation options"))
        case .phaseRun:
            guard let snapshot = editor.activityPhaseSnapshot, snapshot.isRunning else {
                return AgentLiveStatus(state: .working, title: "Finishing the current phase",
                    detail: "Approval is unavailable until this operation finishes.", canCancel: service.isStreaming,
                    stopLabel: String(localized: "Stop agent"))
            }
            let presentation = PipelinePhaseProgressPresentation(
                stageID: snapshot.stageID
            )
            let count = AgentStageProgress(completed: snapshot.completedUnitCount, total: snapshot.totalUnitCount)
                .map { " · \($0.label)" } ?? ""
            let stopping = service.isStreaming ? " · The phase operation continues if you stop the agent." : ""
            return AgentLiveStatus(
                state: .working,
                title: taskActivity.title,
                detail: pendingGateIsBlockedByPhaseRun
                    ? "\(presentation.title)\(count) · Approval is unavailable until this operation finishes.\(stopping)"
                    : "\(presentation.title)\(count)\(stopping)",
                canCancel: service.isStreaming,
                stopLabel: String(localized: "Stop agent")
            )
        case .phaseFailure:
            return AgentLiveStatus(
                state: .failed,
                title: editor.activityPhaseSnapshot.map { "\(PhaseDisplay.label($0.phase)) failed" } ?? "Phase failed"
            )
        case .actionRequired:
            if surfaceState.dockOwner == .gateApproval, let gate = service.pendingGateApproval {
                return AgentLiveStatus(state: .waiting, title: gate.isRewind ? "Revision requested: \(gate.phaseLabel)" : "\(gate.phaseLabel): approval requested",
                    detail: decisionLocation)
            }
            return AgentLiveStatus(state: .waiting,
                title: surfaceState.dockOwner == .spendApproval ? "Generation approval requested" : "Your response is needed",
                detail: decisionLocation)
        case .storyChoice:
            return AgentLiveStatus(state: .waiting, title: String(localized: "Choose the story material"),
                detail: String(localized: "The AI continues after your choice in the Brief."))
        case .hostFollowUp:
            return AgentLiveStatus(state: .ready, title: "Agent continuation pending")
        case .stream:
            return AgentLiveStatus(state: .working,
                title: AgentTaskActivityPresentation.runningTitle(task: service.currentTaskActivity) { phase in
                    editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
                        .map { PhaseArtifactReadState.hasDocument(phase: phase, dataRoot: $0) } == true
                },
                detail: AgentActivityEvent.shownStep(service.activityEvents), canCancel: true)
        case .turnFailure:
            return service.agentIsUnresponsive
                ? AgentLiveStatus(state: .failed, title: String(localized: "Agent stopped responding"), canCancel: true, isAnnounced: true)
                : AgentLiveStatus(state: .failed, title: String(localized: "Agent request failed"), isAnnounced: service.turnFailure != nil)
        case .backendChecking:
            return AgentLiveStatus(state: .working, title: "Checking Agent")
        case .backendUnavailable:
            return AgentLiveStatus(state: .unavailable, title: "Agent unavailable")
        case .ready:
            let detail = [service.stoppedAgent ? String(localized: "Submitted provider jobs may continue.") : nil,
                editor.hasProductionPipeline && presentation != .activity
                    ? String(localized: "No approval request is open. Check Production for the next step.") : nil]
                .compactMap { $0 }.joined(separator: " ")
            return AgentLiveStatus(state: .ready,
                title: service.stoppedAgent ? String(localized: "Agent stopped") : String(localized: "No task running"),
                detail: detail.isEmpty ? nil : detail)
        }
    }

    private var taskActivity: AgentTaskActivityPresentation {
        if service.isStreaming {
            return AgentTaskActivityPresentation(task: service.currentTaskActivity)
        }
        return AgentTaskActivityPresentation(messages: [], phase: editor.activityPhaseSnapshot?.phase)
    }

    private var decisionLocation: String {
        presentation == .activity
            ? PipelineSurfaceRouting.decisionLocationSentence
            : String(localized: "Respond in the decision area.")
    }

    /// The phase an open gate or spend approval belongs to.
    private var decisionPhase: String? {
        switch surfaceState.dockOwner {
        case .gateApproval: service.pendingGateApproval?.phase
        case .spendApproval: editor.generationBatchCoordinator.pending?.payload.phase ?? service.pendingSpendPhase
        default: nil
        }
    }

    private func openProduction() {
        let phase: String?
        switch surfaceState.dockOwner {
        case .gateApproval:
            phase = decisionPhase
        case .spendApproval:
            phase = editor.pendingGenerationResultPhase
        default:
            phase = editor.projectState?.nextPhaseName
        }
        if let phase {
            editor.revealReviewSurface(for: phase)
        } else {
            editor.revealCockpit(.pipeline)
        }
        editor.showsAgentActivity = false
        editor.theaterActive = false
        editor.maximizedPanel = nil
    }

    @ViewBuilder private var pipelineRepairRecovery: some View {
        if let failure = service.currentPipelineRepairFailure {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if failure.kind == .unrequestedRevision {
                    Label("Revision paused", systemImage: "arrow.uturn.backward.circle")
                    Text("The agent asked to revise approved work again without new direction from you. All approvals are kept.")
                    Text(failure.origin.chatSessionID == nil
                        ? "Allow the connected agent one more revision request. It still needs your approval."
                        : "Continue keeps every approval. Afterwards, tell the agent what should change if you want a revision.")
                } else {
                    Label("Planning paused after repeated attempts without progress", systemImage: "exclamationmark.triangle")
                    Text("Existing artifacts are preserved. Retry planning with the current project and tool definitions; no new generation is authorized.")
                    if failure.origin.chatSessionID == nil {
                        Text("Allow the connected agent to resubmit its corrected plan. This does not start a new in-app task.")
                    }
                }
                Button(repairActionTitle(failure)) { service.retryPipelineRepair() }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .disabled(service.isStreaming)
                DisclosureSection("Diagnostic details") {
                    Text(failure.detail).textSelection(.enabled)
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .fixedSize(horizontal: false, vertical: true)
            .padding(AppTheme.Spacing.mdLg)
        }
    }

    private func repairActionTitle(_ failure: AgentService.PipelineRepairFailure) -> String {
        switch (failure.kind, failure.origin.chatSessionID == nil) {
        case (.unrequestedRevision, true): "Allow one more revision request"
        case (.unrequestedRevision, false): "Continue without revision"
        case (.repeatedAttempts, true): "Allow connected agent to retry"
        case (.repeatedAttempts, false): "Retry planning"
        }
    }

    @ViewBuilder private var workTimeSummary: some View {
        let time = service.currentWorkTime.flatMap { $0.isEmpty ? nil : $0 }
        let usage = service.currentTokenUsage
        if time != nil || usage != nil {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                if let time {
                    DisclosureSection("Work time \(Self.clock(time.turnSeconds + time.providerSeconds + time.waitingSeconds))\(usage.map { " · " + Self.tokens($0.promptTokens + $0.outputTokens) + " tokens" } ?? "")") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            Text("Agent \(Self.clock(time.agentSeconds))")
                            Text("Tools \(Self.clock(time.toolSeconds))")
                            Text("Provider generation \(Self.clock(time.providerSeconds))")
                            Text("Waiting for you \(Self.clock(time.waitingSeconds))")
                            Text("Failed attempts \(time.failedAttempts)")
                            if let usage { Text(Self.tokenSummary(usage)) }
                        }
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if time == nil, let usage {
                    DisclosureSection("Usage · \(Self.tokens(usage.promptTokens + usage.outputTokens)) tokens") {
                        Text(Self.tokenSummary(usage))
                    }
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .padding(.horizontal, AppTheme.Spacing.mdLg)
            .padding(.bottom, AppTheme.Spacing.sm)
        }
    }

    private static func clock(_ seconds: Double) -> String {
        AgentActivityTiming.clock(Int(seconds.rounded()))
    }

    private static func tokenSummary(_ usage: AgentTokenUsage) -> LocalizedStringKey {
        let share = (usage.cacheReadShare ?? 0).formatted(.percent.precision(.fractionLength(0)))
        return "Tokens \(tokens(usage.inputTokens)) in · \(tokens(usage.outputTokens)) out · \(tokens(usage.cacheCreationInputTokens)) cache write · \(tokens(usage.cacheReadInputTokens)) cache read (\(share))"
    }

    private static func tokens(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName))
    }

    @ViewBuilder private func activityProgress(inCard: Bool) -> some View {
        if surfaceState.statusOwner == .spendRun, let run = service.currentSpendRun {
            AgentActivityProgressView(timing: .init(startedAt: run.startedAt, lastEventAt: nil,
                providerConfirmedAt: run.providerConfirmedAt), work: .provider,
                completed: 0, total: 0,
                events: [AgentActivityEvent(at: run.startedAt, label: "Requested \(run.modelName) via \(run.providerName)")],
                inCard: inCard)
        } else if surfaceState.statusOwner == .batchRun, let batch = activeBatchSnapshot {
            let id = batch.batch.id
            let progress = AgentBatchProgress(states: batch.journal.executions.map(\.state), phase: batch.batch.payload.phase,
                modalities: batch.batch.payload.items.map(\.package.payload.modality))
            AgentActivityProgressView(timing: .init(startedAt: batch.journal.approvedAt,
                lastEventAt: editor.generationBatchCoordinator.lastProgressAt[id],
                providerConfirmedAt: editor.generationBatchCoordinator.providerConfirmedAt[id]), work: .provider,
                completed: progress?.finished ?? 0,
                total: progress?.total ?? 0,
                scope: "generations in this batch",
                countLabel: progress?.label,
                events: batch.journal.executions.enumerated().map {
                    AgentActivityEvent(at: nil, label: "Generation \($0.offset + 1): \($0.element.state.rawValue)")
                },
                inCard: inCard)
        } else if surfaceState.statusOwner == .phaseRun,
           let run = editor.activityPhaseSnapshot, run.isRunning {
            AgentActivityProgressView(timing: .init(startedAt: run.startedAt, lastEventAt: run.lastEventAt), work: .host,
                completed: run.completedUnitCount, total: run.totalUnitCount,
                countLabel: AgentStageProgress(completed: run.completedUnitCount, total: run.totalUnitCount)?.label,
                events: [AgentActivityEvent(at: run.startedAt, label: "\(PhaseDisplay.label(run.phase)) started")]
                    + run.stageEvents.map { AgentActivityEvent(at: $0.at, label: PipelinePhaseProgressPresentation(stageID: $0.stageID).title) },
                inCard: inCard)
        } else if surfaceState.statusOwner == .stream,
                  service.activitySessionID == service.currentSessionId, let start = service.activityStartedAt {
            AgentActivityProgressView(timing: .init(startedAt: start, lastEventAt: service.activityLastEventAt,
                lifeSignAt: service.activityLifeSignAt), work: .agent,
                completed: 0, total: 0, events: service.activityEvents, inCard: inCard)
        }
    }

    private var statusOwnerIsRunning: Bool {
        switch surfaceState.statusOwner {
        case .spendRun, .batchRun, .decisionWorking, .phaseRun, .stream: true
        default: false
        }
    }

    private var taskHeader: some View {
        HStack {
            Text(presentation == .activity ? "AI activity" : "Tasks")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            Spacer(minLength: AppTheme.Spacing.sm)
            utilityButton(iconOnly: onClose != nil)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .interfaceFont(size: AppTheme.Typography.ui)
                }
                .buttonStyle(.capsule(.secondary, size: .regular))
                .accessibilityLabel("Close AI activity")
                .help("Close AI activity and return to Inspector")
                .reviewAcceptanceProbe("production.activity.close")
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .panelHeaderBar()
        .popover(isPresented: Binding(get: { presentation != .activity && editor.agentConversationHistoryPresented },
            set: { editor.agentConversationHistoryPresented = $0 })) {
            sessionHistory
        }
    }

    // Panel-level siblings: approval sign, title and actions keep full height; the status scroll and transcript share the rest.
    @ViewBuilder private func statusRegion(items: [AgentTranscriptItem]) -> some View {
        let status = liveStatus
        let reservesTranscript = transcriptMinHeight(hasItems: !items.isEmpty) > AppTheme.Spacing.none
        let minHeight = statusMinHeight(detail: status.detail)
        PhaseSpendApprovalIndicator(editor: editor)
        AgentLiveStatusView(
            status: status,
            onCancel: { editor.stopRunningAgentWork() },
            onOpenPipeline: editor.hasProductionPipeline && editor.workspaceFocus != .production
                ? { openProduction() } : nil
        )
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                AgentLiveStatusDetailView(detail: status.detail)
                if service.isStreaming, let hint = taskActivity.expectedResult {
                    AgentActivityHint(systemImage: "scope", text: hint)
                        .modifier(AgentStatusTextColumn())
                }
                Group {
                    activityProgress(inCard: false)
                    PhaseSpendApprovalRunsView(editor: editor)
                    workTimeSummary
                    WrapLayout(spacing: AppTheme.Spacing.xs) { taskHistoryButtons }
                        .padding(.horizontal, AppTheme.Spacing.mdLg)
                        .padding(.bottom, AppTheme.Spacing.md)
                }
                .modifier(AgentStatusTextColumn())
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height.isFinite, height >= 0 { statusRegionHeight = height }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Keeps the detail's first line; beside a decision dock it yields before the dock, never into the transcript minimum.
        .frame(minHeight: minHeight, maxHeight: statusRegionHeight ?? (reservesTranscript ? minHeight : nil))
        .layoutPriority(reservesTranscript ? 1 : 0)
        statusDivider
    }

    private func statusMinHeight(detail: String?) -> CGFloat {
        guard let detail, !detail.isEmpty else { return AppTheme.Spacing.none }
        let firstLine = AppTheme.Typography.lineHeight(AppTheme.Typography.ui, scale: interfaceScale)
        return min(firstLine, statusRegionHeight ?? firstLine)
    }

    private var statusDivider: some View {
        Rectangle()
            .fill(AppTheme.Border.subtleColor)
            .frame(height: AppTheme.BorderWidth.hairline)
    }

    // MARK: AI activity panel

    private var selectedActivityTab: AgentActivityTab {
        AgentActivityTab.selected(stored: activityTab, sessionsPresented: editor.agentConversationHistoryPresented)
    }

    private func selectActivityTab(_ tab: AgentActivityTab) {
        activityTab = tab
        editor.agentConversationHistoryPresented = tab == .sessions
    }

    private var activityLayout: AgentActivityLayout {
        AgentActivityLayout.resolve(
            statusOwner: surfaceState.statusOwner,
            hasUsableDecision: WorkbenchActivityState.hasUsableDecision(.current(editor: editor)),
            phaseRunIsLive: editor.activityPhaseSnapshot?.isRunning == true,
            isInProduction: editor.workspaceFocus == .production
        )
    }

    private var decisionPrompt: AgentDecisionPrompt? {
        guard var prompt = AgentDecisionPrompt.resolve(dockOwner: surfaceState.dockOwner,
            gateIsRewind: service.pendingGateApproval?.isRewind == true, phase: decisionPhase) else { return nil }
        if let gate = service.pendingGateApproval, surfaceState.dockOwner == .gateApproval {
            let version = DecisionHistoryProjection.versionSuffix(gate.artifactFingerprint?.path)
            prompt.requestTitle = gate.isRewind ? String(localized: "Reopen \(gate.phaseLabel)?")
                : String(localized: "Approve \(gate.phaseLabel)\(version)?")
            prompt.requestDetail = gate.reopenSummary ?? gate.notes ?? String(localized: "Review the phase in Production, then approve it to continue.")
        } else if let dialog = service.pendingDialog, surfaceState.dockOwner == .dialog {
            prompt.requestTitle = dialog.title
            prompt.requestDetail = dialog.intro ?? String(localized: "Answer the question in Production.")
        }
        return prompt
    }

    private var activityNextPhase: AgentNextPhase? {
        let snapshot = editor.activityPhaseSnapshot
        var failedPhase: String?
        if case .failed? = snapshot?.status { failedPhase = snapshot?.phase }
        let usableDecision = WorkbenchActivityState.hasUsableDecision(.current(editor: editor))
        let phases = editor.projectState?.phases ?? []
        return AgentNextPhase.resolve(
            nextPhase: editor.projectState?.nextPhaseName,
            runningPhase: snapshot?.isRunning == true ? snapshot?.phase : nil,
            failedPhase: failedPhase,
            decisionPhase: usableDecision ? decisionPhase : nil,
            taskPhase: service.isStreaming ? service.currentTaskPhase : nil,
            revisionPhases: Set(phases.filter { $0.state == "needs_revision" }.map(\.phase))
        )
    }

    @ViewBuilder private func activityPanel(items: [AgentTranscriptItem]) -> some View {
        let tab = selectedActivityTab
        AgentActivityTabBar(selection: tab, onSelect: { selectActivityTab($0) })
        statusDivider
        switch tab {
        case .activity:
            activityTabContents(items: items)
        case .decisions:
            if activityLayout.showsDecisionCard, !editor.productionDecisionDockVisible, let prompt = decisionPrompt {
                AgentDecisionCard(prompt: prompt, isLiveStatus: true, onGoToDecision: { openProduction() })
                    .padding(AppTheme.ActivityPanel.cardInset)
            } else if surfaceState.statusOwner == .actionRequired {
                AgentLiveStatusView(status: liveStatus, onCancel: { editor.stopRunningAgentWork() }, onOpenPipeline: nil)
            }
            AgentDecisionHistoryView(messages: service.messages, inline: true,
                phaseOrder: editor.projectState?.phases.map(\.phase) ?? [],
                approvedPhases: Set((editor.projectState?.phases ?? []).filter(\.approved).map(\.phase)),
                phaseGlyphs: Dictionary(uniqueKeysWithValues: (editor.projectState?.phases ?? []).map {
                    ($0.phase, editor.phasePresentation(of: $0, current: editor.projectState?.nextPhaseName).glyphState)
                }),
                currentPhase: editor.projectState?.nextPhaseName,
                onShowModelSettings: { editor.setWorkspaceFocus(.production); editor.cockpitTab = .project })
        case .diagnostics:
            diagnosticsOverview
        case .sessions:
            activitySessions
        }
    }

    // Cards keep their height above the scroll; the scroll holds the last result, the batches and the earlier results.
    @ViewBuilder private func activityTabContents(items: [AgentTranscriptItem]) -> some View {
        let layout = activityLayout
        let status = liveStatus
        let accent = editor.projectPalette.accent
        let running = activityWorkIsRunning
        let states = resultStates
        let results = AgentActivityResults(
            results: service.transcript.finishedResults, workRunning: running)
        PhaseSpendApprovalIndicator(editor: editor)
        let showsDecisionCard = layout.showsDecisionCard && !editor.productionDecisionDockVisible
        if showsDecisionCard || statusOwnerIsRunning {
            VStack(alignment: .leading, spacing: AppTheme.ActivityPanel.cardSpacing) {
                if showsDecisionCard, let prompt = decisionPrompt {
                    AgentDecisionCard(prompt: prompt, isLiveStatus: layout.live == .decision,
                        onGoToDecision: { openProduction() })
                }
                if statusOwnerIsRunning {
                    liveTaskCard(status: status, accent: accent, layout: layout)
                }
            }
            .padding(AppTheme.ActivityPanel.cardInset)
        }
        if !statusOwnerIsRunning, layout.live == .status || (layout.live == .decision && !showsDecisionCard) {
            AgentLiveStatusView(
                status: status,
                onCancel: { editor.stopRunningAgentWork() },
                onOpenPipeline: layout.showsOpenProduction ? { openProduction() } : nil
            )
        }
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                    if !statusOwnerIsRunning, layout.live == .status {
                        AgentLiveStatusDetailView(detail: status.detail)
                    }
                    PhaseSpendApprovalRunsView(editor: editor)
                        .modifier(AgentStatusTextColumn())
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        if let current = results.current {
                            AgentLastResultCard(result: current,
                                glyph: states.glyph(for: current),
                                next: activityNextPhase?.state == .running || activityNextPhase?.state == .inProgress ? nil : activityNextPhase,
                                accent: accent, toolResults: service.transcript.toolResults)
                                .id(current.message.id)
                        }
                        GenerationBatchList(editor: editor, state: $batchListState) { scroll.scrollTo($0, anchor: .top) }
                        if !results.earlier.isEmpty {
                            InspectorSectionLabel(title: String(localized: "Earlier"))
                            ForEach(results.earlier, id: \.message.id) { entry in
                                AgentEarlierResultRow(result: entry,
                                    glyph: states.glyph(for: entry),
                                    toolResults: service.transcript.toolResults)
                                    .id(entry.message.id)
                            }
                        }
                        if results.current == nil, results.earlier.isEmpty, showsTaskChoices(hasItems: !items.isEmpty) { emptyState }
                        ForEach(AgentActivityNotices.trailing(items)) { notice in
                            Text(notice.text).textSelection(.enabled)
                                .interfaceFont(size: AppTheme.Typography.ui)
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                        errorBanner
                    }
                    .padding(AppTheme.ActivityPanel.cardInset)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        switch AgentActivityComposer.resolve(dockOwner: surfaceState.dockOwner) {
        case .input:
            AppDivider()
            activityFooter.layoutPriority(2)
        case .backendRecovery:
            AppDivider()
            backendRecoveryDock.layoutPriority(2)
        }
    }

    private var activityWorkIsRunning: Bool {
        statusOwnerIsRunning || editor.activityPhaseSnapshot?.isRunning == true
    }

    private var activeBatchSnapshot: GenerationBatchStore.Snapshot? {
        let coordinator = editor.generationBatchCoordinator
        guard let id = coordinator.activeBatchID else { return nil }
        return coordinator.snapshots.first { $0.batch.id == id }
    }

    /// The live card of whatever runs now: a phase, a generation batch or run, or the agent's own turn.
    private func liveTaskCard(status: AgentLiveStatus, accent: Color, layout: AgentActivityLayout) -> some View {
        let owner = surfaceState.statusOwner
        let phaseRun = owner == .phaseRun ? editor.activityPhaseSnapshot.flatMap { $0.isRunning ? $0 : nil } : nil
        let batch = owner == .batchRun ? activeBatchSnapshot : nil
        let title = phaseRun.map { PhaseDisplay.label($0.phase) }
            ?? batch?.batch.payload.phase.map(PhaseDisplay.label) ?? status.title
        let detail = phaseRun.map { PipelinePhaseProgressPresentation(stageID: $0.stageID).title } ?? status.detail
        let help: String = switch owner {
        case .phaseRun: String(localized: "Stops the agent. The phase keeps running.")
        case .batchRun: String(localized: "Stops requests that have not been submitted. Accepted provider jobs continue.")
        default: String(localized: "Stops the current task. Submitted provider jobs may continue.")
        }
        return AgentLiveTaskCard(
            title: title,
            detail: detail,
            thumbnails: liveThumbnails(batch),
            stop: status.canCancel ? AgentLiveStop(label: status.stopLabel, isStopping: status.cancellationRequested, help: help,
                action: { editor.stopRunningAgentWork() }) : nil,
            hint: pendingGateIsBlockedByPhaseRun ? String(localized: "Approval opens when this phase finishes") : nil,
            accent: accent,
            onOpenProduction: layout.showsOpenProduction ? { openProduction() } : nil
        ) {
            activityProgress(inCard: true)
        }
    }

    /// The newest images of a running image batch, with a loading tile for the request still being made.
    private func liveThumbnails(_ snapshot: GenerationBatchStore.Snapshot?) -> [AgentLiveThumbnail] {
        guard let snapshot else { return [] }
        let items = snapshot.batch.payload.items
        let executions = snapshot.journal.executions
        guard items.contains(where: { $0.package.payload.modality == ClipType.image.rawValue }) else { return [] }
        let images = executions.filter { $0.state == .complete }.flatMap(\.outputAssetIDs).compactMap { id in
            editor.mediaAssets.first { $0.id == id }.flatMap { editor.mediaViewerImage($0) }
        }
        let imageItems = Set(items.filter { $0.package.payload.modality == ClipType.image.rawValue }.map(\.id))
        let running = executions.first { ($0.state == .submitting || $0.state == .running) && imageItems.contains($0.itemID) }?.itemID
        return AgentLiveThumbnail.newest(images, running: running)
    }

    private var activityFooter: some View {
        @Bindable var service = editor.agentService
        let sessionID = service.currentSessionId
        let task = service.composerTask
        let blocker = AgentActivityComposer.sendBlocker(
            hasText: AgentService.hasWorkOrderDirection(service.draft, mentions: service.mentions),
            decision: service.composerBlocker, isStreaming: service.isStreaming, canStream: service.canStream)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let staged = service.pendingFunction, staged.replyToMessageID == nil {
                HStack(spacing: AppTheme.Spacing.xs) {
                    FunctionPill(title: staged.title, systemImage: staged.systemImage) {
                        service.pendingFunction = nil
                    }.reviewAcceptanceProbe("agent.task.staged", text: staged.title)
                    Spacer(minLength: AppTheme.Spacing.none)
                }
            }
            AgentInputBox(
                draft: $service.draft,
                mentions: $service.mentions,
                composerHeight: $service.composerHeight,
                initiallyFocused: service.composerShouldFocus && !service.isComposerBlocked,
                isSending: false,
                canSend: activityCanSend(task),
                onSend: submitActivity,
                onCancel: { service.cancel() },
                onFocusChange: { service.recordComposerFocus($0, for: sessionID) }
            ) {
                if !showsTaskChoices {
                    taskMenu(title: service.pendingFunction == nil ? "Choose a task" : "Change task", size: .small)
                }
                modelPicker
            }
            .id(sessionID)
            if let blocker {
                AgentActivityHint(systemImage: "lock", text: blocker)
                    .reviewAcceptanceProbe("agent.reply.blocker", text: blocker)
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .reviewAcceptanceProbe("agent.composer")
        .frame(maxWidth: AppTheme.Layout.chatColumnMax)
        .frame(maxWidth: .infinity)
    }

    private func activityCanSend(_ task: AgentService.PendingFunction) -> Bool {
        !service.isComposerBlocked && !service.isStreaming && service.canStream
            && (!task.requiresDirection || AgentService.hasWorkOrderDirection(service.draft, mentions: service.mentions))
    }

    private func submitActivity() {
        let task = service.composerTask
        guard activityCanSend(task), service.sendWorkOrder(task, direction: service.draft, mentions: service.mentions) else { return }
        service.pendingFunction = nil
        service.draft = ""
        service.mentions.removeAll()
    }

    private var diagnosticsOverview: some View {
        let projection = DiagnosticsProjection(messages: service.messages,
            batches: editor.generationBatchCoordinator.openProblems(projectID: editor.projectId))
        let results = projection.results(in: service.messages)
        let states = resultStates
        let models = AgentSessionModels(messages: service.messages, records: service.currentModelRecords)
        let sessionTotals = sessionTotalFacts
        return ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if showsAuthenticationError, service.streamError != nil {
                    backendRecoveryDock
                } else if let failure = currentFailureMessage {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                        .reviewAcceptanceProbe("agent.failure.message", text: failure)
                    if let cta = errorCTA(for: service.streamError) {
                        Button(cta.title, action: cta.action).buttonStyle(.capsule(.secondary))
                    }
                }
                Text(projection.status).foregroundStyle(AppTheme.Text.secondaryColor)
                    .reviewAcceptanceProbe("agent.diagnostics.status", text: projection.status)
                if !projection.problems.isEmpty {
                    InspectorSectionLabel(title: String(localized: "Problems"))
                    ForEach(projection.problems) { problem in
                        AgentFactsRow(probe: "agent.diagnostics.problem.\(problem.id)", titleProbe: "agent.diagnostics.problem.title",
                            title: problem.title, glyph: problem.glyph, facts: problem.facts, startsExpanded: problem.isOpen)
                    }
                }
                if !results.isEmpty {
                    InspectorSectionLabel(title: String(localized: "Results"))
                    ForEach(results) { result in
                        AgentFactsRow(probe: "agent.diagnostics.result.\(result.id)", titleProbe: "agent.diagnostics.result.title",
                            title: result.summary.title, glyph: states.glyph(callID: result.id, outcome: result.summary.outcome),
                            facts: result.summary.facts)
                    }
                }
                if !analysisStages.isEmpty {
                    InspectorSectionLabel(title: PhaseDisplay.label("analysis"))
                    AgentFactsRow(probe: "agent.diagnostics.analysis", titleProbe: "agent.diagnostics.analysis.title",
                        title: String(localized: "Steps without a full result"),
                        glyph: .init(symbol: "minus", color: AppTheme.Text.mutedColor, label: String(localized: "Not complete")),
                        facts: DiagnosticsProjection.analysisFacts(analysisStages))
                }
                if !models.entries.isEmpty || !sessionTotals.isEmpty {
                    InspectorSectionLabel(title: String(localized: "Model and usage"))
                    ForEach(models.entries) { entry in
                        AgentFactsRow(probe: "agent.diagnostics.model.\(entry.id)", titleProbe: "agent.diagnostics.model.title",
                            title: entry.title, glyph: .init(symbol: "cpu", color: AppTheme.Text.tertiaryColor, label: String(localized: "Model")),
                            facts: entry.facts)
                    }
                    if !sessionTotals.isEmpty {
                        AgentFactsRow(probe: "agent.diagnostics.total", titleProbe: "agent.diagnostics.total.title",
                            title: String(localized: "Session total"),
                            glyph: .init(symbol: "clock", color: AppTheme.Text.tertiaryColor, label: String(localized: "Session total")),
                            facts: sessionTotals)
                    }
                }
                InspectorSectionLabel(title: String(localized: "Technical log"))
                AgentActivityRow(probe: "agent.diagnostics.log", titleProbe: "agent.diagnostics.log.title",
                    title: String(localized: "All steps"),
                    glyph: AgentResultGlyph(symbol: "list.bullet", color: AppTheme.Text.tertiaryColor, label: String(localized: "Technical log")),
                    accessibilityTitle: String(localized: "Technical log"), isExpanded: $technicalLogExpanded) {
                    Button("Copy log") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString([models.log, DiagnosticsProjection.log(messages: service.messages)]
                            .filter { !$0.isEmpty }.joined(separator: "\n\n"), forType: .string)
                    }
                    .buttonStyle(.inlineAction())
                    .reviewAcceptanceProbe("agent.diagnostics.copy")
                    AgentDiagnosticsLogView(transcript: service.transcript, problems: projection.problems, results: states)
                        .reviewAcceptanceProbe("agent.diagnostics.transcript")
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .padding(AppTheme.ActivityPanel.cardInset)
        }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") {
            let root = editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
            let stages = await Task.detached(priority: .utility) {
                root.flatMap { AnalysisSurfaceData.load(dataRoot: $0) }?.nonSuccessStageDiagnostics ?? []
            }.value
            if !Task.isCancelled { analysisStages = stages }
        }
        .reviewAcceptanceProbe("agent.diagnostics.overview")
        .transformEnvironment(\.pipelineAcceptanceProbes) { if ChatHangReplay.isRequested { $0 = true } }
    }

    private var resultStates: AgentResultStates {
        AgentResultStates(results: service.transcript.finishedResults,
            decisionOpen: WorkbenchActivityState.hasUsableDecision(.current(editor: editor)), workRunning: activityWorkIsRunning)
    }

    private var sessionTotalFacts: [AgentResultSummary.Fact] {
        var facts: [AgentResultSummary.Fact] = []
        if let time = service.currentWorkTime, !time.isEmpty {
            facts = [.plain(String(localized: "Agent"), Self.clock(time.agentSeconds)),
                .plain(String(localized: "Tools"), Self.clock(time.toolSeconds)),
                .plain(String(localized: "Provider generation"), Self.clock(time.providerSeconds)),
                .plain(String(localized: "Waiting for you"), Self.clock(time.waitingSeconds)),
                .plain(String(localized: "Failed attempts"), String(time.failedAttempts))]
        }
        if let usage = service.currentTokenUsage {
            let share = (usage.cacheReadShare ?? 0).formatted(.percent.precision(.fractionLength(0)))
            facts.append(.plain(String(localized: "Tokens"), String(localized: "\(Self.tokens(usage.promptTokens)) in · \(Self.tokens(usage.outputTokens)) out · \(share) from cache")))
        }
        return facts
    }

    private var activitySessions: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Button("New Session") {
                service.startNewConversation()
                selectActivityTab(.activity)
            }
            .buttonStyle(.inlineAction())
            .disabled(!service.canStartNewConversation)
            .reviewAcceptanceProbe("agent.sessions.new", state: service.canStartNewConversation)
            .padding(.horizontal, AppTheme.ActivityPanel.cardInset)
            .padding(.top, AppTheme.ActivityPanel.cardInset)
            ChatHistoryList(
                sessions: service.sessions.sorted { $0.updatedAt > $1.updatedAt },
                currentId: service.currentSessionId,
                cuesBySessionID: conversationCues,
                canSwitch: !service.isComposerBlocked && !service.isStreaming,
                onSelect: { id in
                    service.selectSession(id)
                    selectActivityTab(.activity)
                },
                onDelete: { service.deleteSession($0) },
                inline: true
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var taskHistoryButtons: some View {
        Group {
            Button("Decisions") { showDecisionHistory = true }
                .buttonStyle(.capsule(.secondary, size: .small))
                .background {
                    if WorkspaceUIAcceptance.isRequested || ChatHangReplay.isRequested {
                        AppRelaunchClickProbe(identifier: "agent.decisions")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
            Button("Diagnostics") { showDiagnostics = true }
                .buttonStyle(.capsule(.secondary, size: .small))
                .background {
                    if WorkspaceUIAcceptance.isRequested || ChatHangReplay.isRequested {
                        AppRelaunchClickProbe(identifier: "agent.diagnostics")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
            Button("Sessions") { editor.agentConversationHistoryPresented = true }
                .buttonStyle(.capsule(.secondary, size: .small))
                .modifier(GenerationBatchRuntimeProbe(identifier: "agent.sessions", enabled: WorkspaceUIAcceptance.isRequested))
        }
    }

    private var sessionHistory: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            HStack {
                Button("New Session") {
                    service.startNewConversation()
                    editor.agentConversationHistoryPresented = false
                }
                .disabled(!service.canStartNewConversation)
                Spacer(minLength: AppTheme.Spacing.sm)
                Button("Done") { editor.agentConversationHistoryPresented = false }
                    .modifier(GenerationBatchRuntimeProbe(identifier: "agent.sessions.done", enabled: WorkspaceUIAcceptance.isRequested))
            }
            .buttonStyle(.inlineAction())
            .padding(.horizontal, AppTheme.Spacing.md)
            .padding(.top, AppTheme.Spacing.sm)
            ChatHistoryList(
                sessions: service.sessions.sorted { $0.updatedAt > $1.updatedAt },
                currentId: service.currentSessionId,
                cuesBySessionID: conversationCues,
                canSwitch: !service.isComposerBlocked && !service.isStreaming,
                onSelect: { id in
                    service.selectSession(id)
                    editor.agentConversationHistoryPresented = false
                },
                onDelete: { service.deleteSession($0) }
            )
        }
    }

    @State private var showDecisionHistory = false
    @State private var activityTab: AgentActivityTab = .activity
    @State private var batchListState = GenerationBatchListState()
    @State private var showDiagnostics = false
    @State private var technicalLogExpanded = false
    @State private var analysisStages: [AnalysisSurfaceData.StageDiagnostic] = []
    @State private var statusRegionHeight: CGFloat?
    @State private var messageScrollPosition = ScrollPosition(idType: String.self)
    @State private var showUtilities = false
    @State private var discoveredPlugins: [PluginCommandCatalog.PluginInfo] = []

    /// The launcher shows when the active pack exposes at least one starter.
    private var pluginLauncherAvailable: Bool {
        discoveredPlugins.contains { !$0.commands.isEmpty }
    }

    private func utilityButton(iconOnly: Bool) -> some View {
        Button {
            refreshDiscoveredPlugins()
            showUtilities.toggle()
        } label: {
            Group {
                if iconOnly {
                    Image(systemName: "ellipsis")
                } else {
                    Label("More", systemImage: "ellipsis")
                }
            }
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.capsule(.secondary, size: .small))
        .background {
            if WorkspaceUIAcceptance.isRequested || ChatHangReplay.isRequested {
                AppRelaunchClickProbe(
                    identifier: "agent.utilities",
                    acceptanceState: iconOnly
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
        .popover(isPresented: $showUtilities, arrowEdge: .top) {
            PluginLauncherPopover(
                plugins: pluginLauncherAvailable ? discoveredPlugins : [],
                canCloseConversation: !service.isComposerBlocked && !service.isStreaming,
                onRun: runPluginCommand,
                onCloseConversation: closeCurrentConversation
            )
        }
        .accessibilityLabel("More")
    }

    private func runPluginCommand(_ command: PluginCommandCatalog.PluginCommand) {
        showUtilities = false
        if command.requiresArgument {
            service.stageTask(.init(title: command.title, systemImage: "puzzlepiece.extension",
                prompt: command.command + " ", requiresDirection: true))
        } else {
            editor.runActivePackStarter()
        }
    }

    private func closeCurrentConversation() {
        showUtilities = false
        guard let id = service.currentSessionId,
              !service.isComposerBlocked,
              !service.isStreaming else { return }
        service.closeTab(id)
    }

    private var conversationCues: [UUID: ChatHistoryCue] {
        Dictionary(uniqueKeysWithValues: service.sessions.compactMap { session in
            guard let attention = service.sessionAttention(for: session.id) else { return nil }
            return (session.id, Self.historyCue(for: attention))
        })
    }

    private static func historyCue(for attention: ChatSessionAttention) -> ChatHistoryCue {
        switch attention {
        case .actionRequired:
            return ChatHistoryCue(
                symbol: "exclamationmark.circle.fill",
                color: AppTheme.Status.warningColor,
                label: "Needs action"
            )
        case .running:
            return ChatHistoryCue(
                symbol: "circle.fill",
                color: AppTheme.Status.successColor,
                label: "Running"
            )
        case .unreadResult:
            return ChatHistoryCue(
                symbol: "circle.fill",
                color: AppTheme.Accent.primary,
                label: "Unread result"
            )
        }
    }

    @ViewBuilder
    private var modelPicker: some View {
        if service.backend == .anthropicAPI && service.hasApiKey {
            let groups = AnthropicModelSelection.pickerGroups(service.pickerModels)
            let isEnabled = !groups.current.isEmpty
            AgentModelMenu(title: modelPickerTitle, isEnabled: isEnabled, help: isEnabled
                ? "Agent model · Anthropic API key"
                : "No model list available yet · Anthropic API key") {
                ForEach(groups.current) { model in
                    modelMenuItem(model)
                }
                if !groups.older.isEmpty {
                    Divider() // app-theme: native-menu-divider
                    Menu("Older Models") {
                        ForEach(groups.older) { model in
                            modelMenuItem(model)
                        }
                    }
                }
            }
        } else if service.backend == .claudeCode && service.claudeStatus?.isAuthenticated == true {
            AgentModelMenu(title: service.claudeCodeModel.displayName, isEnabled: true,
                           help: "Agent model · Claude subscription") {
                ForEach(ClaudeCodeModel.allCases, id: \.self) { model in
                    modelMenuItem(model.displayName, isSelected: model == service.claudeCodeModel) {
                        service.selectClaudeCodeModel(model)
                    }
                }
            }
        }
    }

    private func modelMenuItem(_ model: AnthropicModelInfo) -> some View {
        modelMenuItem(model.displayName, isSelected: model.id == service.effectiveModel?.id) { service.selectModel(model) }
    }

    private func modelMenuItem(_ name: String, isSelected: Bool, select: @escaping () -> Void) -> some View {
        Button(action: select) {
            if isSelected {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }

    private var modelPickerTitle: String {
        if let selected = service.effectiveModel { return selected.displayName }
        return service.isDiscoveringModels ? "Loading Models…" : "No Models"
    }

    private var showsAuthenticationError: Bool {
        if case .authenticationRequired? = service.streamError { return true }
        return false
    }

    private var showsTaskChoices: Bool { showsTaskChoices(hasItems: !service.transcript.taskItems.isEmpty) }

    private func showsTaskChoices(hasItems: Bool) -> Bool {
        !hasItems && !service.isStreaming && !service.isComposerBlocked
            && service.canStream && service.pendingFunction == nil
    }

    // Decision docks shrink into their own scroll instead of collapsing the transcript; the repair dock cannot.
    private func transcriptMinHeight(hasItems: Bool) -> CGFloat {
        guard presentation == .tasks, ![.composer, .backendRecovery, .repairRecovery].contains(surfaceState.dockOwner),
              hasItems || showsTaskChoices(hasItems: hasItems) || statusOwnerIsRunning else { return AppTheme.Spacing.none }
        return AppTheme.ComponentSize.agentTranscriptMinHeight * interfaceScale
    }

    private func taskResult(items: [AgentTranscriptItem]) -> some View {
        let latestMessage = items.compactMap { item -> AgentMessage? in
            guard case .assistantResult(let message) = item else { return nil }
            return message
        }.last
        let lastEarlierResultID = AgentTaskResultMarker.lastEarlierResultID(
            items: items,
            messages: service.messages,
            currentTurnBaseline: service.isStreaming && service.activitySessionID == service.currentSessionId
                ? service.activityBaselineMessageID : nil,
            workIsRunning: statusOwnerIsRunning
        )
        return VStack(spacing: AppTheme.Spacing.sm) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    if !items.isEmpty {
                        Text("Messages")
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        ForEach(items) { item in
                            Group {
                                switch item {
                                case .assistantResult(let message):
                                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                                        if item.id == lastEarlierResultID {
                                            Text("Last result")
                                                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                                                .foregroundStyle(AppTheme.Text.tertiaryColor)
                                                .accessibilityAddTraits(.isHeader)
                                        }
                                        AgentMessageView(message: message, toolResults: service.transcript.toolResults)
                                            .modifier(GenerationBatchRuntimeProbe(
                                                identifier: "agent.result.\(message.id.uuidString)",
                                                enabled: WorkspaceUIAcceptance.isRequested
                                            ))
                                    }
                                case .notice(let notice):
                                    Text(notice.text).textSelection(.enabled)
                                        .interfaceFont(size: AppTheme.Typography.ui)
                                        .foregroundStyle(AppTheme.Text.secondaryColor)
                                default: EmptyView()
                                }
                            }
                            .id(item.id)
                        }
                    } else if showsTaskChoices(hasItems: false) {
                        emptyState
                    } else if statusOwnerIsRunning {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            Text(taskActivity.title)
                                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                            if let result = taskActivity.expectedResult {
                                Text(result).interfaceFont(size: AppTheme.Typography.ui)
                            }
                            Text("The task is running. Its next response will appear here.")
                                .interfaceFont(size: AppTheme.Typography.ui)
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                    }
                    errorBanner
                }
                .padding(AppTheme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .scrollTargetLayout()
            }
            .scrollPosition($messageScrollPosition)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .frame(minHeight: transcriptMinHeight(hasItems: !items.isEmpty))
            if let last = items.last {
                WrapLayout(spacing: AppTheme.Spacing.sm) {
                    Button("Latest message") { messageScrollPosition.scrollTo(id: last.id, anchor: .bottom) }
                        .buttonStyle(.capsule(.secondary, size: .small))
                        .reviewAcceptanceProbe("agent.transcript.latest")
                    if let latestMessage {
                        Button("Reply") { service.stageReply(to: latestMessage.id) }
                            .buttonStyle(.capsule(.secondary, size: .small))
                            .help(AgentLastResult.firstLine(of: latestMessage).map { String(localized: "Reply to “\($0)”") }
                                ?? String(localized: "Reply to the agent’s latest message"))
                            .reviewAcceptanceProbe("agent.transcript.reply")
                            .disabled(service.isStreaming || service.isComposerBlocked)
                            .agentWorkOrderControl()
                    }
                }
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.bottom, AppTheme.Spacing.sm)
            }
        }
    }

    private var diagnosticTranscript: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            HStack {
                Text("Diagnostic Transcript")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                Spacer(minLength: AppTheme.Spacing.sm)
                Button("Done") { showDiagnostics = false }
                    .buttonStyle(.inlineAction())
                    .background {
                        if WorkspaceUIAcceptance.isRequested || ChatHangReplay.isRequested {
                            AppRelaunchClickProbe(identifier: "agent.diagnostics.done")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .allowsHitTesting(false)
                        }
                    }
            }
            diagnosticReplayTranscript
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: AppTheme.Layout.chatColumnMax, height: AppTheme.ComponentSize.agentAssetPickerHeight)
    }

    var diagnosticReplayTranscript: some View {
        ScrollView {
            AgentTranscriptLayout(spacing: AppTheme.Spacing.xl) {
                ForEach(service.transcript.turns) { turn in
                    AgentTranscriptTurnView(turn: turn, toolResults: service.transcript.toolResults)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { HangReplayTranscriptProbe() }
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let message = currentFailureMessage,
           surfaceState.dockOwner == .composer {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(message)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .multilineTextAlignment(.leading)
                    .reviewAcceptanceProbe("agent.failure.message", text: message)
                if !showsAuthenticationError, let cta = errorCTA(for: service.streamError) {
                    Button(action: cta.action) {
                        Text(cta.title)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    }
                    .buttonStyle(.capsule(.secondary))
                }
            }
        }
    }

    private var currentFailureMessage: String? {
        if let failure = service.turnFailure { return failure }
        if let error = service.streamError, !showsAuthenticationError {
            return error.localizedDescription
        }
        if case .failed(let message)? = editor.activityPhaseSnapshot?.status {
            return message
        }
        return nil
    }

    private struct ErrorCTA {
        let title: String
        let action: () -> Void
    }

    private func errorCTA(for error: AgentStreamError?) -> ErrorCTA? {
        if service.canContinueInterruptedTurn {
            return ErrorCTA(title: String(localized: "Continue"), action: { service.continueInterruptedTurn() })
        }
        guard let error else { return nil }
        if service.hasPendingHostFollowUp {
            return ErrorCTA(
                title: "Retry",
                action: { service.retryPendingHostFollowUp() }
            )
        }
        switch error {
        case .upstream:
            return nil
        case .authenticationRequired:
            return ErrorCTA(
                title: "Agent settings",
                action: { SettingsWindowController.shared.show(tab: .agent) }
            )
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if service.isComposerBlocked {
            EmptyView()
        } else if service.canStream {
            ActionSection(title: "Choose a task") {
                VStack(spacing: AppTheme.Spacing.xs) {
                    if showPackStarters {
                        // A pack is active → its own starters replace the generic chips.
                        if let command = entryCommands.first {
                            let starter = AgentStarterPrompt(
                                title: command.description ?? command.title,
                                systemImage: "puzzlepiece.extension",
                                prompt: command.command
                            )
                            AgentStarterPromptButton(starterPrompt: starter, prominent: true) {
                                editor.runActivePackStarter()
                            }
                            .disabled(editor.productionStarting)
                        }
                    } else {
                        ForEach(Self.starterPrompts) { starterPrompt in
                            AgentStarterPromptButton(starterPrompt: starterPrompt) {
                                runStarter(starterPrompt)
                            }
                        }
                    }
                }
                if showPackStarters {
                    taskMenu(title: "Other tasks")
                } else if let task = editor.selectedObjectRevisionTask {
                    Button("Revise Selected Object") { service.stageTask(task) }
                        .buttonStyle(.capsule(.secondary, size: .regular))
                }
            }
            .onAppear { refreshDiscoveredPlugins() }
        }
    }

    /// Entry-point plugin commands (argument-free) surfaced as one-tap chips in a fresh chat —
    /// the active pack's own starters.
    private var entryCommands: [PluginCommandCatalog.PluginCommand] {
        discoveredPlugins.flatMap { $0.commands }.filter { !$0.requiresArgument }
    }

    /// The active pack offers starters → show them instead of the generic chips.
    private var showPackStarters: Bool {
        editor.activePluginName != nil && !entryCommands.isEmpty
    }

    @ViewBuilder
    private var backendRecoveryDock: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(service.backendSetupMessage)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: { SettingsWindowController.shared.show(tab: .agent) }) {
                Text("Open Agent Settings")
            }
            .buttonStyle(.capsule(.secondary, size: .regular))
            .modifier(GenerationBatchRuntimeProbe(identifier: "agent.backend-recovery", enabled: WorkspaceUIAcceptance.isRequested))
        }
        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
        .padding(.horizontal, AppTheme.Spacing.mdLg)
        .padding(.vertical, AppTheme.Spacing.smMd)
        .frame(maxWidth: AppTheme.Layout.chatColumnMax, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var composerDock: some View {
        switch surfaceState.dockOwner {
        case .spendApproval:
            if let phase = service.autoApprovingSpendPhase ?? editor.generationBatchCoordinator.autoApprovingPhase {
                PhaseSpendApprovalStartNotice(phase: phase)
                    .padding(.bottom, AppTheme.Spacing.xs)
            } else if editor.generationBatchCoordinator.pending != nil {
                // The decision is offered height before the task result so its list can show a complete request.
                GenerationBatchCard(editor: editor, runtimeEvidenceEnabled: GenerationBatchReviewSelfTest.isRequested
                    || WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested)
                    .layoutPriority(1)
            } else if let approval = service.pendingSpendApproval {
                SpendApprovalCard(
                    approval: approval,
                    error: service.spendApprovalError,
                    isWorking: service.spendApprovalIsRunning,
                    onApprove: { option in
                        editor.revealPendingGenerationResult()
                        Task { await service.approveSpend(option) }
                    },
                    onDecline: { service.declineSpend() },
                    onRefresh: { service.refreshSpendApproval() },
                    onPrepare: { service.prepareSpendOption($0) },
                    approvalPhase: service.pendingSpendPhase,
                    onApproveAll: { option in
                        editor.revealPendingGenerationResult()
                        Task { await service.approveSpendForPhase(option) }
                    }
                )
                .padding(.bottom, AppTheme.Spacing.xs)
            }
        case .gateApproval:
            if let gate = service.pendingGateApproval {
                GateApprovalCard(
                    approval: gate,
                    error: service.gateApprovalError,
                    isWorking: service.gateApprovalIsWriting,
                    isBlocked: pendingGateIsBlockedByPhaseRun,
                    onApprove: { approvalID in
                        _ = await service.resolveGate(.approved, approvalID: approvalID)
                    },
                    onDecline: { approvalID in
                        Task { await service.resolveGate(.declined, approvalID: approvalID) }
                    }
                )
                .id(gate.id)
                .padding(.bottom, AppTheme.Spacing.xs)
            }
        case .dialog:
            if let dialog = service.pendingDialog {
                @Bindable var service = service
                AgentDialogCard(
                    dialog: dialog,
                    externalSelections: $service.dialogChoiceSelections,
                    externalDraft: Binding(
                        get: {
                            service.pendingDialog?.id == dialog.id ? service.dialogDraft : AgentDialogDraft()
                        },
                        set: {
                            if service.pendingDialog?.id == dialog.id { service.dialogDraft = $0 }
                        }
                    ),
                    accent: editor.activePackAccentColor ?? AppTheme.Accent.primary,
                    libraryAssets: editor.agentPickableMediaAssets,
                    libraryAssetRoles: editor.mediaManifest.intakeRoleByAssetID,
                    libraryPickerState: editor.mediaPickerState(for: .intake(dialog.id)),
                    onRevealLibraryAsset: { editor.revealAssetInMedia($0) },
                    submissionError: service.dialogSubmissionError,
                    isSubmitting: service.submittingDialogID == dialog.id,
                    onSubmit: { result in service.submitDialog(dialog, result: result) },
                    onComplete: { service.completeDialog(dialog) },
                    onCancel: { service.cancelDialog() }
                )
                .id(dialog.id)
                .padding(.bottom, AppTheme.Spacing.xs)
            }
        case .storyChoice:
            DecisionBar(systemImage: "doc.text", tint: editor.projectPalette.accent,
                        title: String(localized: "Choose the story material")) {
                Text("Use your own story or develop one from scratch in the Brief. The AI continues after that.")
            } details: { EmptyView() } secondary: { EmptyView() } primary: {
                if editor.workspaceFocus != .production || (editor.productionSelectedPhase ?? "brief") != "brief" {
                    Button("Show Brief") { openProduction() }
                }
            }
            .reviewAcceptanceProbe("production.story-choice")
        case .handover:
            DecisionBar(systemImage: "arrow.up.circle", tint: editor.projectPalette.accent,
                        title: service.streamError == nil ? "Sending your answer to the AI…" : "Your answer could not be sent") {
                if let error = service.streamError { Text(error.localizedDescription) }
                else { ProgressView().controlSize(.small).accessibilityLabel("Sending your answer") }
            } details: { EmptyView() } secondary: { EmptyView() } primary: {
                if service.streamError != nil {
                    Button("Retry") { service.retryPendingHostFollowUp() }
                        .reviewAcceptanceProbe("production.handover.retry")
                }
            }
        case .repairRecovery:
            pipelineRepairRecovery
        case .backendRecovery:
            backendRecoveryDock
        case .composer:
            footer
        }
    }

    private var footer: some View {
        @Bindable var service = editor.agentService
        let sessionID = service.currentSessionId
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if !showsTaskChoices {
                taskMenu(title: service.pendingFunction == nil ? "Choose a task" : "Change task")
            }
            if let fn = service.pendingFunction {
                HStack(spacing: AppTheme.Spacing.xs) {
                    FunctionPill(title: fn.title, systemImage: fn.systemImage) {
                        service.pendingFunction = nil
                    }.reviewAcceptanceProbe("agent.task.staged", text: fn.title)
                    Spacer(minLength: AppTheme.Spacing.none)
                }
            }
            if service.pendingFunction != nil && (!service.isStreaming || service.pendingFunction?.replyToMessageID != nil) {
                AgentInputBox(
                    draft: $service.draft,
                    mentions: $service.mentions,
                    composerHeight: $service.composerHeight,
                    initiallyFocused: service.composerShouldFocus,
                    isSending: service.isStreaming && service.pendingFunction?.replyToMessageID == nil,
                    canSend: canSend,
                    onSend: submit,
                    onCancel: { service.cancel() },
                    onFocusChange: { service.recordComposerFocus($0, for: sessionID) }
                ) {
                    modelPicker
                }
                .id(sessionID)
                if let reason = replySendBlocker {
                    AgentActivityHint(systemImage: "lock", text: reason)
                        .reviewAcceptanceProbe("agent.reply.blocker", text: reason)
                }
            } else {
                if !service.isStreaming && !service.draft.isEmpty {
                    Text("Choose a task to use the saved instructions.")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    modelPicker
                    Spacer(minLength: AppTheme.Spacing.sm)
                }
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .reviewAcceptanceProbe("agent.composer")
        .frame(maxWidth: AppTheme.Layout.chatColumnMax)
        .frame(maxWidth: .infinity)
    }

    private var replySendBlocker: String? {
        guard service.pendingFunction?.replyToMessageID != nil else { return nil }
        if service.isComposerBlocked { return String(localized: "Resolve the open decision before sending this reply.") }
        if service.isStreaming { return String(localized: "Wait for the current task to finish before sending this reply.") }
        if !service.canStream { return String(localized: "Connect the agent before sending this reply.") }
        return nil
    }

    private func taskMenu(title: String, size: CapsuleButtonStyle.Size = .regular) -> some View {
        Menu {
            ForEach(Self.starterPrompts) { starter in
                Button(starter.title) { runStarter(starter) }
            }
            if let task = editor.selectedObjectRevisionTask {
                Button("Revise Selected Object") { service.stageTask(task) }
            }
        } label: {
            ActionMenuLabel(title: title)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.capsule(.secondary, size: size))
        .disabled(service.isStreaming || service.isComposerBlocked)
        .reviewAcceptanceProbe("agent.task.choose", state: !service.isStreaming && !service.isComposerBlocked)
    }

    private func submit() {
        guard canSend, let function = service.pendingFunction,
              service.sendWorkOrder(function, direction: service.draft, mentions: service.mentions) else { return }
        service.pendingFunction = nil
        service.draft = ""
        service.mentions.removeAll()
    }

    private func runStarter(_ starter: AgentStarterPrompt) {
        service.stageTask(.init(title: starter.title, systemImage: starter.systemImage,
            prompt: starter.prompt, requiresDirection: starter.requiresDirection,
            mediaOrganizationScope: starter.mediaOrganization ? .init(folderID: nil) : nil))
    }

}

// Same leading inset and column cap as AgentLiveStatusDetailView, so the status scroll reads as one text column.
private struct AgentStatusTextColumn: ViewModifier {
    @Environment(\.interfaceScale) private var interfaceScale

    private var iconColumnWidth: CGFloat { AppTheme.IconSize.sm * interfaceScale }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, iconColumnWidth + AppTheme.Spacing.smMd)
            .frame(maxWidth: AppTheme.Layout.chatColumnMax, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

private struct AgentStarterPrompt: Identifiable {
    let id = UUID()
    let title: String
    let systemImage: String
    let prompt: String
    var requiresDirection: Bool = false
    var mediaOrganization = false
}

private struct AgentStarterPromptButton: View {
    let starterPrompt: AgentStarterPrompt
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ActionLabel(title: starterPrompt.title, systemImage: starterPrompt.systemImage)
        }
        .buttonStyle(.capsule(prominent ? .prominent : .secondary, size: .regular))
        .accessibilityLabel(starterPrompt.title)
        .reviewAcceptanceProbe("agent.task.starter." + starterPrompt.title)
    }
}

/// A staged starter/pack function in the composer dock: an accent-tinted pill that hides the
/// underlying prose prompt and signals a pre-made function is armed. Removable via the trailing ✕.
private struct FunctionPill: View {
    let title: String
    let systemImage: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Image(systemName: systemImage)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            Text(title)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .lineLimit(1)
                .truncationMode(.tail)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.bold)
            }
            .buttonStyle(.plain)
            .help("Remove function")
        }
        .foregroundStyle(AppTheme.Accent.primary)
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.vertical, AppTheme.Spacing.xxs)
        .background(Capsule(style: .continuous).fill(AppTheme.Accent.primary.opacity(AppTheme.Opacity.muted)))
        .overlay(Capsule(style: .continuous).strokeBorder(AppTheme.Accent.primary.opacity(AppTheme.Opacity.medium), lineWidth: AppTheme.BorderWidth.thin))
    }
}
