import Foundation

struct AgentSurfaceState: Equatable {
    enum DockOwner: Equatable {
        case spendApproval
        case gateApproval
        case dialog
        case repairRecovery
        case backendRecovery
        case storyChoice
        case handover
        case composer
    }

    enum StatusOwner: Equatable {
        case spendRun
        case batchRun
        case decisionWorking
        case phaseRun
        case phaseFailure
        case actionRequired
        case repairPaused
        case storyChoice
        case hostFollowUp
        case stream
        case turnFailure
        case backendChecking
        case backendUnavailable
        case approvalOutdated
        case ready
    }

    struct Input: Equatable {
        var hasSpendApproval = false
        var hasGateApproval = false
        var gateApprovalBlocked = false
        var gateApprovalIsWriting = false
        var spendApprovalIsRunning = false
        var hasDialog = false
        var hasSpendRun = false
        var hasBatchRun = false
        var phaseIsRunning = false
        var phaseHasFailed = false
        var hasHostFollowUp = false
        /// The follow-up waits for the user's story material, so nothing is being handed over yet.
        var awaitsStoryChoice = false
        var isStreaming = false
        var agentIsUnresponsive = false
        var hasTurnFailure = false
        var isCheckingBackend = false
        var needsBackendRecovery = false
        var hasRepairPause = false
        var hasOutdatedApproval = false
    }

    let dockOwner: DockOwner
    let statusOwner: StatusOwner

    /// Whether the owner takes the place above the result. A decision dock has no other place, so the agent's setup shows there too.
    func dockLeads(inDecisionDock: Bool) -> Bool {
        switch dockOwner {
        case .composer: false
        case .backendRecovery: inDecisionDock
        case .spendApproval, .gateApproval, .dialog, .repairRecovery, .storyChoice, .handover: true
        }
    }

    static func resolve(_ input: Input) -> AgentSurfaceState {
        let waitsForStory = input.hasHostFollowUp && input.awaitsStoryChoice && !input.isStreaming && !input.hasTurnFailure
        let dockOwner: DockOwner
        if input.hasSpendApproval {
            dockOwner = .spendApproval
        } else if input.hasGateApproval {
            dockOwner = .gateApproval
        } else if input.hasDialog {
            dockOwner = .dialog
        } else if input.hasRepairPause {
            dockOwner = .repairRecovery
        } else if waitsForStory {
            dockOwner = .storyChoice
        } else if input.hasHostFollowUp, input.isStreaming || !input.needsBackendRecovery {
            dockOwner = .handover
        } else if input.needsBackendRecovery {
            dockOwner = .backendRecovery
        } else {
            dockOwner = .composer
        }

        let statusOwner: StatusOwner
        if input.hasSpendRun {
            statusOwner = .spendRun
        } else if input.hasBatchRun {
            statusOwner = .batchRun
        } else if (dockOwner == .gateApproval && input.gateApprovalIsWriting)
                    || (dockOwner == .spendApproval && input.spendApprovalIsRunning) {
            statusOwner = .decisionWorking
        } else if dockOwner == .spendApproval || dockOwner == .dialog
                    || (dockOwner == .gateApproval && !input.gateApprovalBlocked) {
            statusOwner = .actionRequired
        } else if input.hasRepairPause {
            statusOwner = .repairPaused
        } else if input.phaseIsRunning || input.gateApprovalBlocked {
            statusOwner = .phaseRun
        } else if input.phaseHasFailed {
            statusOwner = .phaseFailure
        } else if input.isStreaming {
            statusOwner = input.agentIsUnresponsive ? .turnFailure : .stream
        } else if input.hasTurnFailure {
            statusOwner = .turnFailure
        } else if waitsForStory {
            statusOwner = .storyChoice
        } else if dockOwner == .handover {
            statusOwner = .hostFollowUp
        } else if input.isCheckingBackend {
            statusOwner = .backendChecking
        } else if input.needsBackendRecovery {
            statusOwner = .backendUnavailable
        } else if input.hasOutdatedApproval {
            statusOwner = .approvalOutdated
        } else {
            statusOwner = .ready
        }

        return AgentSurfaceState(dockOwner: dockOwner, statusOwner: statusOwner)
    }
}
