import AppKit
import SwiftUI

// Production start and working states (#1033, #1037). State logic lives in ProductionWorkState.swift.

extension EditorViewModel {
    /// The work producing `phase`'s result right now, if any.
    func phaseWork(for phase: String?) -> PhaseWorkActivity? {
        guard let phase else { return nil }
        return PhaseWorkActivity.resolve(phase: phase, hostRun: activityPhaseSnapshot,
            agentTaskPhase: agentService.currentTaskPhase, agentEvents: agentService.activityEvents,
            agentStartedAt: agentService.activityStartedAt,
            agentLastSignalAt: [agentService.activityLastEventAt, agentService.activityLifeSignAt].compactMap { $0 }.max(),
            agentFailure: agentService.turnFailure)
    }

    /// Why the agent's last turn on `phase` ended without finishing; nil while work runs.
    func phaseFailure(for phase: String?) -> String? {
        guard let phase, !agentService.isStreaming, agentService.failedTurnPhase == phase else { return nil }
        return agentService.turnFailure
    }

    /// The phase whose result is being produced, for a workspace without a selected phase.
    var runningWorkPhase: String? {
        if let run = activityPhaseSnapshot, run.isRunning { return run.phase }
        return agentService.currentTaskPhase
    }

    var productionStartState: ProductionStartState {
        ProductionStartState.resolve(
            starting: productionStarting,
            packUnavailable: packWiringBroken != nil,
            hostDecisionPending: agentService.isComposerBlocked || generationBatchCoordinator.pending != nil,
            workRunning: agentService.isStreaming || agentService.currentSpendRun != nil
                || generationBatchCoordinator.activeBatchID != nil
        )
    }

    /// The one stop path for running AI work: a paid run first, then a generation batch, then the agent turn.
    func stopRunningAgentWork() {
        if agentService.currentSpendRun != nil {
            agentService.cancelRunningSpend()
        } else if let batchID = generationBatchCoordinator.activeBatchID {
            generationBatchCoordinator.cancelRemaining(batchID: batchID, editor: self)
        } else {
            agentService.cancel()
        }
    }
}

/// The Production center before a workflow exists: what production sets up and its one start action.
struct ProductionStartView: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        let state = editor.productionStartState
        let pack = InstalledPack.named(editor.activePluginName)
        let starting = state == .starting
        WorkspaceStateView(
            title: starting ? state.title : (pack?.headline ?? state.title),
            message: state.message(workflowName: pack?.displayName),
            systemImage: "wand.and.stars",
            banner: starting ? nil : pack?.headerImage()
        ) {
            VStack(spacing: AppTheme.Spacing.sm) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    if starting { PhaseWorkingIndicator() }
                    Button("Start production") { editor.startProduction() }
                        .buttonStyle(.capsule(.prominent, size: .regular))
                        .disabled(!state.isEnabled)
                        .background {
                            PipelineAcceptanceProbe(id: PipelinePanelView.startProductionProbeID, enabled: state.isEnabled)
                        }
                }
                if let reason = state.reason {
                    Text(reason)
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
            .padding(.top, AppTheme.Spacing.xs)
        }
    }
}

/// Animated progress glyph for running work; Reduce Motion shows the static running symbol instead.
struct PhaseWorkingIndicator: View {
    var controlSize: ControlSize = .small
    var symbolSize: CGFloat = AppTheme.Typography.ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: PipelinePhasePresentation.running.symbol)
                    .interfaceFont(size: symbolSize)
            } else {
                ProgressView().controlSize(controlSize)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The current step in plain words and the elapsed time of the running work.
struct PhaseWorkingStatusLine: View {
    let work: PhaseWorkActivity

    var body: some View {
        HStack(spacing: AppTheme.Spacing.lgXl) {
            if let step = work.step {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Text("Now:")
                    Text(step)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .reviewAcceptanceProbe("production.working.step", text: step)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let startedAt = work.startedAt {
                SwiftUI.TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    let elapsed = AgentActivityTiming.clock(AgentActivityTiming.seconds(from: startedAt, to: context.date))
                    let note = work.note(at: context.date)
                    Label([elapsed, note].compactMap { $0 }.joined(separator: " · "), systemImage: "clock")
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel([String(localized: "Elapsed \(elapsed)"), note].compactMap { $0 }.joined(separator: ". "))
                }
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .foregroundStyle(AppTheme.Text.secondaryColor)
    }
}

/// What stopped the agent and the one button that carries on, worded like the AI activity panel.
struct PhaseWorkingFailure: View {
    @Environment(EditorViewModel.self) private var editor
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(message)
                .foregroundStyle(AppTheme.Status.errorColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("production.working.failure", text: message)
            if editor.agentService.canContinueInterruptedTurn {
                Button("Continue") { editor.agentService.continueInterruptedTurn() }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .reviewAcceptanceProbe("production.working.continue")
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .multilineTextAlignment(.leading)
    }
}

/// The phase's ended agent turn, above its unchanged result; nothing without a failure.
struct PhaseFailureBanner: View {
    @Environment(EditorViewModel.self) private var editor
    let phase: String?

    var body: some View {
        if let failure = editor.phaseFailure(for: phase) {
            PhaseWorkingFailure(message: failure)
                .modifier(PhaseBannerChrome())
        }
    }
}

struct PhaseBannerChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(AppTheme.Spacing.mdLg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
            )
    }
}

/// The working state's mark: a turning ring around the AI glyph. Reduce Motion keeps the ring still.
struct PhaseWorkingRing: View {
    @Environment(\.projectPalette) private var palette

    var body: some View {
        PhaseStatusGlyph(state: .running, diameter: AppTheme.ComponentSize.workingRingDiameter)
            .overlay {
                Image(systemName: "sparkles")
                    .interfaceFont(size: AppTheme.Typography.title)
                    .foregroundStyle(palette.accent)
            }
            .accessibilityHidden(true)
    }
}

/// The runner's reported count as a determinate bar, e.g. 3 of 8.
struct PhaseWorkingProgressBar: View {
    let progress: PhaseWorkActivity.UnitProgress

    var body: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .accessibilityHidden(true)
            Text(progress.text)
                .interfaceFont(size: AppTheme.Typography.ui)
                .monospacedDigit()
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Progress"))
        .accessibilityValue(progress.text)
    }
}

/// Stops the AI task that produces the shown phase.
struct PhaseWorkingStopButton: View {
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        Button { editor.stopRunningAgentWork() } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "stop.fill").accessibilityHidden(true)
                Text("Stop")
            }
        }
            .buttonStyle(.capsule(.secondary, size: .regular))
            .help("Stop the AI task. Work it already saved stays in the project.")
            .reviewAcceptanceProbe("production.working.stop")
    }
}

/// A phase without a result while the AI produces it: what happens now, how long it runs, and the
/// shape of the result to come. Replaces the phase's idle empty state and its direction input.
struct PhaseWorkingView: View {
    let work: PhaseWorkActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Scrolls only where its container is too short, e.g. above the dock or at larger text sizes.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .preference(key: PhaseWorkShownKey.self, value: true)
    }

    private var content: some View {
        VStack(spacing: AppTheme.Spacing.xlXxl) {
            VStack(spacing: AppTheme.Spacing.mdLg) {
                PhaseWorkingRing()
                Text(work.title(hasResult: false))
                    .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .accessibilityAddTraits(.isHeader)
                    .reviewAcceptanceProbe("production.working", text: work.title(hasResult: false))
                PhaseWorkingStatusLine(work: work)
                if let failure = work.failure { PhaseWorkingFailure(message: failure) }
                if let progress = work.progress {
                    PhaseWorkingProgressBar(progress: progress)
                        .frame(maxWidth: AppTheme.WorkingState.skeletonMaxWidth / 2)
                }
            }
            .multilineTextAlignment(.center)
            skeleton
            HStack(spacing: AppTheme.Spacing.mdLg) {
                Label("Appears here for review when ready", systemImage: "checkmark")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                if work.canStop { PhaseWorkingStopButton() }
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.vertical, AppTheme.Spacing.xxl)
        .frame(maxWidth: .infinity)
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            skeletonBar(fraction: AppTheme.WorkingState.skeletonHeadingFraction,
                height: AppTheme.WorkingState.skeletonHeadingHeight)
            ForEach(AppTheme.WorkingState.skeletonLineFractions, id: \.self) { fraction in
                skeletonBar(fraction: fraction, height: AppTheme.WorkingState.skeletonLineHeight)
            }
            HStack(spacing: AppTheme.Spacing.md) {
                ForEach(0..<AppTheme.WorkingState.skeletonTileCount, id: \.self) { _ in
                    skeletonShape
                        .frame(maxWidth: .infinity)
                        .frame(height: AppTheme.WorkingState.skeletonTileHeight)
                }
            }
            .padding(.top, AppTheme.Spacing.sm)
            skeletonBar(fraction: AppTheme.WorkingState.skeletonClosingFraction,
                height: AppTheme.WorkingState.skeletonLineHeight)
        }
        .padding(AppTheme.Spacing.xl)
        .frame(maxWidth: AppTheme.WorkingState.skeletonMaxWidth)
        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg).fill(AppTheme.Background.raisedColor))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.mdLg)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
        .shimmering(active: !reduceMotion)
        .accessibilityHidden(true)
    }

    private func skeletonBar(fraction: CGFloat, height: CGFloat) -> some View {
        GeometryReader { geometry in
            skeletonShape.frame(width: geometry.size.width * fraction)
        }
        .frame(height: height)
    }

    private var skeletonShape: some View {
        RoundedRectangle(cornerRadius: AppTheme.Radius.xsSm).fill(AppTheme.Background.prominentColor)
    }
}

/// Running work on a phase that already has a result: shown above the result, which stays readable.
struct PhaseWorkingBanner: View {
    let work: PhaseWorkActivity

    var body: some View {
        HStack(spacing: AppTheme.Spacing.smMd) {
            PhaseWorkingIndicator()
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(work.title(hasResult: true))
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .reviewAcceptanceProbe("production.working", text: work.title(hasResult: true))
                PhaseWorkingStatusLine(work: work)
                if let failure = work.failure { PhaseWorkingFailure(message: failure) }
                if let progress = work.progress { PhaseWorkingProgressBar(progress: progress) }
                Text("The updated result appears here for review when ready.")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AppTheme.Spacing.none)
            if work.canStop { PhaseWorkingStopButton() }
        }
        .modifier(PhaseBannerChrome())
        .preference(key: PhaseWorkShownKey.self, value: true)
    }
}

/// Whether the shown surface displays the running work with its Stop itself.
struct PhaseWorkShownKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
