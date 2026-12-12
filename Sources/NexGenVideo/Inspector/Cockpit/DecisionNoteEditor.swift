import SwiftUI
import NexGenEngine

@Observable
final class DecisionNoteDraft {
    enum Action: String { case changes, direction }
    let phase: String
    let action: Action
    var text = ""
    var base = ""
    var isOpen = false
    var error: String?
    var submitting = false

    init(phase: String, action: Action) { self.phase = phase; self.action = action }

    func open(base: String) {
        if text.isEmpty { self.base = base }
        error = nil
        isOpen = true
    }

    func accepted() { text = ""; error = nil; base = ""; isOpen = false }
}

extension EditorViewModel {
    func decisionBase(phase: String) -> String {
        guard let root = workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return "" }
        return agentService.decisionBase(phase: phase, dataRoot: root)
    }

    func decisionPhaseLabel(_ phase: String) -> String {
        let label = PhaseDisplay.label(phase)
        guard let root = workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              let version = PhaseArtifactVersion.current(phase: phase, dataRoot: root) else { return label }
        return "\(label) v\(version)"
    }

    @discardableResult
    func submitDecisionNote(_ draft: DecisionNoteDraft, approvalID: String? = nil) async -> Bool {
        guard !draft.submitting, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        draft.submitting = true
        defer { draft.submitting = false }
        let accepted: Bool
        if let approvalID {
            let result = await agentService.resolveGate(.changesRequested(note: draft.text), approvalID: approvalID)
            accepted = result?.isError == false
        } else {
            guard agentService.newWorkBlockReason == nil else {
                draft.error = agentService.sendRefusalReason
                return false
            }
            accepted = agentService.sendWorkOrder(.init(title: draft.action == .changes
                ? "Revise \(PhaseDisplay.label(draft.phase))" : "Start \(PhaseDisplay.label(draft.phase))",
                systemImage: "pencil", prompt: draft.action == .changes
                    ? "Revise the current \(draft.phase) using the user's direction verbatim. Write a new version where versioned and present it for review. Never approve it yourself."
                    : "Start the current \(draft.phase) using its required workflow and approved inputs. Present the result for review; never approve it yourself.",
                phase: draft.phase), direction: draft.text, mentions: [])
            if accepted { didStartProductionTurn() }
        }
        if accepted { draft.accepted() }
        else { draft.error = agentService.gateApprovalError ?? agentService.sendRefusalReason }
        return accepted
    }
}

struct DecisionNoteEditor: View {
    @Bindable var draft: DecisionNoteDraft
    let phaseLabel: String
    let currentBase: String
    var blockingReason: String?
    var cancel: () -> Void
    var submit: () async -> Void
    @FocusState private var focused: Bool
    @Environment(\.generationDecisionMaximumHeight) private var availableHeight
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text(draft.action == .changes ? "Request changes to \(phaseLabel)" : "Add direction for \(phaseLabel)")
                        .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
                        .accessibilityAddTraits(.isHeader)
                    ScopeChip(text: phaseLabel)
                    if draft.base != currentBase {
                        Text("The document changed since you wrote this. Review your note before sending.")
                            .foregroundStyle(AppTheme.Status.warningColor)
                    }
                    AgentDialogTextField(placeholder: "Describe what you want the AI to do…", text: $draft.text, lines: 3...8)
                        .focused($focused)
                        .accessibilityLabel("Direction for \(phaseLabel)")
                        .reviewAcceptanceProbe("production.note.field", text: draft.text)
                    if let message = draft.error ?? blockingReason {
                        Text(message).foregroundStyle(AppTheme.Status.warningColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .reviewAcceptanceProbe("production.note.error", text: message)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
                Button("Cancel", action: cancel)
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                    .disabled(draft.submitting)
                    .reviewAcceptanceProbe("production.note.cancel")
                Button(draft.action == .changes ? "Send to AI" : "Start with direction") { send() }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.submitting || blockingReason != nil || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .reviewAcceptanceProbe("production.note.send", state: !draft.submitting && blockingReason == nil && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .frame(height: availableHeight ?? AppTheme.ComponentSize.agentDecisionMaxHeight * scale)
        .onAppear { focused = true }
    }

    private func send() {
        guard !draft.submitting, blockingReason == nil else { return }
        Task { await submit() }
    }
}

extension EditorViewModel {
    var pendingBriefEdits: String? {
        guard let brief else { return nil }
        return storyPanelDrafts.unappliedCommand(against: brief)
    }
}

struct BriefEditsDecision: View {
    let command: String
    @Environment(EditorViewModel.self) private var editor
    @State private var failure: String?
    @State private var submitting = false

    private var blocker: String? {
        if let gate = editor.agentService.pendingGateApproval, gate.phase == "brief", !gate.isRewind {
            return editor.agentService.gateApprovalIsWriting ? "Wait for the Brief approval to finish." : nil
        }
        return editor.agentService.newWorkBlockReason
    }

    var body: some View {
        DecisionBar(systemImage: "pencil.circle", tint: editor.projectPalette.accent, title: "You changed the Brief.") {
            Text(failure ?? blocker ?? "Apply these changes before approving the Brief.")
        } details: { EmptyView() } secondary: {
            Button("Discard") { if let brief = editor.brief { editor.storyPanelDrafts.discard(brief: brief) } }
                .disabled(submitting)
                .reviewAcceptanceProbe("production.brief.discard")
        } primary: {
            Button("Apply changes") {
                guard !submitting, blocker == nil else { return }
                submitting = true
                Task {
                    let draft = DecisionNoteDraft(phase: "brief", action: .changes)
                    draft.text = command
                    let accepted = await editor.submitDecisionNote(draft,
                        approvalID: editor.agentService.pendingGateApproval?.phase == "brief" ? editor.agentService.pendingGateApproval?.id : nil)
                    if accepted, let brief = editor.brief { editor.storyPanelDrafts.discard(brief: brief) }
                    else { failure = draft.error }
                    submitting = false
                }
            }
            .disabled(submitting || blocker != nil)
            .reviewAcceptanceProbe("production.brief.apply", state: !submitting && blocker == nil)
        }
    }
}
