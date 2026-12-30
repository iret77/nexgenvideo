import SwiftUI

enum AgentActivityTab: String, CaseIterable, Identifiable, Sendable {
    case activity, decisions, diagnostics, sessions

    var id: String { rawValue }
    var probe: String { "agent.\(rawValue)" }

    var title: String {
        switch self {
        case .activity: String(localized: "Activity")
        case .decisions: String(localized: "Decisions")
        case .diagnostics: String(localized: "Diagnostics")
        case .sessions: String(localized: "Sessions")
        }
    }

    var systemImage: String {
        switch self {
        case .activity: "waveform.path.ecg"
        case .decisions: "checkmark"
        case .diagnostics: "shield"
        case .sessions: "clock"
        }
    }

    /// Sessions is driven by the editor's history flag so the menu command opens the same tab.
    static func selected(stored: AgentActivityTab, sessionsPresented: Bool) -> AgentActivityTab {
        if sessionsPresented { return .sessions }
        return stored == .sessions ? .activity : stored
    }
}

/// Which cards the Activity tab shows for one surface state.
struct AgentActivityLayout: Equatable {
    enum Live: Equatable {
        /// The decision card is the live status.
        case decision
        case phaseRun
        case status
    }

    let live: Live
    let showsDecisionCard: Bool
    let showsOpenProduction: Bool

    static func resolve(
        statusOwner: AgentSurfaceState.StatusOwner,
        hasUsableDecision: Bool,
        phaseRunIsLive: Bool,
        isInProduction: Bool
    ) -> Self {
        let live: Live = switch statusOwner {
        case .actionRequired: .decision
        case .phaseRun where phaseRunIsLive: .phaseRun
        default: .status
        }
        let showsDecisionCard = live == .decision || hasUsableDecision
        return Self(live: live, showsDecisionCard: showsDecisionCard,
            showsOpenProduction: !isInProduction && !showsDecisionCard)
    }
}

/// Stage stepper derived only from runner-emitted boundaries: the runner reports the zero-based
/// index of the stage it entered as its completed count.
struct AgentStageProgress: Equatable {
    enum Node: Equatable {
        case done, current, open
    }

    let current: Int
    let total: Int

    init?(completed: Int, total: Int) {
        guard total > 0 else { return nil }
        self.total = total
        current = min(max(completed, 0) + 1, total)
    }

    var nodes: [Node] {
        (1...total).map { index -> Node in
            if index < current { return .done }
            return index == current ? .current : .open
        }
    }

    var label: String { String(localized: "Stage \(current) of \(total)") }
}

/// The pipeline's next phase and its live state, shown once under the last result.
struct AgentNextPhase: Equatable {
    enum State: Equatable {
        case running, needsYou, failed, needsRevision, inProgress

        var label: String {
            switch self {
            case .running: String(localized: "running")
            case .needsYou: String(localized: "needs you")
            case .failed: String(localized: "failed")
            case .needsRevision: String(localized: "needs revision")
            case .inProgress: String(localized: "in progress")
            }
        }
    }

    let phase: String
    let state: State?

    static func resolve(
        nextPhase: String?,
        runningPhase: String?,
        failedPhase: String?,
        decisionPhase: String?,
        taskPhase: String?,
        revisionPhases: Set<String>
    ) -> Self? {
        guard let phase = nextPhase else { return nil }
        let state: State?
        if runningPhase == phase {
            state = .running
        } else if decisionPhase == phase {
            state = .needsYou
        } else if failedPhase == phase {
            state = .failed
        } else if revisionPhases.contains(phase) {
            state = .needsRevision
        } else if taskPhase == phase {
            state = .inProgress
        } else {
            state = nil
        }
        return Self(phase: phase, state: state)
    }
}

/// The open decision the Activity tab links to instead of describing where it is.
struct AgentDecisionPrompt: Equatable {
    enum Kind: Equatable {
        case gate, revision, spend, dialog
    }

    let kind: Kind
    let phase: String?
    var requestTitle: String? = nil
    var requestDetail: String? = nil

    var title: String {
        if let requestTitle { return requestTitle }
        guard let phase else { return String(localized: "Your decision is needed") }
        return String(localized: "\(PhaseDisplay.label(phase)) needs you")
    }

    var detail: String {
        if let requestDetail { return requestDetail }
        return switch kind {
        case .gate: String(localized: "Phase approval")
        case .revision: String(localized: "Revision approval")
        case .spend: String(localized: "Generation approval")
        case .dialog: String(localized: "Question from the agent")
        }
    }

    static func resolve(dockOwner: AgentSurfaceState.DockOwner, gateIsRewind: Bool, phase: String?) -> Self? {
        let kind: Kind
        switch dockOwner {
        case .gateApproval: kind = gateIsRewind ? .revision : .gate
        case .spendApproval: kind = .spend
        case .dialog: kind = .dialog
        case .repairRecovery, .backendRecovery, .composer, .storyChoice, .handover: return nil
        }
        return Self(kind: kind, phase: phase)
    }
}

enum AgentActivityNotices {
    /// Notices after the newest result, such as an interrupted response, stay visible beside it.
    static func trailing(_ items: [AgentTranscriptItem]) -> [AgentNoticeReceipt] {
        let lastResult = items.lastIndex { item in
            if case .assistantResult = item { return true }
            return false
        }
        let start = lastResult.map { $0 + 1 } ?? items.startIndex
        return items[start...].compactMap { item -> AgentNoticeReceipt? in
            guard case .notice(let notice) = item else { return nil }
            return notice
        }
    }
}

/// How the Activity tab shows finished results: while work runs, every result is a collapsed row under Earlier;
/// otherwise the newest is the result card and the older ones are rows. A result with nothing to show is left out.
struct AgentActivityResults {
    let current: AgentLastResult?
    let earlier: [AgentLastResult]

    init(results: [AgentLastResult], workRunning: Bool) {
        let shown = results.filter { $0.summary != nil || $0.prose != nil }
        current = workRunning ? nil : shown.last
        earlier = workRunning ? shown : Array(shown.dropLast())
    }
}

/// The state glyph of a finished result. Its outcome shows only while the result still needs the user:
/// a review while its decision is open, a block while no newer work runs. Otherwise the work moved on.
enum AgentResultState {
    static var notFinished: AgentResultGlyph {
        AgentResultGlyph(symbol: "minus", color: AppTheme.Text.mutedColor, label: String(localized: "Not finished"))
    }

    static func needsUser(outcome: AgentResultSummary.Outcome?, isNewest: Bool, decisionOpen: Bool, workRunning: Bool) -> Bool {
        guard isNewest else { return false }
        switch outcome {
        case .needsReview: return decisionOpen
        case .blocked: return !workRunning
        case .done, nil: return false
        }
    }

    static func glyph(outcome: AgentResultSummary.Outcome?, isNewest: Bool, decisionOpen: Bool, workRunning: Bool) -> AgentResultGlyph {
        guard let outcome else {
            return AgentResultGlyph(symbol: "text.bubble", color: AppTheme.Text.tertiaryColor, label: String(localized: "Message"))
        }
        if needsUser(outcome: outcome, isNewest: isNewest, decisionOpen: decisionOpen, workRunning: workRunning) {
            return outcome.glyph
        }
        return outcome == .blocked
            ? notFinished
            : AgentResultSummary.Outcome.done.glyph
    }
}

/// The state of every finished result of a session, so each tab shows the same glyph for the same result.
struct AgentResultStates {
    let newestID: UUID?
    let decisionOpen: Bool
    let workRunning: Bool
    private let outcomes: [String: (result: UUID, outcome: AgentResultSummary.Outcome?)]

    init(results: [AgentLastResult], decisionOpen: Bool, workRunning: Bool) {
        let shown = results.filter { $0.summary != nil || $0.prose != nil }
        newestID = shown.last?.message.id
        // A later question or cost approval is not the decision an earlier result waits for.
        self.decisionOpen = decisionOpen && shown.last?.ownApprovalIsOpen != false
        self.workRunning = workRunning
        var outcomes: [String: (result: UUID, outcome: AgentResultSummary.Outcome?)] = [:]
        for result in shown {
            let call = result.message.blocks.compactMap { block -> String? in
                guard case .toolUse(let id, let name, _) = block, AgentTranscriptProjection.isResultSummary(name) else { return nil }
                return id
            }.last
            if let call { outcomes[call] = (result.message.id, result.summary?.outcome) }
        }
        self.outcomes = outcomes
    }

    func glyph(for result: AgentLastResult) -> AgentResultGlyph {
        glyph(outcome: result.summary?.outcome, resultID: result.message.id)
    }

    /// `outcome` is what the call itself reported; the finished result knows whether its approval was given since.
    func glyph(callID: String, outcome: AgentResultSummary.Outcome) -> AgentResultGlyph {
        let known = outcomes[callID]
        return glyph(outcome: known?.outcome ?? outcome, resultID: known?.result)
    }

    private func glyph(outcome: AgentResultSummary.Outcome?, resultID: UUID?) -> AgentResultGlyph {
        AgentResultState.glyph(outcome: outcome, isNewest: resultID != nil && resultID == newestID,
            decisionOpen: decisionOpen, workRunning: workRunning)
    }
}

/// The Activity tab's one input place. Running tasks and open decisions keep it; only sending waits.
enum AgentActivityComposer: Equatable {
    case input
    case backendRecovery

    static func resolve(dockOwner: AgentSurfaceState.DockOwner) -> Self {
        dockOwner == .backendRecovery ? .backendRecovery : .input
    }

    /// Why typed text cannot be sent yet; nil while the field is empty or Send works.
    static func sendBlocker(hasText: Bool, decision: AgentService.ComposerBlocker?, isStreaming: Bool, canStream: Bool) -> String? {
        guard hasText else { return nil }
        if let decision {
            return decision == .hostFollowUp ? decision.reason
                : String(localized: "Resolve the open decision before sending this reply.")
        }
        if isStreaming { return String(localized: "Wait for the current task to finish before sending this reply.") }
        if !canStream { return String(localized: "Connect the agent before sending this reply.") }
        return nil
    }
}

/// Count line of a running generation batch, named for what it makes, e.g. "Sketching moment 7 of 24".
/// Canceled requests are no longer part of the work; the current request is the running one, else the first one still open.
struct AgentBatchProgress: Equatable {
    let finished: Int
    let total: Int
    let current: Int
    let phase: String?
    let modality: String?

    init?(states: [GenerationBatchJournal.State], phase: String?, modalities: [String]) {
        let kept = states.indices.filter { states[$0] != .canceled }
        guard !kept.isEmpty else { return nil }
        let finishedStates: Set<GenerationBatchJournal.State> = [.complete, .failed, .blocked]
        let open = kept.firstIndex { states[$0] == .submitting || states[$0] == .running }
            ?? kept.firstIndex { !finishedStates.contains(states[$0]) }
        finished = kept.filter { finishedStates.contains(states[$0]) }.count
        total = kept.count
        current = open.map { $0 + 1 } ?? total
        self.phase = phase
        modality = open.flatMap { kept[$0] < modalities.count ? modalities[kept[$0]] : nil } ?? modalities.first
    }

    var label: String {
        guard finished < total else { return String(localized: "\(total) of \(total) finished") }
        if phase == "storyboard" { return String(localized: "Sketching moment \(current) of \(total)") }
        return switch modality {
        case "image": String(localized: "Generating image \(current) of \(total)")
        case "video": String(localized: "Generating video \(current) of \(total)")
        case "audio": String(localized: "Generating audio \(current) of \(total)")
        default: String(localized: "Generating \(current) of \(total)")
        }
    }
}
