import Foundation

// Pure state for the Production workspace's start and working states (#1033, #1037). The views in
// ProductionWorkingViews.swift only render what these types resolve, so the tests pin the behavior.

/// What the Production center shows before the selected tab's own surface.
enum ProductionCenterContent: Equatable {
    /// No workflow exists yet: the center is the one place that starts production.
    case startProduction
    /// The selected tab, pack surface or phase result.
    case phaseSurface

    static func resolve(hasPipeline: Bool, tab: CockpitTab, showsPackSurface: Bool) -> Self {
        // Project settings stay reachable before production starts; everything else waits for the workflow.
        hasPipeline || tab == .project || showsPackSurface ? .phaseSurface : .startProduction
    }

    /// The phase dock belongs to a workflow. Before one exists it only appears for an open host decision,
    /// so the start action in the center has no competing second action below it. While the shown phase's
    /// work runs, the center already shows its progress and Stop, so only a host decision brings the dock back.
    static func showsDock(hasPipeline: Bool, hostDecisionPending: Bool, shownPhaseWorking: Bool = false) -> Bool {
        hostDecisionPending || (hasPipeline && !shownPhaseWorking)
    }

    /// An open question is the step's next action: it sits first, directly below the step header, and the
    /// step's content follows below it instead of being covered (#1339). Approvals keep their bar below the result.
    static func dockLeadsContent(_ owner: AgentSurfaceState.DockOwner) -> Bool { owner == .dialog }
}

/// Whether the one Start production action can run, and what the start state says.
enum ProductionStartState: Equatable {
    case available
    case starting
    case unavailable(reason: String)

    static func resolve(starting: Bool, packUnavailable: Bool, hostDecisionPending: Bool, workRunning: Bool) -> Self {
        if starting { return .starting }
        if packUnavailable { return .unavailable(reason: String(localized: "Resolve the format plugin problem first.")) }
        if hostDecisionPending { return .unavailable(reason: String(localized: "Answer the open question first.")) }
        if workRunning { return .unavailable(reason: String(localized: "Wait for the current AI task to finish.")) }
        return .available
    }

    var isEnabled: Bool { self == .available }

    var title: String {
        self == .starting ? String(localized: "Setting up production…") : String(localized: "Production not started")
    }

    func message(workflowName: String?) -> String {
        if self == .starting { return String(localized: "The workflow appears here when setup is complete.") }
        let workflow = workflowName.map { String(localized: "the \($0) workflow") } ?? String(localized: "this project's workflow")
        return String(localized: "Production sets up \(workflow). The AI prepares each phase, and you approve every result before the next phase starts.")
    }

    var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// Work that is producing a phase's result right now, from a host phase run or an agent task.
struct PhaseWorkActivity: Equatable {
    enum Source: Equatable { case agent, host }

    let phase: String
    let source: Source
    /// The current step in plain words, e.g. "Listing generation models".
    let step: String?
    let startedAt: Date?
    /// Only agent work can be stopped from the workspace; a host phase run finishes its stage.
    let canStop: Bool
    /// The runner's reported count, e.g. 3 of 8; nil when the runner reports no total.
    var progress: UnitProgress?
    /// The agent's last sign of activity; nil for a host phase run.
    var lastSignalAt: Date?
    /// What stopped the running agent; the work can then be continued.
    var failure: String?

    /// The same wording as the activity card.
    func note(at now: Date) -> String? {
        guard source == .agent, failure == nil, let startedAt else { return nil }
        let quiet = AgentActivityTiming(startedAt: startedAt, lastEventAt: lastSignalAt).isQuiet(at: now)
        return AgentActivityWork.agent.note(quiet: quiet)
    }

    struct UnitProgress: Equatable {
        let completed: Int
        let total: Int

        var fraction: Double { Double(completed) / Double(total) }
        /// Counted like the activity card: the stage in progress, e.g. "Stage 3 of 8".
        var text: String { AgentStageProgress(completed: completed, total: total)?.label ?? "" }

        /// A determinate count only when the runner reports a total; the completed count stays within it.
        static func reported(completed: Int, total: Int) -> Self? {
            guard total > 0 else { return nil }
            return Self(completed: min(max(0, completed), total), total: total)
        }
    }

    static func resolve(
        phase: String,
        hostRun: PipelinePhaseExecutionSnapshot?,
        agentTaskPhase: String?,
        agentEvents: [AgentActivityEvent],
        agentStartedAt: Date?,
        agentLastSignalAt: Date? = nil,
        agentFailure: String? = nil
    ) -> PhaseWorkActivity? {
        let agentWorks = agentTaskPhase == phase
        if let hostRun, hostRun.isRunning, hostRun.phase == phase {
            return PhaseWorkActivity(phase: phase, source: .host,
                step: PipelinePhaseProgressPresentation(stageID: hostRun.stageID).title,
                startedAt: hostRun.startedAt, canStop: agentWorks,
                progress: .reported(completed: hostRun.completedUnitCount, total: hostRun.totalUnitCount))
        }
        guard agentWorks else { return nil }
        return PhaseWorkActivity(phase: phase, source: .agent, step: AgentActivityEvent.shownStep(agentEvents),
            startedAt: agentStartedAt, canStop: true, lastSignalAt: agentLastSignalAt, failure: agentFailure)
    }

    /// The headline names what the AI does with this phase's result.
    func title(hasResult: Bool) -> String {
        switch phase {
        case "brief": hasResult ? String(localized: "Revising the brief") : String(localized: "Drafting the brief")
        case "treatment": hasResult ? String(localized: "Revising the treatment") : String(localized: "Drafting the treatment")
        case "script": hasResult ? String(localized: "Revising the script") : String(localized: "Writing the script")
        case "storyboard": hasResult ? String(localized: "Revising the storyboard") : String(localized: "Writing the storyboard")
        case "shotlist": hasResult ? String(localized: "Revising the shot list") : String(localized: "Writing the shot list")
        default:
            hasResult ? String(localized: "Updating \(PhaseDisplay.label(phase))")
                : String(localized: "Preparing \(PhaseDisplay.label(phase))")
        }
    }
}

/// What a phase workspace shows: its result, its working state, or its idle empty state.
enum PhaseWorkspaceContent: Equatable {
    /// No result yet and work is running: the working state replaces the empty state and its input.
    case working(PhaseWorkActivity)
    /// The result, with the running work (if any) above it.
    case result(working: PhaseWorkActivity?)
    /// No result and nothing running: the empty state with its direction input.
    case idle

    static func resolve(hasResult: Bool, work: PhaseWorkActivity?) -> Self {
        if hasResult { return .result(working: work) }
        if let work { return .working(work) }
        return .idle
    }

    /// Running work that replaces the empty state.
    var workWithoutResult: PhaseWorkActivity? {
        if case .working(let work) = self { return work }
        return nil
    }

    /// Running work shown above the existing result.
    var workOnResult: PhaseWorkActivity? {
        if case .result(let work) = self { return work }
        return nil
    }

    /// Direction input is only offered while no work runs for this phase.
    var acceptsDirection: Bool {
        switch self {
        case .working: false
        case .result(let working): working == nil
        case .idle: true
        }
    }
}
