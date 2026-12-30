import Foundation
import NexGenEngine
import os
import Testing
@testable import NexGenVideo

@Suite("Agent activity status")
struct AgentActivityStatusTests {
    @Test("VoiceOver hears a new task with its step, then only each new step")
    func liveCardAnnouncements() {
        func card(_ title: String, _ step: String?) -> AgentLiveAnnouncement { .init(title: title, step: step) }
        let start = card("Continue Script", "Reading the Treatment")
        #expect(start.text(after: card("Continue Brief", "Saving")) == "Continue Script. Reading the Treatment")
        #expect(card("Continue Script", "Writing scene 2").text(after: start) == "Writing scene 2")
        #expect(start.text(after: start) == nil)
        #expect(card("Continue Script", nil).text(after: start) == nil)
        #expect(card("Continue Script", "").text(after: start) == nil)
        #expect(card("Continue Storyboard", nil).text(after: start) == "Continue Storyboard")
    }

    @Test("An exact phase continuation avoids duplication without trimming a more specific task")
    func phaseContinuationTitle() {
        let continuation = AgentTaskActivityPresentation(task: .init(title: "Continue References", phase: "bible"))
        #expect(continuation.title == "Continue References")
        #expect(continuation.expectedResult == "Prepare References for review")
        let specific = AgentTaskActivityPresentation(task: .init(title: "Continue Bible images", phase: "bible"))
        #expect(specific.title == "Continue Bible images · References")
        let otherPhase = AgentTaskActivityPresentation(task: .init(title: "Continue Bible", phase: "shotlist"))
        #expect(otherPhase.title == "Continue Bible · Shot List")
        let namedAction = AgentTaskActivityPresentation(task: .init(title: "Revise references", phase: "bible"))
        #expect(namedAction.title == "Revise references")
    }

    @Test("A completed tool call never reads finished while its turn continues; a failure stays visible")
    func toolCompletionStep() throws {
        let tool = "mcp__nexgen__list_models", at = Date(timeIntervalSince1970: 1_000)
        let started = AgentActivityEvent.startingCall(id: "models", tool: tool, inputJSON: "{}", at: at, in: [])
        func completed(failed: Bool, continuesTurn: Bool, detail: String? = nil) -> [AgentActivityEvent] {
            AgentActivityEvent.completingCall(id: "models", tool: tool, failed: failed, continuesTurn: continuesTurn,
                detail: detail, at: at, in: started)
        }
        #expect(AgentActivityEvent.shownStep(completed(failed: false, continuesTurn: true)) == "Planning the next step")
        #expect(completed(failed: false, continuesTurn: false).map(\.label) == started.map(\.label))
        let failed = completed(failed: true, continuesTurn: true, detail: "The catalog is offline.")
        #expect(AgentActivityEvent.shownStep(failed) == "Planning the next step")
        #expect(failed.first { $0.rejected }?.detail == "The catalog is offline.")
    }

    @Test("Of several announced calls the one that runs is shown, and a call that never ran is no failure")
    func announcedCalls() {
        let at = Date(timeIntervalSince1970: 1_000)
        var events = AgentActivityEvent.startingCall(id: "models", tool: "list_models", inputJSON: "{}", at: at, in: [])
        let first = events.last?.label
        events = AgentActivityEvent.startingCall(id: "timeline", tool: "get_timeline", inputJSON: "{}", at: at, in: events)
        let second = events.last?.label
        #expect(first != second)
        events = AgentActivityEvent.executing(id: "models", in: events)
        #expect(AgentActivityEvent.shownStep(events) == first)
        events = AgentActivityEvent.completingCall(id: "models", tool: "list_models", failed: false, continuesTurn: true,
            detail: nil, at: at, in: events)
        #expect(AgentActivityEvent.shownStep(events) == second)
        for detail in [AgentToolOutcome.cancelled, AgentToolOutcome.notExecuted] {
            let ended = AgentActivityEvent.completingCall(id: "timeline", tool: "get_timeline", failed: true,
                continuesTurn: false, detail: detail, at: at, in: events)
            #expect(!ended.contains { $0.rejected })
            #expect(AgentActivityEvent.shownStep(ended) == "Planning the next step")
        }
    }

    @Test("A running task keeps its own name; one that only names its phase reads as the work on the document")
    func runningTitle() {
        func title(_ task: String, document: Bool) -> String {
            AgentTaskActivityPresentation.runningTitle(task: .init(title: task, phase: "treatment"), hasDocument: { _ in document })
        }
        #expect(title("Continue Treatment", document: false) == "Drafting the treatment")
        #expect(title("Continue Treatment", document: true) == "Revising the treatment")
        #expect(title("Tighten the ending", document: true) == "Tighten the ending · Treatment")
    }

    @Test("Task identity and phase come from the host work order, not the latest tool")
    func taskIdentity() {
        let request = AgentMessage(role: .user, blocks: [.text("Host command")], hidden: true,
            userPresentation: .init(choiceRecord: .init(selections: [
                .init(label: "Task", values: ["Complete missing Bible images"]),
                .init(label: "Phase", values: ["bible"]),
            ], attachmentNames: [], confirmed: true), typedText: nil))
        let tool = AgentMessage(role: .assistant, blocks: [
            .toolUse(id: "read", name: "Read", inputJSON: #"{"file_path":"/project/treatment.md"}"#),
        ])
        let presentation = AgentTaskActivityPresentation(messages: [request, tool], phase: "render")
        #expect(presentation.title == "Complete missing Bible images · References")
        #expect(presentation.expectedResult == "Prepare References for review")
        let activity = AgentTranscriptProjection.turns(messages: [request, tool], isStreaming: true)
            .flatMap(\.items).compactMap { item -> AgentActivity? in
                guard case .activity(let value) = item else { return nil }
                return value
            }.last
        #expect(activity?.operationLabel == "Reading · treatment.md")
        #expect(!presentation.title.contains("Reading"))
    }

    @Test("A generic work order is never presented as an active production phase")
    func genericTaskDoesNotBorrowCurrentPhase() {
        let request = AgentMessage(role: .user, blocks: [], hidden: true,
            userPresentation: .init(choiceRecord: .init(selections: [
                .init(label: "Task", values: ["Organize media"]),
            ], attachmentNames: [], confirmed: true), typedText: nil))
        let presentation = AgentTaskActivityPresentation(messages: [request], phase: "bible")
        #expect(presentation.title == "Organize media")
        #expect(presentation.expectedResult == nil)
        #expect(ToolRunPresentation.label(for: "Read", inputJSON: "invalid") == "Reading a file")
    }

    @Test("Silence reads as quiet at sixty seconds and as lost only at the failure limit")
    func silenceThreshold() {
        let start = Date(timeIntervalSince1970: 1_000)
        let timing = AgentActivityTiming(startedAt: start, lastEventAt: start.addingTimeInterval(20))
        #expect(!timing.isQuiet(at: start.addingTimeInterval(79)))
        #expect(timing.isQuiet(at: start.addingTimeInterval(80)))
        #expect(!timing.isLost(at: start.addingTimeInterval(619)))
        #expect(timing.isLost(at: start.addingTimeInterval(620)))
    }

    @Test("A sign of life during one long answer resets the silence without counting as progress")
    func lifeSignTiming() {
        let start = Date(timeIntervalSince1970: 1_000)
        var timing = AgentActivityTiming(startedAt: start, lastEventAt: start.addingTimeInterval(5))
        timing.lifeSignAt = start.addingTimeInterval(900)
        #expect(!timing.isQuiet(at: start.addingTimeInterval(959)))
        #expect(!timing.isLost(at: start.addingTimeInterval(1_499)))
        #expect(timing.lastEventAt == start.addingTimeInterval(5))
    }

    @Test("Running work never reads as a problem, however long it is quiet")
    func neutralWording() {
        #expect(AgentActivityWork.agent.note(quiet: false) == "This can take several minutes.")
        for work in [AgentActivityWork.agent, .provider, .host] {
            #expect(work.note(quiet: true)?.contains("You don't need to do anything.") == true)
        }
        #expect(AgentActivityWork.host.note(quiet: false) == nil)
    }

    @Test("Visible step names carry no internal identifiers")
    func stepNamesWithoutIdentifiers() {
        #expect(ToolRunPresentation.label(for: "mcp__nexgen__approve_gate", inputJSON: #"{"phase":"project_init"}"#)
            == "Requesting approval · \(PhaseDisplay.label("project_init"))")
        #expect(ToolRunPresentation.label(for: "record_render", inputJSON: #"{"shot_id":"shot_004_a"}"#) == "Recording a render")
        #expect(ToolRunPresentation.label(for: "propose_model", inputJSON: #"{"model":"fal-ai/flux"}"#) == "Asking which model to use")
    }

    @Test("Provider confirmation is liveness, not step progress")
    func providerConfirmationTiming() {
        let start = Date(timeIntervalSince1970: 1_000)
        var timing = AgentActivityTiming(startedAt: start, lastEventAt: start.addingTimeInterval(5))
        #expect(timing.isQuiet(at: start.addingTimeInterval(65)))

        timing.providerConfirmedAt = start.addingTimeInterval(50)
        #expect(timing.lastEventAt == start.addingTimeInterval(5))
        #expect(timing.silence(at: start.addingTimeInterval(65)) == 15)
        #expect(!timing.isQuiet(at: start.addingTimeInterval(65)))
        #expect(timing.isQuiet(at: start.addingTimeInterval(110)))
        #expect(timing.elapsed(at: start.addingTimeInterval(110)) == 110)
    }

    @Test("Activity history keeps distinct recent steps")
    func eventHistory() {
        var events: [AgentActivityEvent] = []
        let start = Date(timeIntervalSince1970: 0)
        events = AgentActivityEvent.appending(.init(at: start, label: "Read project"), to: events)
        events = AgentActivityEvent.appending(.init(at: start.addingTimeInterval(1), label: "Read project"), to: events)
        #expect(events == [.init(at: start, label: "Read project")])
        for index in 0..<10 {
            events = AgentActivityEvent.appending(.init(at: start, label: "Step \(index)"), to: events, limit: 8)
        }
        #expect(events.count == 8)
        #expect(events.last?.label == "Step 9")
    }

    @Test("Provider status reaches unstructured child tasks of its run only")
    func providerSignalScope() async {
        let confirmations = OSAllocatedUnfairLock(initialState: 0)
        ProviderStatusSignal.confirmRunning()
        await ProviderStatusSignal.$observer.withValue({ confirmations.withLock { $0 += 1 } }) {
            await Task { ProviderStatusSignal.confirmRunning() }.value
            await Task.detached { ProviderStatusSignal.confirmRunning() }.value
        }
        ProviderStatusSignal.confirmRunning()
        #expect(confirmations.withLock { $0 } == 1)
    }

    @MainActor
    @Test("Batch liveness ignores batches that are not running")
    func batchProviderStatus() {
        let coordinator = GenerationBatchCoordinator()
        coordinator.recordProviderStatus(batchID: "stale")
        #expect(coordinator.providerConfirmedAt["stale"] == nil)
    }

    @Test("Earlier answers are marked while new work runs")
    func lastResultMarker() {
        let firstRequest = AgentMessage(role: .user, blocks: [.text("Write the treatment")])
        let earlier = AgentMessage(role: .assistant, blocks: [.text("The treatment is approved.")])
        let nextRequest = AgentMessage(role: .user, blocks: [.text("Draft the storyboard")])
        let current = AgentMessage(role: .assistant, blocks: [.text("Reading the treatment")])
        let messages = [firstRequest, earlier, nextRequest, current]
        let items = AgentTranscriptProjection.taskItems(messages: messages, isStreaming: true)
        let earlierID = "result-\(earlier.id.uuidString)"
        let currentID = "result-\(current.id.uuidString)"

        #expect(AgentTaskResultMarker.lastEarlierResultID(
            items: items, messages: messages, currentTurnBaseline: nextRequest.id, workIsRunning: true
        ) == earlierID)
        #expect(AgentTaskResultMarker.lastEarlierResultID(
            items: items, messages: messages, currentTurnBaseline: nil, workIsRunning: true
        ) == currentID)
        #expect(AgentTaskResultMarker.lastEarlierResultID(
            items: items, messages: messages, currentTurnBaseline: nextRequest.id, workIsRunning: false
        ) == nil)
        #expect(AgentTaskResultMarker.lastEarlierResultID(
            items: items, messages: messages, currentTurnBaseline: UUID(), workIsRunning: true
        ) == nil)
    }

    @MainActor
    @Test("Phase history records runner stage boundaries, not timer ticks")
    func phaseStageHistory() {
        let state = PipelinePhaseExecutionState()
        let runID = UUID()
        let start = Date(timeIntervalSince1970: 0)
        state.begin(runID: runID, projectRoot: FileManager.default.temporaryDirectory,
                    phase: "analysis", sourceFilename: "song.wav")
        #expect(state.snapshot?.lastEventAt == nil)
        func progress(_ stage: String, _ completed: Int) -> PhaseProgress {
            PhaseProgress(sourceFilename: "song.wav", stageID: stage, completedUnitCount: completed,
                          totalUnitCount: 3, nextStageID: nil)
        }
        state.update(runID: runID, progress: progress("decode_audio", 0), at: start)
        state.update(runID: runID, progress: progress("decode_audio", 0), at: start.addingTimeInterval(4))
        state.update(runID: runID, progress: progress("measure_structure", 1), at: start.addingTimeInterval(9))
        state.update(runID: UUID(), progress: progress("write_analysis", 2), at: start.addingTimeInterval(12))

        #expect(state.snapshot?.stageEvents.map(\.stageID) == ["decode_audio", "measure_structure"])
        #expect(state.snapshot?.stageEvents.map(\.at) == [start, start.addingTimeInterval(9)])
        #expect(state.snapshot?.lastEventAt == start.addingTimeInterval(9))
    }
}
