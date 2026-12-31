import SwiftUI
import NexGenEngine

@Observable
final class DecisionNoteDraft {
    enum Action: String { case changes, direction }
    let phase: String
    let action: Action
    var text = ""
    private(set) var base: String?
    var isOpen = false
    var error: String?
    var submitting = false
    /// Cancel gives the keyboard focus back to the action that opened the note.
    var returnsFocus = false

    init(phase: String, action: Action) { self.phase = phase; self.action = action }

    func open(base: String) {
        if self.base == nil || text.isEmpty { self.base = base }
        error = nil
        isOpen = true
    }

    func cancel() { isOpen = false; returnsFocus = true }

    func accepted() { text = ""; error = nil; base = nil; isOpen = false }
}

extension EditorViewModel {
    func decisionBase(phase: String) -> String {
        guard let root = agentService.shownDataRoot() else { return "" }
        return agentService.decisionBase(phase: phase, dataRoot: root)
    }

    func decisionPhaseLabel(_ phase: String) -> String {
        let label = PhaseDisplay.label(phase)
        guard let root = agentService.shownDataRoot(),
              let version = agentService.shownArtifactVersion(phase: phase, dataRoot: root) else { return label }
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
            if draft.action == .direction {
                accepted = continueProductionPhase(draft.phase, direction: draft.text)
            } else {
                accepted = agentService.sendWorkOrder(.init(title: "Revise \(PhaseDisplay.label(draft.phase))",
                    systemImage: "pencil",
                    prompt: "Revise the current \(draft.phase) using the user's direction verbatim. Write a new version where versioned and present it for review. Never approve it yourself.",
                    phase: draft.phase), direction: draft.text, mentions: [])
                if accepted { didStartProductionTurn() }
            }
        }
        if accepted { draft.accepted() }
        else { draft.error = agentService.gateApprovalError ?? agentService.sendRefusalReason }
        return accepted
    }
}

/// Marks the note's own text field, whose field editor AppKit shares with every other field in the window.
@MainActor
final class NoteFieldAnchor {
    weak var view: NSView?

    func holds(_ fieldEditor: NSView) -> Bool {
        guard let view, let window = view.window, fieldEditor.window === window else { return false }
        // The clip view shows the edited lines; the editor itself is taller once a long note scrolls.
        let shown = fieldEditor.superview ?? fieldEditor
        let center = shown.convert(NSPoint(x: shown.bounds.midX, y: shown.bounds.midY), to: nil)
        return view.convert(view.bounds, to: nil).contains(center)
    }
}

private struct NoteFieldAnchorView: NSViewRepresentable {
    let anchor: NoteFieldAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

struct DecisionNoteEditor: View {
    @Bindable var draft: DecisionNoteDraft
    let phaseLabel: String
    let currentBase: String
    var blockingReason: String?
    var primaryTitle: String? = nil
    var cancel: () -> Void
    var submit: () async -> Void
    @FocusState private var focused: Bool
    @State private var returnMonitor: Any?
    @State private var fieldAnchor = NoteFieldAnchor()
    @Environment(EditorViewModel.self) private var editor
    @State private var contentHeight: CGFloat?
    @State private var fieldHeight: CGFloat?
    @State private var actionsHeight: CGFloat?
    @Environment(\.generationDecisionMaximumHeight) private var availableHeight
    @Environment(\.interfaceScale) private var scale

    private var editorHeight: CGFloat {
        let limit = availableHeight ?? AppTheme.ComponentSize.agentDecisionMaxHeight * scale
        guard let contentHeight, let actionsHeight else { return limit }
        return min(limit, contentHeight.rounded(.up) + AppTheme.Spacing.sm + actionsHeight)
    }

    static let lineRange = 3...8

    /// The field grows with the note only as far as the editor shows it whole; a longer note scrolls inside it.
    private var fieldLines: ClosedRange<Int> {
        let limit = availableHeight ?? AppTheme.ComponentSize.agentDecisionMaxHeight * scale
        guard let contentHeight, let fieldHeight, let actionsHeight else { return Self.lineRange }
        let room = limit - AppTheme.Spacing.sm - actionsHeight - (contentHeight - fieldHeight)
        return Self.visibleLines(room: room, scale: scale)
    }

    static func visibleLines(room: CGFloat, scale: CGFloat) -> ClosedRange<Int> {
        let font = NSFont.systemFont(ofSize: AppTheme.Typography.ui * scale)
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        let fitting = Int(((room - AppTheme.Spacing.sm * 2) / line).rounded(.down))
        return lineRange.lowerBound...min(lineRange.upperBound, max(lineRange.lowerBound, fitting))
    }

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
                    AgentDialogTextField(placeholder: "Describe what you want the AI to do…", text: $draft.text, lines: fieldLines,
                        accessibilityTitle: "Direction for \(phaseLabel)", acceptanceIdentifier: "production.note.field")
                        .focused($focused)
                        .background { NoteFieldAnchorView(anchor: fieldAnchor) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
                    if let message = draft.error ?? blockingReason {
                        Text(message).foregroundStyle(AppTheme.Status.warningColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .reviewAcceptanceProbe("production.note.error", text: message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
                Button("Cancel", action: cancel)
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                    .disabled(draft.submitting)
                    .reviewAcceptanceProbe("production.note.cancel")
                Button(primaryTitle ?? (draft.action == .changes ? "Send to AI" : "Start with direction")) { send() }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.submitting || blockingReason != nil || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .reviewAcceptanceProbe("production.note.send", state: !draft.submitting && blockingReason == nil && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { actionsHeight = $0 }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .frame(height: editorHeight)
        .onAppear {
            focused = true
            guard returnMonitor == nil else { return }
            returnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [editor, fieldAnchor, focus = $focused] event in
                guard event.keyCode == 36 || event.keyCode == 76,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      let window = event.window, window.isKeyWindow,
                      (window.windowController as? EditorWindowController)?.editorViewModel === editor,
                      focus.wrappedValue, let field = window.firstResponder as? NSTextView,
                      field.isFieldEditor, field.isEditable, !field.hasMarkedText(),
                      // AppKit can move the keyboard to another field before SwiftUI's focus follows.
                      fieldAnchor.holds(field) else { return event }
                field.insertNewlineIgnoringFieldEditor(nil)
                return nil
            }
        }
        .onDisappear {
            if let returnMonitor { NSEvent.removeMonitor(returnMonitor) }
            returnMonitor = nil
        }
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

    /// An approval never covers a Brief that lacks an edit the user made, whether it is still in the form or already
    /// sent to the AI. Every approval path calls this directly before it writes; it reads the file, not the last refresh.
    func requireAppliedBriefEdits(phase: String) throws {
        guard phase == "brief" else { return }
        let saved = workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) }
            .flatMap { try? NativeCockpitReader.briefJSON(dataRoot: $0) }
            .flatMap { try? JSONDecoder().decode(BriefData.self, from: $0) }
        guard let current = saved ?? brief else { return }
        let working = agentService.isStreaming || agentService.hasPendingHostFollowUp
        // Nobody works on them any more: they return to the form, where the user applies or discards them.
        if !working { storyPanelDrafts.settleSentEdits(brief: current) }
        if storyPanelDrafts.unappliedCommand(against: current) != nil {
            throw GateBlocked("Apply or discard the Brief changes before approving.")
        }
        if storyPanelDrafts.awaitsSentEdits(in: current) {
            throw GateBlocked("Your Brief changes are still being applied. Approve when they are in the Brief.")
        }
    }

    /// Why the Brief edits cannot be applied right now. An approval that is being checked finishes first.
    var briefEditsBlocker: String? {
        let gate = agentService.pendingGateApproval
        let answersCard = gate?.phase == "brief" && gate?.isRewind == false
        if answersCard, agentService.gateApprovalIsWriting { return "Wait for the Brief approval to finish." }
        if let root = workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
           pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) != nil {
            return "Wait for the current phase operation to finish."
        }
        return answersCard ? nil : agentService.newWorkBlockReason
    }

    /// Orders the form's Brief edits and returns why it could not; the form then keeps them.
    func applyBriefEdits(_ command: String) async -> String? {
        if let briefEditsBlocker { return briefEditsBlocker }
        let gate = agentService.pendingGateApproval
        let draft = DecisionNoteDraft(phase: "brief", action: .changes)
        draft.text = command
        guard await submitDecisionNote(draft, approvalID: gate?.phase == "brief" ? gate?.id : nil) else {
            return draft.error ?? agentService.sendRefusalReason
        }
        if let brief { storyPanelDrafts.send(brief: brief) }
        return nil
    }

    func discardBriefEdits() {
        guard let brief else { return }
        storyPanelDrafts.discard(brief: brief)
        agentService.clearBriefApprovalError()
    }

    /// After a turn: edits the agent did not write into the Brief are the user's again.
    func settleSentBriefEdits() {
        guard !agentService.isStreaming, !agentService.hasPendingHostFollowUp else { return }
        storyPanelDrafts.settleSentEdits(brief: brief)
    }
}

struct BriefEditsDecision: View {
    let command: String
    @Environment(EditorViewModel.self) private var editor
    @State private var failure: String?
    @State private var submitting = false

    private var blocker: String? { editor.briefEditsBlocker }

    var body: some View {
        DecisionBar(systemImage: "pencil.circle", tint: editor.projectPalette.accent, title: "You changed the Brief.") {
            Text(failure ?? blocker ?? "Apply these changes before approving the Brief.")
        } details: { EmptyView() } secondary: {
            Button("Discard") { editor.discardBriefEdits() }
                .disabled(submitting)
                .reviewAcceptanceProbe("production.brief.discard")
        } primary: {
            Button("Apply changes") {
                guard !submitting, blocker == nil else { return }
                submitting = true
                Task {
                    failure = await editor.applyBriefEdits(command)
                    submitting = false
                }
            }
            .disabled(submitting || blocker != nil)
            .reviewAcceptanceProbe("production.brief.apply", state: !submitting && blocker == nil)
        }
    }
}
