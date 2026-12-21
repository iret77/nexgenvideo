import Testing
@testable import NexGenVideo

@MainActor
@Suite("Brief workspace state")
struct BriefWorkspaceStateTests {
    @Test("the song range stays editable while the Brief waits for the user")
    func rangeIsOpenWhenNothingRuns() {
        for blocker in [nil, .dialog, .repairPause] as [AgentService.ComposerBlocker?] {
            #expect(PlaybackRangeLock.reason(nextPhase: "brief", runningPhase: nil, agentIsWorking: false, blocker: blocker) == nil)
        }
    }

    @Test("a locked song range names what blocks it")
    func lockNamesItsCause() {
        func reason(_ phase: String? = "brief", running: String? = nil, working: Bool = false,
                    blocker: AgentService.ComposerBlocker? = nil) -> String? {
            PlaybackRangeLock.reason(nextPhase: phase, runningPhase: running, agentIsWorking: working, blocker: blocker)
        }
        let analysis = PhaseDisplay.label("analysis")
        #expect(reason(running: "analysis")?.hasPrefix(analysis) == true)
        #expect(reason(working: true)?.contains("working on the Brief") == true)
        #expect(reason(blocker: .gateApproval)?.contains("your decision") == true)
        #expect(reason("treatment")?.contains("Reopen Brief") == true)
    }

    @Test("an empty Brief says whether the AI waits for an answer")
    func emptyBriefNamesTheOpenQuestion() {
        #expect(PhaseStartPresentation.emptyBrief(status: .question).contains("answer the open question"))
        #expect(PhaseStartPresentation.emptyBrief(status: .notStarted) == PhaseStartPresentation.message("brief"))
        #expect(!PhaseStartPresentation.emptyBrief(status: .incomplete).contains("open question"))
    }
}
