import SwiftUI

/// Commits a deferred gate only after the user approves it here.
struct GateApprovalCard: View {
    let approval: GateApproval
    let error: String?
    let isWorking: Bool
    var isBlocked: Bool = false
    let onApprove: @MainActor (String) async -> Void
    let onDecline: (String) -> Void
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.productionDecisionCompact) private var compact
    @State private var review = GateReviewModel()
    @State private var approving = false
    @State private var refusal: String?
    @State private var showsDiagnostics = false
    @State private var showsChanges = false
    @State private var showsReviewDetails = false
    @FocusState private var changesFocused: Bool

    private var draft: DecisionNoteDraft { editor.decisionNoteDraft(phase: approval.phase, action: .changes) }
    private var isStale: Bool { !editor.agentService.gateRequestLooksCurrent(approval) }
    private var isShown: Bool { !editor.offersReviewSurface(for: approval.phase) }

    private struct ReadinessKey: Equatable {
        let approvalID: String
        let engineRevision: Int
        let blocked: Bool
        let timeline: Timeline?
        let media: [String: URL]?
    }

    private var readinessKey: ReadinessKey {
        .init(approvalID: approval.id, engineRevision: editor.engineStateRevision, blocked: isBlocked,
            timeline: approval.phase == "render" ? editor.timeline : nil,
            media: approval.phase == "render" ? Dictionary(editor.mediaAssets.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first }) : nil)
    }

    private var reviewHint: String {
        approval.isRewind ? "Inspect the approved work before allowing a revision." : "Review in \(PipelineSurfaceRouting.agentReviewSurface(for: approval.phase)) before approving."
    }

    private var control: GateApprovalControlState {
        .resolve(reviewChecking: review.isChecking, reviewReady: review.isReady, reviewBlocker: review.blocker,
                 shared: editor.phaseApprovalReadiness.verdict(phase: approval.phase, rewind: approval.isRewind, editor: editor))
    }

    private var reviewStatusText: String {
        if isBlocked { return "\(approval.phaseLabel) is still being processed. Approval is not available yet." }
        let state = control
        if state.isChecking {
            return approval.isRewind ? "Checking whether a revision can start…"
                : "Checking whether \(approval.phaseLabel) can be approved…"
        }
        if let blocker = state.blocker { return blocker }
        return approval.isRewind ? "Confirm only if you want to revise this approved work."
            : "Review \(approval.phaseLabel), then approve here to continue."
    }

    var body: some View {
        Group {
            if isStale {
                DecisionBar(systemImage: "exclamationmark.triangle", tint: AppTheme.Status.warningColor,
                            title: "This request is out of date") {
                    Text("Review the current document before requesting approval again.")
                } details: { EmptyView() } secondary: { EmptyView() } primary: {
                    Button("Dismiss") { Task { await editor.agentService.resolveGate(.dismissed, approvalID: approval.id) } }
                        .disabled(isWorking)
                        .reviewAcceptanceProbe("agent.gate.dismiss")
                }
            } else if !isShown && !approval.isRewind {
                DecisionBar(systemImage: "person.crop.circle.badge.checkmark", tint: AppTheme.Status.warningColor,
                            title: "\(approval.versionedPhaseLabel) waits for your approval") {
                    Text("Show the document to review this version.")
                } details: { EmptyView() } secondary: { EmptyView() } primary: {
                    showButton
                }
            } else if draft.isOpen && !approval.isRewind {
                DecisionNoteEditor(draft: draft, phaseLabel: approval.versionedPhaseLabel,
                    currentBase: editor.decisionBase(phase: approval.phase),
                    blockingReason: isWorking || isBlocked ? "Finish the current phase operation before sending changes." : nil,
                    cancel: { draft.isOpen = false; changesFocused = true },
                    submit: { await editor.submitDecisionNote(draft, approvalID: approval.id) })
            } else if compact { compactCard }
            else { expandedCard }
        }
        .task(id: readinessKey) {
            refusal = nil
            let shared = editor.phaseApprovalReadiness
            shared.refresh(phase: GateApprovalControlState.sharedCheckPhase(state: editor.projectState, lastChecked: shared.phase),
                           editor: editor)
            await review.refresh(approval: approval, editor: editor)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(approval.decisionTitle)
        .reviewAcceptanceProbe("agent.gate.title", text: isStale ? "This request is out of date" : approval.decisionTitle)
        .sheet(isPresented: $showsReviewDetails) {
            ProductionDecisionReview(title: approval.decisionTitle, identifier: "agent.gate", runtimeEvidenceEnabled: evidenceEnabled) {
                ScrollView {
                    summary.frame(maxWidth: .infinity, alignment: .leading)
                }
            } footer: {
                EmptyView()
            }
        }
    }

    // The Production dock's decision bar: the question, one line, the review behind Details, the actions.
    private var compactCard: some View {
        DecisionBar(systemImage: approval.isRewind ? "arrow.uturn.backward.circle" : "person.crop.circle.badge.checkmark",
                    tint: AppTheme.Status.warningColor, title: "\(approval.decisionTitle)?") {
            if let line = compactLine {
                Text(line.text)
                    .foregroundStyle(line.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("agent.gate.line", text: line.text)
            }
        } details: {
            DecisionInfoButton { showsReviewDetails = true }
                .accessibilityIdentifier("agent.gate.review.open")
                .background { acceptanceProbe("review.open", enabled: true) }
        } secondary: {
            if approval.isRewind && !isShown { showButton }
            declineButton
            if !approval.isRewind { changesButton }
            if approval.isRewind { approveButton }
        } primary: {
            if !approval.isRewind { approveButton }
        }
    }

    private var compactLine: (text: String, color: Color)? {
        Self.compactLine(failure: refusal ?? error, reopenSummary: approval.reopenSummary, isBlocked: isBlocked,
            waiting: control.isReady ? nil : reviewStatusText, facts: [approvalNote, priorComparisonText].compactMap { $0 })
    }

    /// A result ready for approval with nothing to report needs no line under its title, as in the phase's own dock.
    static func compactLine(failure: String?, reopenSummary: String?, isBlocked: Bool, waiting: String?,
                            facts: [String]) -> (text: String, color: Color)? {
        if let failure { return (failure, AppTheme.Status.errorColor) }
        if let reopenSummary { return (reopenSummary, AppTheme.Text.secondaryColor) }
        if isBlocked { return ("Finish the running phase before approving.", AppTheme.Status.warningColor) }
        if let waiting { return (waiting, AppTheme.Text.secondaryColor) }
        return facts.isEmpty ? nil : (facts.joined(separator: "\n"), AppTheme.Text.primaryColor)
    }

    /// The dock names the phase on its Approve, whether the phase itself or the AI's request asks.
    static func compactActionTitle(_ approval: GateApproval) -> String {
        approval.isRewind ? approval.decisionTitle : PhaseApproveButton.decisionTitle(approval.phase)
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            header
            ScrollView {
                summary
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            if approval.isRewind && !isShown {
                showButton.buttonStyle(.capsule(.secondary, size: .regular))
            }
            footerRow
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxHeight: AppTheme.ComponentSize.agentDecisionMaxHeight)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .fill(AppTheme.Background.raisedColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .strokeBorder(editor.projectPalette.accent.opacity(AppTheme.Opacity.medium),
                              lineWidth: AppTheme.BorderWidth.thin)
        )
        .padding(.horizontal, AppTheme.Spacing.mdLg)
    }

    private var showButton: some View {
        Button("Show \(approval.phaseLabel)", systemImage: "arrow.right") { editor.revealReviewSurface(for: approval.phase) }
            .disabled(approval.isRewind && (isWorking || isBlocked))
            .reviewAcceptanceProbe("agent.gate.show-phase", text: approval.phaseLabel)
    }

    private var evidenceEnabled: Bool {
        WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested || GenerationBatchReviewSelfTest.isRequested
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "checkmark.seal")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(editor.projectPalette.accent)
            Text(approval.decisionTitle)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
            Spacer(minLength: AppTheme.Spacing.sm)
            Button { onDecline(approval.id) } label: {
                Image(systemName: "xmark")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            .buttonStyle(.plain)
            .disabled(isWorking || isBlocked)
            .help(approval.isRewind ? "Keep approved work" : "Later")
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            if let text = approval.reopenSummary {
                Text(text)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Approve the current \(approval.phaseLabel) as the basis for the next production step. This does not authorize generation costs.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .fixedSize(horizontal: false, vertical: true)
                if let line = approvalNote {
                    Text(line)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let comparison = priorComparisonText {
                    Text(comparison)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let changes = approval.priorChanges, !changes.lines.isEmpty {
                    DisclosureSection(isExpanded: $showsChanges) {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                            ForEach(Array(changes.lines.enumerated()), id: \.offset) { _, line in
                                Text("\(line.kind == .removed ? "−" : "+") \(line.number)  \(line.text)")
                                    .interfaceFont(size: AppTheme.Typography.metadata, design: .monospaced)
                                    .foregroundStyle(line.kind == .removed
                                        ? AppTheme.Status.errorColor : AppTheme.Status.successColor)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            if changes.isTruncated {
                                Text("Showing \(changes.lines.count) of \(changes.totalChangedLines) changed lines.")
                                    .interfaceFont(size: AppTheme.Typography.metadata)
                                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                            }
                        }
                    } label: {
                        Text("Show changes since your approval (\(changes.totalChangedLines) lines)")
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                }
            }
            Text(reviewStatusText)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if !approval.isRewind, let notes = approval.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                DisclosureSection(isExpanded: $showsDiagnostics) {
                    Text(notes)
                        .interfaceFont(size: AppTheme.Typography.metadata, design: .monospaced)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } label: {
                    Text("Approval notes")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
            Text(reviewHint)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if let message = refusal ?? error {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, AppTheme.Spacing.xxs)
            }
            if isBlocked {
                Text("Finish the running phase before approving.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.warningColor)
            }
        }
    }

    /// Read from the shared check, which every approval of this phase shows.
    private var approvalNote: String? {
        let shared = editor.phaseApprovalReadiness
        return !approval.isRewind && shared.phase == approval.phase ? shared.approval.note : nil
    }

    private var priorComparisonText: String? {
        switch approval.priorComparison {
        case nil: nil
        case .identical:
            "Unchanged since your earlier approval. The host compared the exact bytes."
        case .changed(let reason?) where !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            "Changed since your earlier approval. Revision reason: \(reason)"
        case .changed:
            "Changed since your earlier approval. Review the new version before approving."
        }
    }

    private var footerRow: some View {
        approvalActions
    }

    private var approvalActions: some View {
        WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
            declineButton
                .buttonStyle(.capsule(.secondary, size: .regular))
            if !approval.isRewind { changesButton.buttonStyle(.capsule(.secondary, size: .regular)) }
            approveButton
                .buttonStyle(.capsule(approval.isRewind ? .secondary : .prominent, size: .regular))
        }
    }

    private var declineButton: some View {
        let label = approval.isRewind ? "Keep \(approval.phaseLabel)" : "Later"
        return Button(label) { onDecline(approval.id) }
            .disabled(isWorking)
            .background { acceptanceProbe("decline", enabled: !isWorking, text: label) }
    }

    private var changesButton: some View {
        Button("Request changes…") { draft.open(base: editor.decisionBase(phase: approval.phase)) }
            .disabled(isWorking || isBlocked || !control.isReady)
            .focused($changesFocused)
            .reviewAcceptanceProbe("agent.gate.changes", state: !isWorking && !isBlocked && control.isReady)
    }

    private var approveButton: some View {
        Button {
            let selectedApproval = approval
            guard !approving, editor.agentService.gateBindingIsCurrent(selectedApproval),
                  approval.isRewind || isShown else { return }
            approving = true
            refusal = nil
            Task {
                defer { approving = false }
                // Background re-checks can supersede the card's check; the click keeps its own verdict.
                for _ in 0..<3 {
                    guard await review.refresh(approval: selectedApproval, editor: editor) else { continue }
                    guard review.isReady, review.readyApprovalID == selectedApproval.id else { return }
                    switch await editor.phaseApprovalReadiness.check(phase: selectedApproval.phase,
                                                                     rewind: selectedApproval.isRewind, editor: editor) {
                    case .ready:
                        guard selectedApproval.isRewind || !editor.offersReviewSurface(for: selectedApproval.phase),
                              editor.agentService.pendingGateApproval?.id == selectedApproval.id,
                              editor.agentService.gateBindingIsCurrent(selectedApproval) else { return }
                        if !selectedApproval.isRewind {
                            do { try editor.requireAppliedBriefEdits(phase: selectedApproval.phase) }
                            catch { refusal = error.localizedDescription; return }
                        }
                        await onApprove(selectedApproval.id)
                        return
                    case .blocked(let reason): refusal = reason
                    case .checking: continue
                    }
                    break
                }
                if refusal == nil { refusal = "The check could not finish. Choose \(selectedApproval.decisionTitle) again." }
                // The card, dock and workflow list share one verdict; recheck it so the control shows this refusal.
                let shared = editor.phaseApprovalReadiness
                shared.refresh(phase: GateApprovalControlState.sharedCheckPhase(state: editor.projectState, lastChecked: shared.phase),
                               editor: editor, force: true)
            }
        } label: {
            if isWorking || approving {
                ProgressView()
                    .controlSize(.small)
            } else if compact {
                Text(Self.compactActionTitle(approval))
            } else {
                Text(approval.decisionTitle)
            }
        }
            .disabled(!control.isEnabled(isWorking: isWorking || approving, isBlocked: isBlocked))
            .background {
                acceptanceProbe("approve", enabled: control.isEnabled(isWorking: isWorking || approving, isBlocked: isBlocked),
                    text: refusal ?? control.probeText)
            }
            .accessibilityHint(
                isBlocked ? "Finish the running phase before approving" : ""
            )
    }

    @ViewBuilder
    private func acceptanceProbe(_ part: String, enabled: Bool, text: String? = nil) -> some View {
        if evidenceEnabled {
            AppRelaunchClickProbe(identifier: "agent.gate.\(part)", acceptanceState: enabled, acceptanceText: text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }
}

extension EditorViewModel {
    func revealReviewSurface(for phase: String) {
        if productionSelectedPhase != phase { inspectProductionShot() }
        selectProductionPhase(phase)
        setWorkspaceFocus(.production)
    }

    /// Where the paid request waiting for approval puts its result; a sketch lands on the Storyboard, not on the phase that asked.
    var pendingGenerationResultPhase: String? {
        if let batch = generationBatchCoordinator.pending { return batch.resultSurfacePhase }
        return agentService.pendingSpendResultPhase
    }

    /// Approving opens the page the result appears on.
    func revealPendingGenerationResult() {
        if let phase = pendingGenerationResultPhase { revealReviewSurface(for: phase) }
    }

    func selectProductionPhase(_ phase: String) {
        if productionSelectedPhase != phase { closeProductionPhaseObject() }
        let route = PipelineSurfaceRouting.route(for: phase, contract: uiContract,
            availablePackSurfaces: availableCockpitPackSurfaces)
        switch route?.destination {
        case .tab(let tab):
            cockpitTab = tab
            cockpitPackSurfaceID = nil
        case .pack(let id, _):
            cockpitTab = .pipeline
            cockpitPackSurfaceID = id
        case nil:
            cockpitTab = .pipeline
            cockpitPackSurfaceID = nil
        }
        productionSelectedPhase = phase
    }
}
