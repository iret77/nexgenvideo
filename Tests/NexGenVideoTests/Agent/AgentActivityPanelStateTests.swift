import AppKit
import SwiftUI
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

    private static func result(_ title: String, outcome: AgentResultSummary.Outcome = .done) -> AgentLastResult {
        let summary = AgentResultSummary(title: title, outcome: outcome,
            facts: [.init(kind: .note, label: "Step", value: title, state: .ok, note: nil)])
        return AgentLastResult(message: AgentMessage(role: .assistant, blocks: [.text(title)]), summary: summary,
            title: title, prose: nil)
    }

    @Test("while work runs every finished result is an Earlier row; idle, only the newest is the card")
    func earlierResultsAreRows() {
        let empty = AgentLastResult(message: AgentMessage(role: .assistant, blocks: []), summary: nil,
            title: "Agent message", prose: nil)
        let results = [Self.result("Song analyzed"), Self.result("Brief saved"), empty]
        let running = AgentActivityResults(results: results, workRunning: true)
        #expect(running.current == nil)
        #expect(running.earlier.map(\.title) == ["Song analyzed", "Brief saved"])
        let idle = AgentActivityResults(results: results, workRunning: false)
        #expect(idle.current?.title == "Brief saved")
        #expect(idle.earlier.map(\.title) == ["Song analyzed"])
    }

    @Test("a result shows its outcome only while it still needs the user")
    func outcomeOnlyWhileNeeded() {
        #expect(AgentResultState.needsUser(outcome: .needsReview, isNewest: true, decisionOpen: true, workRunning: false))
        #expect(!AgentResultState.needsUser(outcome: .needsReview, isNewest: true, decisionOpen: false, workRunning: false))
        #expect(!AgentResultState.needsUser(outcome: .needsReview, isNewest: false, decisionOpen: true, workRunning: false))
        #expect(AgentResultState.needsUser(outcome: .blocked, isNewest: true, decisionOpen: false, workRunning: false))
        #expect(!AgentResultState.needsUser(outcome: .blocked, isNewest: true, decisionOpen: false, workRunning: true))
        #expect(AgentResultState.glyph(outcome: .needsReview, isNewest: true, decisionOpen: true, workRunning: false).symbol
            == AgentResultSummary.Outcome.needsReview.glyph.symbol)
        #expect(AgentResultState.glyph(outcome: .needsReview, isNewest: true, decisionOpen: false, workRunning: true).symbol
            == AgentResultSummary.Outcome.done.glyph.symbol)
        #expect(AgentResultState.glyph(outcome: .blocked, isNewest: false, decisionOpen: false, workRunning: false).symbol
            != AgentResultSummary.Outcome.blocked.glyph.symbol)
    }

    @Test("every tab shows the same state for the same result")
    @MainActor func oneStateInEveryTab() throws {
        func message(_ id: String, _ outcome: String) -> AgentMessage {
            AgentMessage(role: .assistant, blocks: [.toolUse(id: id, name: "mcp__nexgen__show_result_summary",
                inputJSON: #"{"title":"\#(id)","outcome":"\#(outcome)","facts":[{"kind":"note","label":"Step","value":"Saved","state":"ok"},{"kind":"note","label":"Lyrics","value":"One line open","state":"attention"}]}"#)])
        }
        let messages = [AgentMessage(role: .user, blocks: [.text("One")]), message("older", "blocked"),
            AgentMessage(role: .user, blocks: [.text("Two")]), message("newest", "needs_review")]
        let finished = AgentTranscriptProjection.finishedResults(messages: messages, isStreaming: false)
        #expect(finished.count == 2)
        let projection = DiagnosticsProjection(messages: messages)
        let results = projection.results(in: messages)
        #expect(results.map(\.id) == ["older", "newest"])
        #expect(results.allSatisfy { $0.summary.facts.count == 2 })
        for decisionOpen in [true, false] {
            let states = AgentResultStates(results: finished, decisionOpen: decisionOpen, workRunning: false)
            let log = AgentDiagnosticsLog.entries(messages: messages, toolResults: ["older": .init(content: [], isError: false),
                "newest": .init(content: [], isError: false)], problems: [], results: states, isStreaming: false)
            for (result, activity) in zip(results, finished) {
                let shown = states.glyph(for: activity)
                #expect(states.glyph(callID: result.id, outcome: result.summary.outcome) == shown)
                #expect(log.first { $0.id == result.id }?.glyph == shown)
            }
        }
    }

    @Test("a decided result does not wait for a question that came later")
    func decidedResultIgnoresLaterDecision() throws {
        let message = AgentMessage(role: .assistant, blocks: [.toolUse(id: "result", name: "show_result_summary",
            inputJSON: #"{"title":"Script","outcome":"needs_review","facts":[{"kind":"note","label":"Step","value":"Saved","state":"ok"}]}"#)])
        var result = try #require(AgentTranscriptProjection.finishedResults(messages: [
            AgentMessage(role: .user, blocks: [.text("Write the script")]), message], isStreaming: false).last)
        func waits(_ ownApproval: Bool?) -> Bool {
            result.ownApprovalIsOpen = ownApproval
            return AgentResultStates(results: [result], decisionOpen: true, workRunning: false).glyph(for: result).symbol
                == AgentResultSummary.Outcome.needsReview.glyph.symbol
        }
        #expect(waits(true))
        #expect(!waits(nil))
        #expect(!waits(false))

        // The question a turn asked itself is its own decision until the next turn begins.
        func turn(_ id: String) -> [AgentMessage] {
            [AgentMessage(role: .user, blocks: [.text("Write the script")]),
             AgentMessage(role: .assistant, blocks: message.blocks + [.toolUse(id: id, name: "mcp__nexgen__show_dialog", inputJSON: "{}")]),
             AgentMessage(role: .user, blocks: [.toolResult(toolUseId: id, content: [.text("Presented.")], isError: false)])]
        }
        let asked = AgentTranscriptProjection.finishedResults(messages: turn("one") + turn("two"), isStreaming: false)
        #expect(asked.map(\.ownApprovalIsOpen) == [nil, true])
    }

    @Test("calls the host never ran are no problems, and one open problem reads in the singular")
    func onlyRealFailuresCount() {
        func call(_ id: String, _ tool: String, _ detail: String) -> [AgentMessage] {
            [AgentMessage(role: .assistant, blocks: [.toolUse(id: id, name: tool, inputJSON: "{}")]),
             AgentMessage(role: .user, blocks: [.toolResult(toolUseId: id, content: [.text(detail)], isError: true)])]
        }
        let skipped = call("stopped", "get_timeline", AgentToolOutcome.cancelled)
            + call("later", "write_brief", AgentToolOutcome.notExecuted)
        #expect(DiagnosticsProjection(messages: skipped).problems.isEmpty)
        let failed = DiagnosticsProjection(messages: skipped + call("save", "write_script", "The script is locked."))
        #expect(failed.problems.map(\.id) == ["save"])
        #expect(failed.status.hasPrefix("1 open problem ·"))
    }

    @Test("a failed approval is resolved only by a later approval of the same version")
    func failedApprovalResolution() {
        func record(_ state: AgentHostStateRecord.State, _ phase: String, path: String?, sha: String? = nil) -> AgentMessage {
            AgentMessage(role: .assistant, blocks: [], hostStateRecords: [.init(state: state, phase: phase,
                toolName: "approve_gate", action: .none, artifactPath: path, byteComparison: nil,
                previousSHA256: nil, currentSHA256: sha)])
        }
        func problem(_ failure: AgentMessage, then later: AgentMessage) -> DiagnosticsProjection.Problem? {
            DiagnosticsProjection(messages: [failure, later]).problems.first
        }
        let failure = record(.approvalFailed, "script", path: "script/v1.yaml", sha: "one")
        #expect(problem(failure, then: record(.approved, "script", path: "script/v1.yaml", sha: "one"))?.resolved == true)
        for other in [record(.approved, "script", path: "script/v2.yaml", sha: "two"), record(.approved, "script", path: "script/v1.yaml", sha: "two")] {
            #expect(problem(failure, then: other)?.unclear == true)
        }
        #expect(problem(failure, then: record(.approved, "brief", path: "brief/brief.yaml", sha: "one"))?.isOpen == true)
        // Records of older builds name no document, so a later approval proves nothing about them.
        #expect(problem(record(.approvalFailed, "script", path: nil), then: record(.approved, "script", path: "script/v1.yaml"))?.unclear == true)
    }

    @MainActor @Test("opened content keeps the row rhythm, and an empty section adds no space")
    func disclosureGap() {
        func height<V: View>(_ expanded: Bool, @ViewBuilder _ content: () -> V) -> CGFloat {
            NSHostingView(rootView: DisclosureSection("Title", isExpanded: .constant(expanded), content: content)
                .frame(width: 200)).fittingSize.height
        }
        let closed = height(false) { Color.clear.frame(height: 10) }
        #expect(height(true) { Color.clear.frame(height: 10) } == closed + 10 + AppTheme.Spacing.smMd)
        #expect(height(true) { EmptyView() } == height(false) { EmptyView() })
    }

    @Test("the technical log names steps in plain words")
    @MainActor func logTitles() {
        let approval = AgentHostStateRecord(state: .approved, phase: "project_init", toolName: "approve_gate", action: .none,
            artifactPath: nil, byteComparison: nil, previousSHA256: nil, currentSHA256: nil)
        let messages = [AgentMessage(role: .assistant, blocks: [.toolUse(id: "gate", name: "mcp__nexgen__approve_gate",
            inputJSON: #"{"phase":"project_init"}"#)]), AgentMessage(role: .assistant, blocks: [], hostStateRecords: [approval])]
        let titles = AgentDiagnosticsLog.entries(messages: messages, toolResults: [:], problems: [],
            results: .init(results: [], decisionOpen: false, workRunning: false), isStreaming: false).map(\.title)
        #expect(titles == ["Requesting approval · \(PhaseDisplay.label("project_init"))", "\(PhaseDisplay.label("project_init")) approved"])
    }

    @Test("the activity input is the one input place: kept while a task runs or a decision is open, only sending waits")
    func oneInputPlace() {
        for running in [AgentSurfaceState.Input(isStreaming: true), .init(phaseIsRunning: true), .init(hasBatchRun: true), .init()] {
            #expect(AgentActivityComposer.resolve(dockOwner: AgentSurfaceState.resolve(running).dockOwner) == .input)
        }
        for decision in [AgentSurfaceState.Input(hasDialog: true, isStreaming: true), .init(hasGateApproval: true),
                         .init(hasSpendApproval: true)] {
            #expect(AgentActivityComposer.resolve(dockOwner: AgentSurfaceState.resolve(decision).dockOwner) == .input)
        }
        #expect(AgentActivityComposer.sendBlocker(hasText: true, decision: .gateApproval, isStreaming: true, canStream: true)
            == "Resolve the open decision before sending this reply.")
        #expect(AgentActivityComposer.sendBlocker(hasText: true, decision: .hostFollowUp, isStreaming: false, canStream: true)
            == "Your answer is being handed to the AI.")
        #expect(AgentActivityComposer.sendBlocker(hasText: false, decision: .dialog, isStreaming: false, canStream: true) == nil)
        #expect(AgentActivityComposer.sendBlocker(hasText: true, decision: nil, isStreaming: true, canStream: true)
            == "Wait for the current task to finish before sending this reply.")
        #expect(AgentActivityComposer.sendBlocker(hasText: false, decision: nil, isStreaming: true, canStream: true) == nil)
        #expect(AgentActivityComposer.sendBlocker(hasText: true, decision: nil, isStreaming: false, canStream: true) == nil)
    }

    @Test("a running batch names what it makes and counts the request in progress, without canceled requests")
    func batchProgressLabel() throws {
        let sketching = try #require(AgentBatchProgress(states: [.complete, .complete, .running, .queued],
            phase: "storyboard", modalities: ["image", "image", "image", "image"]))
        #expect(sketching.finished == 2)
        #expect(sketching.label == "Sketching moment 3 of 4")
        #expect(AgentBatchProgress(states: [.running, .canceled, .canceled], phase: "storyboard",
            modalities: ["image", "image", "image"])?.label == "Sketching moment 1 of 1")
        #expect(AgentBatchProgress(states: [.failed, .queued], phase: "bible", modalities: ["image", "image"])?.label
            == "Generating image 2 of 2")
        #expect(AgentBatchProgress(states: [.complete, .running], phase: nil, modalities: ["image", "video"])?.label
            == "Generating video 2 of 2")
        #expect(AgentBatchProgress(states: [.complete, .canceled], phase: nil, modalities: ["video", "video"])?.label
            == "1 of 1 finished")
        let images = ["image", "image", "image"]
        #expect(AgentBatchProgress(states: [.queued, .running], phase: nil, modalities: images)?.current == 2)
        #expect(AgentBatchProgress(states: [.running, .complete, .complete], phase: nil, modalities: images)?.current == 1)
        #expect(AgentBatchProgress(states: [.canceled], phase: nil, modalities: ["image"]) == nil)
        #expect(AgentBatchProgress(states: [], phase: nil, modalities: []) == nil)
    }

    @Test("the live strip keeps the newest images and one loading tile")
    func newestThumbnails() {
        let home = URL(fileURLWithPath: "/fixture/Project.ngv")
        let images = (1...5).map { ProductionImage(id: "i\($0)", home: home, root: home, path: "media/\($0).png",
            title: "Sketch \($0)", group: "batch") }
        #expect(AgentLiveThumbnail.newest(images, running: "next").map(\.id)
            == ["image-i3", "image-i4", "image-i5", "loading-next"])
        #expect(AgentLiveThumbnail.newest(images, running: nil).map(\.id) == ["image-i2", "image-i3", "image-i4", "image-i5"])
        #expect(AgentLiveThumbnail.newest([], running: "first").map(\.id) == ["loading-first"])
    }

    @MainActor @Test func onlyADetailLongerThanTwoLinesOffersMore() {
        let long = String(repeating: "Two looks are ready for the night scenes. ", count: 6)
        #expect(AgentDecisionCard.isLong(long, width: 300, scale: 1))
        #expect(!AgentDecisionCard.isLong(long, width: 3000, scale: 1))
        #expect(!AgentDecisionCard.isLong("Phase approval", width: 300, scale: 1))
    }
}
