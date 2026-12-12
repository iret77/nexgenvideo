import Foundation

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
        case .repairRecovery, .backendRecovery, .composer, .handover: return nil
        }
        return Self(kind: kind, phase: phase)
    }
}

enum AgentPhaseSymbol {
    static func name(for phase: String) -> String {
        switch phase {
        case "project_init": "folder"
        case "analysis": "waveform"
        case "brief": "doc.text"
        case "production_design": "paintpalette"
        case "treatment": "text.alignleft"
        case "script": "text.quote"
        case "storyboard": "rectangle.grid.2x2"
        case "shot_planning": "list.bullet.rectangle"
        case "bible": "photo.on.rectangle"
        case "shotlist": "list.bullet"
        case "sanity": "checkmark.seal"
        case "frames": "photo"
        case "render_review": "checklist"
        case "render": "film"
        default: "gearshape.2"
        }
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
