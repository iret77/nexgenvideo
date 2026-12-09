import Foundation
import Testing
@testable import NexGenVideo

@Suite("AI activity panel state")
struct AgentActivityPanelStateTests {
    private static func layout(_ owner: AgentSurfaceState.StatusOwner, decision: Bool = false,
                               phaseLive: Bool = false, inProduction: Bool = false) -> AgentActivityLayout {
        AgentActivityLayout.resolve(statusOwner: owner, hasUsableDecision: decision,
            phaseRunIsLive: phaseLive, isInProduction: inProduction)
    }

    @Test("an open decision is the live card and replaces Open Production")
    func decisionIsLive() {
        let layout = Self.layout(.actionRequired, decision: true)
        #expect(layout.live == .decision)
        #expect(layout.showsDecisionCard)
        #expect(!layout.showsOpenProduction)
    }

    @Test("a running phase shows its card and offers Open Production only outside Production")
    func phaseRun() {
        let elsewhere = Self.layout(.phaseRun, phaseLive: true)
        #expect(elsewhere.live == .phaseRun)
        #expect(!elsewhere.showsDecisionCard)
        #expect(elsewhere.showsOpenProduction)
        #expect(!Self.layout(.phaseRun, phaseLive: true, inProduction: true).showsOpenProduction)
    }

    @Test("a phase owner without a running snapshot keeps the plain status")
    func phaseOwnerWithoutSnapshot() {
        #expect(Self.layout(.phaseRun).live == .status)
    }

    @Test("a usable decision beside running generation gets its card under the generation status")
    func decisionBesideGeneration() {
        let layout = Self.layout(.spendRun, decision: true)
        #expect(layout.live == .status)
        #expect(layout.showsDecisionCard)
        #expect(!layout.showsOpenProduction)
    }

    @Test("an idle panel offers Open Production only from another workspace")
    func idle() {
        let elsewhere = Self.layout(.ready)
        #expect(elsewhere.live == .status)
        #expect(!elsewhere.showsDecisionCard)
        #expect(elsewhere.showsOpenProduction)
        #expect(!Self.layout(.ready, inProduction: true).showsOpenProduction)
    }

    @Test("stage nodes follow the runner's zero-based stage index")
    func stageNodes() throws {
        let progress = try #require(AgentStageProgress(completed: 1, total: 7))
        #expect(progress.current == 2)
        #expect(progress.nodes == [.done, .current, .open, .open, .open, .open, .open])
        #expect(progress.label == "Stage 2 of 7")
    }

    @Test("stage index clamps to the reported stages and no total means no stepper")
    func stageBounds() {
        #expect(AgentStageProgress(completed: 0, total: 0) == nil)
        #expect(AgentStageProgress(completed: 2, total: -1) == nil)
        #expect(AgentStageProgress(completed: -4, total: 3)?.nodes == [.current, .open, .open])
        #expect(AgentStageProgress(completed: 9, total: 3)?.nodes == [.done, .done, .current])
    }

    @Test("the next phase shows its most urgent live state")
    func nextPhaseState() {
        func state(running: String? = nil, failed: String? = nil, decision: String? = nil,
                   task: String? = nil, revision: Set<String> = []) -> AgentNextPhase.State? {
            AgentNextPhase.resolve(nextPhase: "analysis", runningPhase: running, failedPhase: failed,
                decisionPhase: decision, taskPhase: task, revisionPhases: revision)?.state
        }
        #expect(state(running: "analysis", decision: "analysis") == .running)
        #expect(state(failed: "analysis", decision: "analysis") == .needsYou)
        #expect(state(failed: "analysis", revision: ["analysis"]) == .failed)
        #expect(state(task: "analysis", revision: ["analysis"]) == .needsRevision)
        #expect(state(task: "analysis") == .inProgress)
        #expect(state(running: "brief", failed: "brief", decision: "brief", task: "brief", revision: ["brief"]) == nil)
        #expect(AgentNextPhase.resolve(nextPhase: nil, runningPhase: "analysis", failedPhase: nil,
            decisionPhase: nil, taskPhase: nil, revisionPhases: []) == nil)
    }

    @Test("an open decision names its phase and kind")
    func decisionPrompt() throws {
        let gate = try #require(AgentDecisionPrompt.resolve(dockOwner: .gateApproval, gateIsRewind: false, phase: "analysis"))
        #expect(gate.kind == .gate)
        #expect(gate.title == "\(PhaseDisplay.label("analysis")) needs you")
        #expect(AgentDecisionPrompt.resolve(dockOwner: .gateApproval, gateIsRewind: true, phase: "analysis")?.kind == .revision)
        #expect(AgentDecisionPrompt.resolve(dockOwner: .spendApproval, gateIsRewind: false, phase: nil)?.kind == .spend)
        let dialog = try #require(AgentDecisionPrompt.resolve(dockOwner: .dialog, gateIsRewind: false, phase: nil))
        #expect(dialog.kind == .dialog)
        #expect(dialog.title == "Your decision is needed")
        for owner in [AgentSurfaceState.DockOwner.composer, .repairRecovery, .backendRecovery] {
            #expect(AgentDecisionPrompt.resolve(dockOwner: owner, gateIsRewind: false, phase: "analysis") == nil)
        }
    }

    @Test("the Sessions command opens the Sessions tab and closing history returns to Activity")
    func tabSelection() {
        #expect(AgentActivityTab.selected(stored: .decisions, sessionsPresented: true) == .sessions)
        #expect(AgentActivityTab.selected(stored: .sessions, sessionsPresented: false) == .activity)
        #expect(AgentActivityTab.selected(stored: .diagnostics, sessionsPresented: false) == .diagnostics)
        #expect(AgentActivityTab.allCases.map(\.probe)
            == ["agent.activity", "agent.decisions", "agent.diagnostics", "agent.sessions"])
    }

    @Test("notices after the last result stay beside it")
    func trailingNotices() {
        let result = AgentMessage(role: .assistant, blocks: [.text("Done")])
        let earlier = AgentNoticeReceipt(id: UUID(), text: "Earlier notice")
        let interrupted = AgentNoticeReceipt(id: UUID(), text: "Response interrupted")
        let items: [AgentTranscriptItem] = [.notice(earlier), .assistantResult(result), .notice(interrupted)]
        #expect(AgentActivityNotices.trailing(items).map(\.text) == ["Response interrupted"])
        #expect(AgentActivityNotices.trailing([.notice(earlier)]).map(\.text) == ["Earlier notice"])
        #expect(AgentActivityNotices.trailing([.assistantResult(result)]).isEmpty)
    }
}
