import Foundation
import Testing
@testable import NexGenVideo

@Suite("Production start and working states")
struct ProductionWorkStateTests {
    @Test("Without a workflow the center starts production; settings and existing workflows keep their surface")
    func centerContent() {
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .pipeline, showsPackSurface: false) == .startProduction)
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .story, showsPackSurface: false) == .startProduction)
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .project, showsPackSurface: false) == .phaseSurface)
        #expect(ProductionCenterContent.resolve(hasPipeline: false, tab: .pipeline, showsPackSurface: true) == .phaseSurface)
        #expect(ProductionCenterContent.resolve(hasPipeline: true, tab: .pipeline, showsPackSurface: false) == .phaseSurface)
    }

    @Test("The phase dock appears only for a workflow or an open host decision")
    func dockPresence() {
        #expect(!ProductionCenterContent.showsDock(hasPipeline: false, hostDecisionPending: false))
        #expect(ProductionCenterContent.showsDock(hasPipeline: false, hostDecisionPending: true))
        #expect(ProductionCenterContent.showsDock(hasPipeline: true, hostDecisionPending: false))
    }

    @Test("While the shown phase's work runs the center owns it; only a host decision brings the dock back")
    func dockDuringShownPhaseWork() {
        #expect(!ProductionCenterContent.showsDock(hasPipeline: true, hostDecisionPending: false, shownPhaseWorking: true))
        #expect(ProductionCenterContent.showsDock(hasPipeline: true, hostDecisionPending: true, shownPhaseWorking: true))
        #expect(ProductionCenterContent.showsDock(hasPipeline: true, hostDecisionPending: false, shownPhaseWorking: false))
    }

    @Test("Start production is enabled only when nothing else owns the project, and starting disables it")
    func startState() {
        let idle = ProductionStartState.resolve(starting: false, packUnavailable: false,
            hostDecisionPending: false, workRunning: false)
        #expect(idle == .available)
        #expect(idle.isEnabled)
        #expect(idle.reason == nil)
        #expect(idle.title == "Production not started")
        #expect(idle.message(workflowName: "Music Video").contains("the Music Video workflow"))
        #expect(idle.message(workflowName: nil).contains("this project's workflow"))

        let starting = ProductionStartState.resolve(starting: true, packUnavailable: false,
            hostDecisionPending: true, workRunning: true)
        #expect(starting == .starting)
        #expect(!starting.isEnabled)
        #expect(starting.title == "Setting up production…")
        #expect(starting.message(workflowName: "Music Video") == "The workflow appears here when setup is complete.")

        for state in [
            ProductionStartState.resolve(starting: false, packUnavailable: true, hostDecisionPending: false, workRunning: false),
            ProductionStartState.resolve(starting: false, packUnavailable: false, hostDecisionPending: true, workRunning: false),
            ProductionStartState.resolve(starting: false, packUnavailable: false, hostDecisionPending: false, workRunning: true),
        ] {
            #expect(!state.isEnabled)
            #expect(state.reason?.isEmpty == false)
        }
    }

    @Test("Agent work on a phase names its latest step and can be stopped; other phases are idle")
    func agentPhaseWork() {
        let started = Date(timeIntervalSince1970: 1_000)
        let events = [AgentActivityEvent(at: started, label: "Agent request started"),
                      AgentActivityEvent(at: started, label: "Listing generation models")]
        let work = PhaseWorkActivity.resolve(phase: "brief", hostRun: nil, agentTaskPhase: "brief",
            agentEvents: events, agentStartedAt: started)
        #expect(work?.source == .agent)
        #expect(work?.step == "Listing generation models")
        #expect(work?.startedAt == started)
        #expect(work?.canStop == true)
        #expect(work?.title(hasResult: false) == "Drafting the brief")
        #expect(work?.title(hasResult: true) == "Revising the brief")
        #expect(PhaseWorkActivity.resolve(phase: "treatment", hostRun: nil, agentTaskPhase: "brief",
            agentEvents: events, agentStartedAt: started) == nil)
        #expect(PhaseWorkActivity.resolve(phase: "brief", hostRun: nil, agentTaskPhase: nil,
            agentEvents: events, agentStartedAt: started) == nil)
    }

    @Test("A host phase run names its stage and is not stopped from the workspace")
    func hostPhaseWork() {
        var run = PipelinePhaseExecutionSnapshot(runID: UUID(), projectRootPath: "/project", phase: "analysis",
            sourceFilename: "song.mp3", stageID: "measure_structure", completedUnitCount: 1, totalUnitCount: 7,
            nextStageID: nil, status: .running)
        let work = PhaseWorkActivity.resolve(phase: "analysis", hostRun: run, agentTaskPhase: nil,
            agentEvents: [], agentStartedAt: nil)
        #expect(work?.source == .host)
        #expect(work?.step == "Measuring rhythm and structure")
        #expect(work?.startedAt == run.startedAt)
        #expect(work?.canStop == false)
        #expect(work?.progress == PhaseWorkActivity.UnitProgress(completed: 1, total: 7))
        // The center counts like the activity card: one stage finished means the second runs.
        #expect(work?.progress?.text == "Stage 2 of 7")
        #expect(work?.progress?.text == AgentStageProgress(completed: 1, total: 7)?.label)
        run.status = .completed
        #expect(PhaseWorkActivity.resolve(phase: "analysis", hostRun: run, agentTaskPhase: nil,
            agentEvents: [], agentStartedAt: nil) == nil)
    }

    @Test("Progress is determinate only for a runner-reported total and stays within it")
    func reportedProgress() {
        #expect(PhaseWorkActivity.UnitProgress.reported(completed: 0, total: 0) == nil)
        #expect(PhaseWorkActivity.UnitProgress.reported(completed: 3, total: 8)?.fraction == 3.0 / 8.0)
        #expect(PhaseWorkActivity.UnitProgress.reported(completed: 9, total: 8) == PhaseWorkActivity.UnitProgress(completed: 8, total: 8))
        #expect(PhaseWorkActivity.UnitProgress.reported(completed: -1, total: 8) == PhaseWorkActivity.UnitProgress(completed: 0, total: 8))
        let started = Date(timeIntervalSince1970: 1_000)
        let agent = PhaseWorkActivity.resolve(phase: "brief", hostRun: nil, agentTaskPhase: "brief",
            agentEvents: [AgentActivityEvent(at: started, label: "Listing generation models")], agentStartedAt: started)
        #expect(agent?.progress == nil)
    }

    @Test("After a completed tool the running phase's step is the next step, never finished")
    func toolCompletionWhileRunning() throws {
        let success = try #require(AgentActivityEvent.toolCompletionLabel(tool: "mcp__nexgen__list_models",
            failed: false, continuesTurn: true))
        let started = Date(timeIntervalSince1970: 1_000)
        let events = AgentActivityEvent.appending(.init(at: started, label: success),
            to: [AgentActivityEvent(at: started, label: "Listing generation models")])
        let work = PhaseWorkActivity.resolve(phase: "brief", hostRun: nil, agentTaskPhase: "brief",
            agentEvents: events, agentStartedAt: started)
        #expect(work?.step == "Planning the next step")
    }

    @Test("The direction input is hidden while the AI works and returns once the result exists")
    func directionInput() {
        let work = PhaseWorkActivity(phase: "brief", source: .agent, step: "Writing · brief.yaml",
            startedAt: nil, canStop: true)
        let drafting = PhaseWorkspaceContent.resolve(hasResult: false, work: work)
        #expect(drafting == .working(work))
        #expect(drafting.workWithoutResult == work)
        #expect(!drafting.acceptsDirection)
        let revising = PhaseWorkspaceContent.resolve(hasResult: true, work: work)
        #expect(revising.workOnResult == work)
        #expect(revising.workWithoutResult == nil)
        #expect(!revising.acceptsDirection)
        let drafted = PhaseWorkspaceContent.resolve(hasResult: true, work: nil)
        #expect(drafted == .result(working: nil))
        #expect(drafted.acceptsDirection)
        #expect(PhaseWorkspaceContent.resolve(hasResult: false, work: nil) == .idle)
        #expect(PhaseWorkspaceContent.idle.acceptsDirection)
    }
}
