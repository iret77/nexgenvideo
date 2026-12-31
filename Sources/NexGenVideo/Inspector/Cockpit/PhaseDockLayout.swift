import SwiftUI

struct PhaseDockReadiness: Equatable {
    var phase: String?
    var mutation: PhaseControlReadiness
    var approval: NativeGateApprovalReadiness
    var artifact: PhaseArtifactReadState = .unknown
    /// Results exist although the phase has no document yet, so it continues instead of starting.
    var hasResults = false

    static let readyMessage = "Paid generation asks for your approval separately."
    static let incompleteMessage = "This phase is incomplete. Continue the phase before approval."
    static let resultsMessage = "Generated results are saved. Continue the phase to complete it."
    static let savingMessage = "Saving the phase decision…"

    var message: String {
        if let message = mutation.dockMessage { return message }
        if artifact == .missing, let phase { return hasResults ? Self.resultsMessage : PhaseStartPresentation.message(phase) }
        if let failure = artifact.readFailure { return failure.message + " Repair it before continuing." }
        if approval.isReady { return Self.readyMessage }
        return approval.userMessage ?? Self.incompleteMessage
    }

    var approves: Bool { approval.isReady && artifact != .missing && artifact.diagnostic == nil }
    var starts: Bool { artifact == .missing && !hasResults }
    var offersRetry: Bool { mutation.failure != nil }
    var diagnostic: String? { mutation.failure ?? artifact.diagnostic ?? (mutation.isReady && artifact != .missing ? approval.blocker : nil) }
}

// While readiness is unknown the dock keeps the last settled result's controls and text height.
struct PhaseDockLayout: Equatable {
    let message: String
    let stable: PhaseDockReadiness?
    let checking: Bool
    let waiting: Bool
    let settling: Bool
    /// The first check will end in the Start question, so its placeholder takes that question's size.
    let expectsStart: Bool
    let placeholderMessages: [String]

    static func resolve(phase: String, current: PhaseDockReadiness, settled: PhaseDockReadiness?,
                        saving: Bool, documentMissing: Bool = false) -> Self {
        let stale = current.phase != phase
        let checking = stale || current.mutation == .checking
        let waiting = !stale && current.mutation.isBusy
        let settling = checking || waiting || saving
        let stable = settling ? settled.flatMap { $0.phase == phase ? $0 : nil } : current
        let shown = stale ? PhaseDockReadiness(phase: phase, mutation: .checking, approval: .ready) : current
        let expectsStart = !stale && stable == nil && documentMissing
        return Self(message: saving ? PhaseDockReadiness.savingMessage : shown.message, stable: stable,
                    checking: checking, waiting: waiting, settling: settling, expectsStart: expectsStart,
                    placeholderMessages: expectsStart ? [PhaseStartPresentation.message(phase)]
                        : [PhaseDockReadiness.readyMessage, PipelineReadinessPresentation.message(for: .artifact, phase: phase)])
    }

    func reservedMessages(showing text: String, settledMessage: String? = nil) -> [String] {
        guard let message = settledMessage ?? stable?.message else { return placeholderMessages }
        return text == message ? [] : [message]
    }
}

struct PhaseDockRevisionLayout: Equatable {
    let reason: String?
    var reserved: String?
    var settling = false
    var offersRetry = false

    static func resolve(mutation: PhaseControlReadiness, settled: PhaseControlReadiness?) -> Self {
        guard mutation.isTransient else {
            return Self(reason: mutation.revisionMessage, offersRetry: mutation.failure != nil)
        }
        let stable = settled ?? .ready
        let reserved = stable.revisionMessage
        return Self(reason: reserved == nil ? nil : mutation.revisionMessage, reserved: reserved, settling: true,
                    offersRetry: stable.failure != nil)
    }
}

struct PhaseDockCurrentPhaseView: View {
    let phase: String
    let status: PipelinePhasePresentation
    let layout: PhaseDockLayout
    var activity: String?
    var showsActions = true
    var approveEnabled = false
    var controlsReady = false
    var checkInFlight = false
    @Binding var showsDiagnostics: Bool
    var approve: () -> Void = {}
    var continuePhase: () -> Void = {}
    var retry: () -> Void = {}
    var requestChanges: () -> Void = {}
    var addDirection: () -> Void = {}
    var versionedLabel: String? = nil
    var postponed = false
    var sendBlockReason: String? = nil
    /// The note just cancelled; its opening action takes the keyboard focus back.
    var returningNote: DecisionNoteDraft? = nil
    @FocusState private var noteFocused: Bool
    @Environment(\.projectPalette) private var palette

    static let workingMessage = "Approval is available when the AI finishes."

    private var label: String { PhaseDisplay.label(phase) }
    private var continueTitle: String { "Continue \(label)?" }
    private var startTitle: String { "Start \(label)?" }
    private var approves: Bool { layout.stable?.approves == true }

    private var settledMessage: String? {
        guard approves else { return layout.stable?.message }
        if postponed {
            return [note, "Approval postponed. The AI will not ask again until you give new direction."].compactMap { $0 }.joined(separator: "\n")
        }
        return note ?? "Edit it yourself or approve it when you are done."
    }

    private var message: String {
        if let activity { return activity }
        guard showsActions else { return Self.workingMessage }
        return layout.settling ? layout.message : settledMessage ?? layout.message
    }

    private var note: String? { layout.stable?.approval.note }

    /// A result ready for approval needs no explanation under its title unless it carries a note; every other state keeps the line.
    var showsLine: Bool { !(showsActions && approves && !postponed && note == nil) }

    var body: some View {
        let text = message
        let reserved = layout.reservedMessages(showing: text, settledMessage: settledMessage)
        DecisionBar(systemImage: !showsActions ? "sparkles" : layout.stable?.artifact.diagnostic != nil ? "exclamationmark.triangle" : approves ? "person.crop.circle.badge.checkmark" : "arrow.forward.circle",
                    tint: showsActions && layout.stable?.artifact.diagnostic != nil ? AppTheme.Status.errorColor : showsActions && approves ? AppTheme.Status.warningColor : palette.accent,
                    title: title, reservedTitles: showsActions && layout.stable == nil ? [layout.expectsStart ? startTitle : continueTitle] : []) {
            if showsLine {
                PhaseDockMessage(text: text, reserved: showsActions ? reserved : [])
                    .background { PipelineAcceptanceProbe(part: "dock.line", text: text) }
            }
            if let sendBlockReason { Text(sendBlockReason).foregroundStyle(AppTheme.Text.secondaryColor) }
        } details: {
            if showsActions { detailsButton }
        } secondary: {
            if showsActions { secondaryActions }
        } primary: {
            if showsActions { primaryAction }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { PipelineAcceptanceProbe(part: "dock.reason", text: text) }
        .background { PipelineAcceptanceProbe(part: "dock.status", text: status.label) }
    }

    private var title: String {
        guard showsActions else { return String(localized: "AI is working") }
        guard let stable = layout.stable else { return String(localized: "Checking…") }
        if stable.starts { return startTitle }
        if stable.artifact.diagnostic != nil { return "\(label) can't be read" }
        return stable.approves ? "\(versionedLabel ?? label) is ready" : continueTitle
    }

    // Continue stays available to redo a revised result; Approve stays visibly disabled while blocked.
    @ViewBuilder
    private var secondaryActions: some View {
        PhaseDockSettlingIndicator(settling: layout.settling)
        if let stable = layout.stable {
            if stable.offersRetry {
                let enabled = !layout.settling && !checkInFlight
                Button("Retry", action: retry)
                    .disabled(!enabled)
                    .help("Check the phase controls again")
                    .background { PipelineAcceptanceProbe(part: "dock.retry", enabled: enabled) }
            }
            Button(stable.artifact == .missing || stable.artifact.diagnostic != nil ? "Add direction…" : "Request changes…",
                   action: stable.artifact == .missing || stable.artifact.diagnostic != nil ? addDirection : requestChanges)
                .disabled(layout.settling || !controlsReady || sendBlockReason != nil)
                .focused($noteFocused)
                .onAppear {
                    guard let returningNote else { return }
                    returningNote.returnsFocus = false
                    noteFocused = true
                }
                .reviewAcceptanceProbe(stable.artifact == .missing || stable.artifact.diagnostic != nil ? "production.direction" : "production.changes", state: !layout.settling && controlsReady && sendBlockReason == nil)
        } else {
            // No result yet: keep the actions' space without offering one.
            Button(layout.expectsStart ? "Add direction…" : "Request changes…") {}.disabled(true).hidden()
        }
    }

    // Every state keeps the width of the phase-named Approve, so a result that becomes ready never rewraps the actions.
    private var primaryAction: some View {
        ZStack(alignment: .trailing) {
            Button(PhaseApproveButton.decisionTitle(phase)) {}.disabled(true).hidden()
            if let stable = layout.stable {
                if stable.approves { approveButton(stable) } else { continueButton }
            }
        }
    }

    private func approveButton(_ stable: PhaseDockReadiness) -> some View {
        PhaseApproveButton(phase: phase, enabled: stable.approves && approveEnabled,
                           unavailableHelp: layout.settling ? layout.message : nil, inDecision: true, action: approve)
    }

    private var continueButton: some View {
        let enabled = !layout.settling && controlsReady && sendBlockReason == nil
        let action = layout.stable?.starts == true ? "Start" : layout.stable?.artifact.diagnostic != nil ? "Repair" : "Continue"
        return Button(action, action: continuePhase)
            .disabled(!enabled)
            .help("\(action) \(label) with the AI")
            .background { PipelineAcceptanceProbe(part: "dock.continue", enabled: enabled, text: action) }
    }

    private var detailsButton: some View {
        let diagnostic = layout.stable?.diagnostic
        return DecisionInfoButton { showsDiagnostics = true }
            .disabled(layout.settling)
            .background { if diagnostic != nil { PipelineAcceptanceProbe(part: "dock.diagnostics", enabled: !layout.settling) } }
            .popover(isPresented: $showsDiagnostics) { detailsPopover(diagnostic: diagnostic) }
    }

    private func detailsPopover(diagnostic: String?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(title)
                .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
            Text(approves
                 ? "Approving makes the current \(label) result the basis for the next phase. Generation that costs money asks for your approval separately."
                 : layout.stable?.starts == true ? PhaseStartPresentation.message(phase)
                 : layout.stable?.artifact.diagnostic != nil ? "Repair asks the AI to inspect and repair the saved document using this phase's required workflow."
                 : "\(layout.stable?.message ?? layout.message) Continue asks the AI to finish \(label).")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            if let diagnostic {
                Text("Diagnostics")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                ScrollView {
                    Text(diagnostic)
                        .interfaceFont(size: AppTheme.Typography.metadata, design: .monospaced)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { PipelineAcceptanceProbe(part: "dock.diagnostic-text", text: diagnostic) }
                }
            }
            HStack {
                Spacer(minLength: AppTheme.Spacing.none)
                Button("Done") { showsDiagnostics = false }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .background { PipelineAcceptanceProbe(part: "dock.diagnostics-done", enabled: true) }
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(width: diagnostic == nil ? AppTheme.ComponentSize.inspectorPopoverWidth : AppTheme.Layout.activityFlyoutWidth,
               height: diagnostic == nil ? nil : AppTheme.Layout.activityFlyoutHeight)
    }
}

struct PhaseDockRevisionView: View {
    let phase: String
    let status: PipelinePhasePresentation
    let layout: PhaseDockRevisionLayout
    var reviseEnabled = false
    var checkInFlight = false
    var revise: () -> Void = {}
    var retry: () -> Void = {}

    static let resetMessage = "Resets its approval and all later approvals."

    var body: some View {
        DecisionBar(systemImage: "arrow.uturn.backward.circle", tint: AppTheme.Text.secondaryColor,
                    title: "Revise \(PhaseDisplay.label(phase))?") {
            PhaseDockMessage(text: layout.reason ?? Self.resetMessage,
                             reserved: layout.reason == nil ? [] : layout.reserved.map { [$0] } ?? [])
        } details: {
            EmptyView()
        } secondary: {
            PhaseDockSettlingIndicator(settling: layout.settling)
            if layout.reason != nil && layout.offersRetry {
                Button("Retry", action: retry)
                    .disabled(layout.settling || checkInFlight)
                    .help("Check the phase controls again")
            }
            Button("Revise…", action: revise)
                .disabled(!reviseEnabled)
                .help("Revise \(PhaseDisplay.label(phase)). You confirm the reset next.")
                .background { PipelineAcceptanceProbe(part: "dock.revise", enabled: reviseEnabled) }
        } primary: {
            EmptyView()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { PipelineAcceptanceProbe(part: "dock.status", text: status.label) }
    }
}

// Approving is the one action the pipeline cannot advance without, so it stays a labeled button.
struct PhaseApproveButton: View {
    let phase: String
    let enabled: Bool
    var unavailableHelp: String?
    var probed = true
    /// In a decision bar the bar styles the button; phase rows keep the compact inline action.
    var inDecision = false
    let action: () -> Void

    /// The decision bar's Approve names the phase; the dock reserves this width in every state.
    static func decisionTitle(_ phase: String) -> String { String(localized: "Approve \(PhaseDisplay.label(phase))") }

    var body: some View {
        Group {
            if inDecision {
                Button(Self.decisionTitle(phase), action: action)
            } else {
                Button(action: action) {
                    Text("Approve")
                        .fixedSize(horizontal: false, vertical: true)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        .frame(minHeight: AppTheme.IconSize.smMd)
                }
                .buttonStyle(.inlineAction(.approval))
            }
        }
        .disabled(!enabled)
        .background { if probed { PipelineAcceptanceProbe(part: "approve.\(phase)", enabled: enabled) } }
        .help(enabled
              ? "Approve \(PhaseDisplay.label(phase)) and move to the next phase"
              : unavailableHelp ?? "Complete \(PhaseDisplay.label(phase)) before approving")
    }
}

private struct PipelineAcceptanceProbesKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var pipelineAcceptanceProbes: Bool? {
        get { self[PipelineAcceptanceProbesKey.self] }
        set { self[PipelineAcceptanceProbesKey.self] = newValue }
    }
}

struct PipelineAcceptanceProbe: View {
    let id: String
    var enabled: Bool?
    var text: String?
    @Environment(\.pipelineAcceptanceProbes) private var forced

    init(id: String, enabled: Bool? = nil, text: String? = nil) {
        self.id = id
        self.enabled = enabled
        self.text = text
    }

    init(part: String, enabled: Bool? = nil, text: String? = nil) {
        self.init(id: "pipeline.overview.\(part)", enabled: enabled, text: text)
    }

    var body: some View {
        if forced ?? (WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested
            || ProcessInfo.processInfo.environment["NGV_SELFTEST_BPY"]?.isEmpty == false) {
            AppRelaunchClickProbe(identifier: id, acceptanceState: enabled, acceptanceText: text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }
}

// A transient text replaces the settled one inside the reserved height instead of reflowing the dock.
struct PhaseDockMessage: View {
    let text: String
    var reserved: [String] = []

    var body: some View {
        if reserved.isEmpty {
            line(text, fitsHeight: false)
        } else {
            ZStack(alignment: .topLeading) {
                ForEach(Array(reserved.enumerated()), id: \.offset) { line($0.element, fitsHeight: false) }
            }
            .hidden()
            .overlay(alignment: .topLeading) { line(text, fitsHeight: true) }
            .help(text)
        }
    }

    @ViewBuilder
    private func line(_ value: String, fitsHeight: Bool) -> some View {
        let label = Text(value)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.secondaryColor)
        if fitsHeight {
            label.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            label.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// The progress indicator always occupies its slot so starting or finishing a check never resizes the bar.
struct PhaseDockSettlingIndicator: View {
    let settling: Bool

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(settling ? AppTheme.Opacity.opaque : AppTheme.Opacity.transparent)
            .accessibilityLabel("Updating phase controls")
            .accessibilityHidden(!settling)
    }
}
