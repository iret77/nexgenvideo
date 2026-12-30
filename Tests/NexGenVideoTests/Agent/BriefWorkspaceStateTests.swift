import Testing
@testable import NexGenVideo

@MainActor
@Suite("Brief workspace state")
struct BriefWorkspaceStateTests {
    @Test("the song range stays editable while the Brief waits for the user")
    func rangeIsOpenWhenNothingRuns() {
        for blocker in [nil, .dialog, .repairPause, .storyChoice] as [AgentService.ComposerBlocker?] {
            #expect(PlaybackRangeLock.reason(nextPhase: "brief", runningPhase: nil, agentTaskPhase: nil, blocker: blocker) == nil)
        }
    }

    @Test("a locked song range names what blocks it")
    func lockNamesItsCause() {
        func reason(_ phase: String? = "brief", running: String? = nil, task: String? = nil,
                    blocker: AgentService.ComposerBlocker? = nil) -> String? {
            PlaybackRangeLock.reason(nextPhase: phase, runningPhase: running, agentTaskPhase: task, blocker: blocker)
        }
        let analysis = PhaseDisplay.label("analysis")
        #expect(reason(running: "analysis")?.hasPrefix(analysis) == true)
        #expect(reason(task: "brief")?.contains("working on the Brief") == true)
        #expect(reason(blocker: .gateApproval)?.contains("your decision") == true)
        #expect(reason("treatment")?.contains("Reopen Brief") == true)
    }

    @Test("an agent task outside the Brief leaves the song range open")
    func unrelatedAgentWorkKeepsRangeOpen() {
        #expect(PlaybackRangeLock.reason(nextPhase: "brief", runningPhase: nil, agentTaskPhase: nil, blocker: nil) == nil)
        #expect(PlaybackRangeLock.reason(nextPhase: "brief", runningPhase: nil, agentTaskPhase: "media", blocker: nil) == nil)
        #expect(PlaybackRangeLock.reason(nextPhase: "brief", runningPhase: nil, agentTaskPhase: "brief", blocker: nil) != nil)
    }

    @Test("an empty Brief says whether the AI waits for an answer")
    func emptyBriefNamesTheOpenQuestion() {
        #expect(PhaseStartPresentation.emptyBrief(status: .question).contains("answer the open question"))
        #expect(PhaseStartPresentation.emptyBrief(status: .notStarted) == PhaseStartPresentation.message("brief"))
        #expect(!PhaseStartPresentation.emptyBrief(status: .incomplete).contains("open question"))
    }
}
