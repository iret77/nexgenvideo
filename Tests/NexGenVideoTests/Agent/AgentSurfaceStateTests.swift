import Testing
@testable import NexGenVideo

@Suite("Agent surface state")
struct AgentSurfaceStateTests {
    @Test func dockHasExactlyOneOwner() {
        #expect(AgentSurfaceState.resolve(.init()).dockOwner == .composer)
        #expect(AgentSurfaceState.resolve(.init()).statusOwner == .ready)
        #expect(AgentSurfaceState.resolve(.init(hasDialog: true)).dockOwner == .dialog)
        #expect(AgentSurfaceState.resolve(.init(
            hasGateApproval: true,
            hasDialog: true
        )).dockOwner == .gateApproval)
        #expect(AgentSurfaceState.resolve(.init(
            hasSpendApproval: true,
            hasGateApproval: true,
            hasDialog: true
        )).dockOwner == .spendApproval)
        #expect(AgentSurfaceState.resolve(.init(
            needsBackendRecovery: true
        )).dockOwner == .backendRecovery)
    }

    @Test("A handoff that waits for the story choice asks for it; sending shows only while it is handed over")
    func storyChoiceIsNotAHandover() {
        let waiting = AgentSurfaceState.resolve(.init(hasHostFollowUp: true, awaitsStoryChoice: true))
        #expect(waiting.dockOwner == .storyChoice)
        #expect(waiting.statusOwner == .storyChoice)
        #expect(AgentSurfaceState.resolve(.init(hasHostFollowUp: true)).dockOwner == .handover)
        #expect(AgentSurfaceState.resolve(.init(hasHostFollowUp: true, awaitsStoryChoice: true, isStreaming: true)).dockOwner == .handover)
        #expect(AgentSurfaceState.resolve(.init(hasHostFollowUp: true, awaitsStoryChoice: true, hasTurnFailure: true)).dockOwner == .handover)
        #expect(AgentSurfaceState.resolve(.init(awaitsStoryChoice: true)).dockOwner == .composer)
        #expect(AgentSurfaceState.resolve(.init(hasDialog: true, hasHostFollowUp: true, awaitsStoryChoice: true)).dockOwner == .dialog)
    }

    @Test("A continuation that cannot be sent offers the agent's setup first; a running turn keeps the handover")
    func recoveryComesBeforeAPendingHandover() {
        let waiting = AgentSurfaceState.resolve(.init(hasHostFollowUp: true, needsBackendRecovery: true))
        #expect(waiting.dockOwner == .backendRecovery)
        #expect(waiting.statusOwner == .backendUnavailable)
        // Production's decision dock has no composer, so the setup action shows in the dock itself.
        #expect(waiting.dockLeads(inDecisionDock: true) && !waiting.dockLeads(inDecisionDock: false))
        #expect(!AgentSurfaceState.resolve(.init()).dockLeads(inDecisionDock: true))
        #expect(AgentSurfaceState.resolve(.init(hasHostFollowUp: true, isStreaming: true, needsBackendRecovery: true)).dockOwner == .handover)
    }

    @Test func decisionsRetainOneCompactStatusOwner() {
        #expect(AgentSurfaceState.resolve(.init(
            hasDialog: true
        )).statusOwner == .actionRequired)
        #expect(AgentSurfaceState.resolve(.init(
            hasGateApproval: true,
            hasTurnFailure: true
        )).statusOwner == .actionRequired)
    }

    @Test func decisionsReflectWhetherTheUserCanActuallyAct() {
        #expect(AgentSurfaceState.resolve(.init(hasGateApproval: true, isStreaming: true)).statusOwner == .actionRequired)
        #expect(AgentSurfaceState.resolve(.init(hasSpendApproval: true, phaseIsRunning: true, isStreaming: true)).statusOwner == .actionRequired)
        #expect(AgentSurfaceState.resolve(.init(hasGateApproval: true, gateApprovalBlocked: true,
            phaseIsRunning: true, isStreaming: true)).statusOwner == .phaseRun)
        #expect(AgentSurfaceState.resolve(.init(hasGateApproval: true, gateApprovalIsWriting: true)).statusOwner == .decisionWorking)
        #expect(AgentSurfaceState.resolve(.init(hasSpendApproval: true, spendApprovalIsRunning: true)).statusOwner == .decisionWorking)
        #expect(AgentSurfaceState.resolve(.init(hasSpendApproval: true, hasSpendRun: true)).statusOwner == .spendRun)
        #expect(AgentSurfaceState.resolve(.init(hasBatchRun: true)).statusOwner == .batchRun)
        #expect(AgentSurfaceState.resolve(.init(hasSpendRun: true, hasBatchRun: true)).statusOwner == .spendRun)
        #expect(AgentSurfaceState.resolve(.init(phaseHasFailed: true)).statusOwner == .phaseFailure)
        #expect(AgentSurfaceState.resolve(.init(phaseIsRunning: true, isStreaming: true)).statusOwner == .phaseRun)
        #expect(AgentSurfaceState.resolve(.init(isStreaming: true)).statusOwner == .stream)
        #expect(AgentSurfaceState.resolve(.init()).statusOwner == .ready)
    }

    @Test func everyCoexistingStateUsesOneDeterministicPrecedenceChain() {
        #expect(AgentSurfaceState.resolve(.init(
            hasSpendRun: true,
            phaseIsRunning: true,
            phaseHasFailed: true,
            hasHostFollowUp: true,
            isStreaming: true,
            hasTurnFailure: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .spendRun)
        #expect(AgentSurfaceState.resolve(.init(
            hasDialog: true,
            phaseIsRunning: true,
            phaseHasFailed: true,
            hasHostFollowUp: true,
            isStreaming: true,
            hasTurnFailure: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .actionRequired)
        #expect(AgentSurfaceState.resolve(.init(
            hasDialog: true,
            phaseHasFailed: true,
            hasHostFollowUp: true,
            isStreaming: true,
            hasTurnFailure: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .actionRequired)
        #expect(AgentSurfaceState.resolve(.init(
            hasDialog: true,
            hasHostFollowUp: true,
            isStreaming: true,
            hasTurnFailure: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .actionRequired)
        #expect(AgentSurfaceState.resolve(.init(
            hasHostFollowUp: true,
            isStreaming: true,
            hasTurnFailure: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .stream)
        #expect(AgentSurfaceState.resolve(.init(
            hasHostFollowUp: true,
            hasTurnFailure: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .turnFailure)
        #expect(AgentSurfaceState.resolve(.init(
            hasHostFollowUp: true,
            isCheckingBackend: true
        )).statusOwner == .hostFollowUp)
        #expect(AgentSurfaceState.resolve(.init(
            hasHostFollowUp: true,
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .backendChecking)
        #expect(AgentSurfaceState.resolve(.init(
            isCheckingBackend: true,
            needsBackendRecovery: true
        )).statusOwner == .backendChecking)
        #expect(AgentSurfaceState.resolve(.init(
            needsBackendRecovery: true
        )).statusOwner == .backendUnavailable)
    }

    @Test("a repair pause owns the dock and status until a decision card takes precedence")
    func repairPauseIsOneHostState() {
        let paused = AgentSurfaceState.resolve(.init(hasRepairPause: true))
        #expect(paused.dockOwner == .repairRecovery)
        #expect(paused.statusOwner == .repairPaused)
        let pausedWithOutdated = AgentSurfaceState.resolve(.init(hasRepairPause: true, hasOutdatedApproval: true))
        #expect(pausedWithOutdated.statusOwner == .repairPaused)
        let decision = AgentSurfaceState.resolve(.init(hasGateApproval: true, hasRepairPause: true))
        #expect(decision.dockOwner == .gateApproval)
        #expect(decision.statusOwner == .actionRequired)
    }

    @Test("an outdated approval is reported when no work or decision is active")
    func outdatedApprovalWhenIdle() {
        #expect(AgentSurfaceState.resolve(.init(hasOutdatedApproval: true)).statusOwner == .approvalOutdated)
        #expect(AgentSurfaceState.resolve(.init(hasOutdatedApproval: true)).dockOwner == .composer)
        #expect(AgentSurfaceState.resolve(.init(isStreaming: true, hasOutdatedApproval: true)).statusOwner == .stream)
        #expect(AgentSurfaceState.resolve(.init(hasBatchRun: true, hasOutdatedApproval: true)).statusOwner == .batchRun)
    }
}
