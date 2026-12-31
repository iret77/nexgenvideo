import SwiftUI

struct AgentLiveStatus: Equatable {
    enum State: Equatable {
        case working
        case streaming
        case waiting
        case failed
        case ready
        case unavailable
    }

    let state: State
    let title: String
    let detail: String?
    let canCancel: Bool
    let cancellationRequested: Bool
    let stopLabel: String
    /// The service already announced this status to VoiceOver.
    let isAnnounced: Bool

    init(
        state: State,
        title: String,
        detail: String? = nil,
        canCancel: Bool = false,
        cancellationRequested: Bool = false,
        stopLabel: String = String(localized: "Stop task"),
        isAnnounced: Bool = false
    ) {
        self.state = state
        self.title = title
        self.detail = detail
        self.canCancel = canCancel
        self.cancellationRequested = cancellationRequested
        self.stopLabel = stopLabel
        self.isAnnounced = isAnnounced
    }
}

struct AgentLiveStatusView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.interfaceScale) private var interfaceScale
    let status: AgentLiveStatus
    let onCancel: () -> Void
    let onOpenPipeline: (() -> Void)?

    init(status: AgentLiveStatus, onCancel: @escaping () -> Void = {}, onOpenPipeline: (() -> Void)? = nil) {
        self.status = status
        self.onCancel = onCancel
        self.onOpenPipeline = onOpenPipeline
    }

    private var iconColumnWidth: CGFloat { AppTheme.IconSize.sm * interfaceScale }

    // Detail lives in the status scroll region; title and actions keep their full height so Stop never scrolls away.
    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.smMd) {
                statusIcon
                    .frame(width: iconColumnWidth)
                    .accessibilityHidden(true)
                Text(status.title)
                    .interfaceFont(
                        size: AppTheme.Typography.ui,
                        weight: AppTheme.FontWeight.semibold
                    )
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(status.title)
                    .reviewAcceptanceProbe("agent.live.title", text: status.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if onOpenPipeline != nil || status.canCancel {
                WrapLayout(spacing: AppTheme.Spacing.sm) { actions }
                    .padding(.leading, iconColumnWidth + AppTheme.Spacing.smMd)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, AppTheme.Spacing.mdLg)
        .padding(.vertical, AppTheme.Spacing.sm)
        .frame(maxWidth: AppTheme.Layout.chatColumnMax, alignment: .leading)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(AppTheme.Background.surfaceColor)
        .onChange(of: status.title) { _, title in
            guard !status.isAnnounced else { return }
            AccessibilityNotification.Announcement(title).post()
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let onOpenPipeline {
            Button("Open Production", systemImage: "arrow.right", action: onOpenPipeline)
                .buttonStyle(.capsule(.secondary, size: .small))
                .reviewAcceptanceProbe("agent.open-production")
        }
        if status.canCancel {
            Button(status.cancellationRequested ? String(localized: "Stopping…") : status.stopLabel) {
                onCancel()
            }
            .buttonStyle(.capsule(.secondary, size: .small))
            .disabled(status.cancellationRequested)
            .accessibilityLabel(
                status.cancellationRequested
                    ? "Cancellation requested"
                    : status.stopLabel
            )
            .accessibilityIdentifier("agent.stop")
            .background {
                if WorkspaceUIAcceptance.isRequested {
                    AppRelaunchClickProbe(identifier: "agent.stop", acceptanceState: !status.cancellationRequested,
                                          acceptanceText: status.stopLabel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
            .help("Stops the current task. Submitted provider jobs may continue.")
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status.state {
        case .working, .streaming:
            if reduceMotion {
                Image(systemName: "circle.dotted.circle")
                    .interfaceFont(
                        size: AppTheme.Typography.ui,
                        weight: AppTheme.FontWeight.semibold
                    )
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
        case .waiting:
            // Waiting for the user is signalled at the point of work; the status only names it.
            Image(systemName: "clock.fill")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Status.errorColor)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Status.successColor)
        case .unavailable:
            Image(systemName: "gearshape.fill")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
        }
    }

    private var titleColor: Color {
        switch status.state {
        case .failed: AppTheme.Status.errorColor
        default: AppTheme.Text.secondaryColor
        }
    }
}

struct AgentLiveStatusDetailView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let detail: String?

    private var iconColumnWidth: CGFloat { AppTheme.IconSize.sm * interfaceScale }

    var body: some View {
        if let detail, !detail.isEmpty {
            Text(detail)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("agent.live.detail", text: detail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, iconColumnWidth + AppTheme.Spacing.smMd)
                .padding(.horizontal, AppTheme.Spacing.mdLg)
                .padding(.bottom, AppTheme.Spacing.sm)
                .frame(maxWidth: AppTheme.Layout.chatColumnMax, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(AppTheme.Background.surfaceColor)
        }
    }
}
