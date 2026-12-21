import SwiftUI

struct ActivityCardChrome: ViewModifier {
    let fill: Color
    let border: Color

    func body(content: Content) -> some View {
        content
            .padding(AppTheme.ActivityPanel.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppTheme.ActivityPanel.cardRadius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.ActivityPanel.cardRadius, style: .continuous)
                .strokeBorder(border, lineWidth: AppTheme.BorderWidth.thin)
                .allowsHitTesting(false)
                .accessibilityHidden(true))
    }
}

/// Tabs of the AI activity panel, each an icon above its label.
struct AgentActivityTabBar: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let selection: AgentActivityTab
    let onSelect: (AgentActivityTab) -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xxs) {
            ForEach(AgentActivityTab.allCases) { tab in
                let selected = tab == selection
                Button { onSelect(tab) } label: {
                    VStack(spacing: AppTheme.Spacing.xxs) {
                        Image(systemName: tab.systemImage)
                            .interfaceFont(size: AppTheme.ActivityPanel.tabSymbolSize)
                            .frame(height: AppTheme.ActivityPanel.tabSymbolHeight * interfaceScale)
                            .accessibilityHidden(true)
                        Text(tab.title)
                            .interfaceFont(size: AppTheme.Typography.metadata)
                            .lineLimit(1)
                            .reviewAcceptanceProbe("\(tab.probe).label", text: tab.title)
                    }
                    .foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.tertiaryColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppTheme.Spacing.sm)
                    .background(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous)
                        .fill(selected ? AppTheme.Text.primaryColor.opacity(AppTheme.ActivityPanel.tabSelectedFill)
                            : AppTheme.Background.clearColor))
                    .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .background {
                    if WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested || ChatHangReplay.isRequested {
                        AppRelaunchClickProbe(identifier: tab.probe, acceptanceState: true,
                            acceptanceText: selected ? "selected" : nil)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.smMd)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "AI activity sections"))
    }
}

/// One node per runner-emitted stage: done is a filled check, current a pulsing ring, open a dashed circle.
struct AgentStageStepper: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let progress: AgentStageProgress
    let accent: Color
    let onAccent: Color

    var body: some View {
        HStack(spacing: AppTheme.Spacing.none) {
            ForEach(Array(progress.nodes.enumerated()), id: \.offset) { index, node in
                if index > 0 {
                    Rectangle()
                        .fill(node == .open ? AppTheme.Text.primaryColor.opacity(AppTheme.ActivityPanel.stageTrackOpacity) : accent)
                        .frame(height: AppTheme.ActivityPanel.stageConnectorHeight)
                        .frame(maxWidth: .infinity)
                }
                nodeView(node)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Stage progress"))
        .accessibilityValue(progress.label)
    }

    @ViewBuilder private func nodeView(_ node: AgentStageProgress.Node) -> some View {
        let size = AppTheme.ActivityPanel.stageNodeSize * interfaceScale
        switch node {
        case .done:
            Image(systemName: "checkmark")
                .interfaceFont(size: AppTheme.ActivityPanel.stageCheckSize, weight: AppTheme.FontWeight.bold)
                .foregroundStyle(onAccent)
                .frame(width: size, height: size)
                .background(Circle().fill(accent))
        case .current:
            Circle()
                .strokeBorder(accent, lineWidth: AppTheme.BorderWidth.thick)
                .background(Circle().fill(AppTheme.Background.surfaceColor))
                .frame(width: size, height: size)
                .background(AgentStagePulse(color: accent))
        case .open:
            let openSize = AppTheme.ActivityPanel.stageOpenNodeSize * interfaceScale
            Circle()
                .strokeBorder(AppTheme.Text.primaryColor.opacity(AppTheme.ActivityPanel.stageOpenOpacity),
                    style: StrokeStyle(lineWidth: AppTheme.BorderWidth.medium, dash: AppTheme.Border.shortDash))
                .frame(width: openSize, height: openSize)
        }
    }
}

/// The expanding ring around the current stage; absent under Reduce Motion.
private struct AgentStagePulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: Color
    @State private var expanded = false

    var body: some View {
        Circle()
            .stroke(color, lineWidth: AppTheme.BorderWidth.thick)
            .scaleEffect(expanded ? AppTheme.ActivityPanel.stagePulseScale : 1)
            .opacity(reduceMotion || expanded ? AppTheme.Opacity.transparent : AppTheme.ActivityPanel.liveBorderOpacity)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: AppTheme.ActivityPanel.stagePulseDuration).repeatForever(autoreverses: false)) {
                    expanded = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// Live card of a running pipeline phase. Progress comes only from runner stage boundaries.
struct AgentPhaseRunCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.interfaceScale) private var interfaceScale
    let phase: String
    let stageTitle: String
    let progress: AgentStageProgress?
    let accent: Color
    let onAccent: Color
    /// Nil when no agent runs beside the phase, so there is nothing to stop.
    let stopLabel: String?
    let approvalBlocked: Bool
    let onStop: () -> Void
    let onOpenProduction: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.ActivityPanel.cardSpacing) {
            header
            if let onOpenProduction {
                Button(action: onOpenProduction) {
                    Label(String(localized: "Open Production"), systemImage: "arrow.right")
                }
                .buttonStyle(.capsule(.secondary, size: .small))
                .reviewAcceptanceProbe("agent.open-production")
            }
            if let progress {
                AgentStageStepper(progress: progress, accent: accent, onAccent: onAccent)
            }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(stageTitle)
                    .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("agent.live.detail", text: stageTitle)
                if let progress {
                    Text(progress.label)
                        .interfaceFont(size: AppTheme.FontSize.sm)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .monospacedDigit()
                        .reviewAcceptanceProbe("agent.live.stage", text: progress.label)
                }
            }
            .accessibilityElement(children: .combine)
            if stopLabel != nil {
                AgentActivityHint(systemImage: "info.circle", text: String(localized: "Keeps running if you stop the agent"))
            }
            if approvalBlocked {
                AgentActivityHint(systemImage: "lock", text: String(localized: "Approval opens when this phase finishes"))
            }
        }
        .modifier(ActivityCardChrome(fill: AppTheme.Background.raisedColor,
            border: accent.opacity(AppTheme.ActivityPanel.liveBorderOpacity)))
        .reviewAcceptanceProbe("agent.card.phase")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Running now"))
        .onChange(of: stageTitle) { _, title in
            AccessibilityNotification.Announcement(title).post()
        }
    }

    // The stop button sits beside the title only while the title fits on one line; otherwise below it.
    private var header: some View {
        WrapLayout(spacing: AppTheme.Spacing.md, trailingLastItem: true) {
            HStack(spacing: AppTheme.Spacing.md) {
                Image(systemName: AgentPhaseSymbol.name(for: phase))
                    .interfaceFont(size: AppTheme.ActivityPanel.phaseSymbolSize)
                    .foregroundStyle(accent)
                    .frame(width: AppTheme.ActivityPanel.phaseTileSize * interfaceScale,
                           height: AppTheme.ActivityPanel.phaseTileSize * interfaceScale)
                    .background(RoundedRectangle(cornerRadius: AppTheme.ActivityPanel.phaseTileRadius, style: .continuous)
                        .fill(accent.opacity(AppTheme.ActivityPanel.tintOpacity)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(PhaseDisplay.label(phase))
                        .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .reviewAcceptanceProbe("agent.live.title", text: PhaseDisplay.label(phase))
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Group {
                            if reduceMotion {
                                Image(systemName: "circle.dotted.circle")
                                    .interfaceFont(size: AppTheme.FontSize.sm, weight: AppTheme.FontWeight.semibold)
                            } else {
                                ProgressView().controlSize(.mini)
                            }
                        }
                        .accessibilityHidden(true)
                        Text("Running")
                            .interfaceFont(size: AppTheme.FontSize.sm)
                            .lineLimit(1)
                            .reviewAcceptanceProbe("agent.live.running", text: String(localized: "Running"))
                    }
                    .foregroundStyle(accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let stopLabel {
                stopButton(stopLabel)
                    .frame(minHeight: AppTheme.ActivityPanel.phaseTileSize * interfaceScale)
            }
        }
    }

    private func stopButton(_ label: String) -> some View {
        Button(action: onStop) {
            Label(label, systemImage: "stop.fill")
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.capsule(.secondary, size: .small))
        .accessibilityIdentifier("agent.stop")
        .background {
            if WorkspaceUIAcceptance.isRequested {
                AppRelaunchClickProbe(identifier: "agent.stop", acceptanceState: true, acceptanceText: label)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
        }
        .help("Stops the agent. The phase keeps running.")
    }
}

/// A small secondary line that explains one condition, never appended to another text.
struct AgentActivityHint: View {
    let systemImage: String
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).accessibilityHidden(true)
        }
        .interfaceFont(size: AppTheme.Typography.metadata)
        .foregroundStyle(AppTheme.Text.tertiaryColor)
    }
}

/// An open decision as a first-class state: what needs the user, and one way to get there.
struct AgentDecisionCard: View {
    let prompt: AgentDecisionPrompt
    /// The card is the panel's live status when nothing else runs.
    let isLiveStatus: Bool
    let onGoToDecision: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
                Image(systemName: "exclamationmark.circle.fill")
                    .interfaceFont(size: AppTheme.Typography.reading)
                    .foregroundStyle(AppTheme.Status.warningColor)
                    .accessibilityLabel(String(localized: "Needs you"))
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(prompt.title)
                        .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .reviewAcceptanceProbe(isLiveStatus ? "agent.live.title" : "agent.decision.title", text: prompt.title)
                    Text(prompt.detail)
                        .interfaceFont(size: AppTheme.FontSize.sm)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .reviewAcceptanceProbe("agent.decision.detail", text: prompt.detail)
                }
            }
            .accessibilityElement(children: .combine)
            Button(action: onGoToDecision) {
                Label(String(localized: "Go to decision"), systemImage: "arrow.right")
            }
            .buttonStyle(.capsule(.prominent, size: .small))
            .reviewAcceptanceProbe("agent.go-to-decision")
        }
        .modifier(ActivityCardChrome(fill: AppTheme.Background.raisedColor,
            border: AppTheme.Status.warningColor.opacity(AppTheme.ActivityPanel.liveBorderOpacity)))
        .reviewAcceptanceProbe("agent.card.decision")
        .accessibilityElement(children: .contain)
    }
}

/// The newest finished result: outcome, checked facts, the next phase, and the prose behind Full message.
struct AgentLastResultCard: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let result: AgentLastResult
    let next: AgentNextPhase?
    let accent: Color
    let toolResults: [String: ToolRunResult]
    @State private var width: CGFloat?

    private var stacked: Bool {
        width.map { $0 < AppTheme.ActivityPanel.compactContentWidth * interfaceScale + 3 * AppTheme.Spacing.smMd } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            if stacked {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    eyebrow
                    HStack(spacing: AppTheme.Spacing.smMd) {
                        badge
                        title
                    }
                }
            } else {
                HStack(spacing: AppTheme.Spacing.smMd) {
                    badge
                    title
                    eyebrow
                }
            }
            if let summary = result.summary {
                AgentResultFactList(facts: summary.facts, width: width, probePrefix: "agent.result.fact")
            }
            if let next {
                nextRow(next)
            }
            if let prose = result.prose {
                DisclosureSection("Full message", probe: "agent.result.full") {
                    AgentMessageView(message: prose, toolResults: toolResults)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(ActivityCardChrome(fill: AppTheme.Background.surfaceColor, border: AppTheme.Border.subtleColor))
        .reviewAcceptanceProbe("agent.card.result")
        .modifier(GenerationBatchRuntimeProbe(identifier: "agent.result.\(result.message.id.uuidString)",
            enabled: WorkspaceUIAcceptance.isRequested))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Last result"))
    }

    private var badge: some View {
        AgentResultOutcomeBadge(glyph: result.summary?.outcome.glyph ?? AgentResultGlyph(symbol: "text.bubble",
            color: AppTheme.Text.tertiaryColor, label: String(localized: "Message")))
    }

    private var title: some View {
        Text(result.title)
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .fixedSize(horizontal: false, vertical: true)
            .reviewAcceptanceProbe("agent.result.title", text: result.title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private var eyebrow: some View {
        Text("Last result")
            .interfaceFont(size: AppTheme.Typography.metadata)
            .foregroundStyle(AppTheme.Text.mutedColor)
            .lineLimit(1)
            .fixedSize()
            .reviewAcceptanceProbe("agent.result.eyebrow", text: String(localized: "Last result"))
    }

    private func nextRow(_ next: AgentNextPhase) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            AgentCardHairline()
            Group {
                if stacked {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        nextPhase(next)
                        nextState(next)
                    }
                } else {
                    HStack(spacing: AppTheme.Spacing.smMd) {
                        nextPhase(next)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        nextState(next)
                    }
                }
            }
            .interfaceFont(size: AppTheme.FontSize.sm)
            .accessibilityElement(children: .combine)
            .reviewAcceptanceProbe("agent.result.next", text: [PhaseDisplay.label(next.phase), next.state?.label]
                .compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func nextPhase(_ next: AgentNextPhase) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
            Image(systemName: "arrow.right")
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("Next")
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            Text(PhaseDisplay.label(next.phase))
                .fontWeight(AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(stacked ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func nextState(_ next: AgentNextPhase) -> some View {
        if let state = next.state {
            Text(state.label)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(color(for: state))
                .lineLimit(1)
        }
    }

    private func color(for state: AgentNextPhase.State) -> Color {
        switch state {
        case .running, .inProgress: accent
        case .needsYou, .needsRevision: AppTheme.Status.warningColor
        case .failed: AppTheme.Status.errorColor
        }
    }
}
