import Foundation

// Pure state for the Production workspace's start state (#1033). The views in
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
    /// so the start action in the center has no competing second action below it.
    static func showsDock(hasPipeline: Bool, hostDecisionPending: Bool) -> Bool {
        hasPipeline || hostDecisionPending
    }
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
