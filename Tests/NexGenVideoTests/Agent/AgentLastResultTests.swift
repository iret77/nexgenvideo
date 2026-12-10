import Foundation
import Testing
@testable import NexGenVideo

@Suite("AI activity last result")
struct AgentLastResultTests {
    private static let summaryJSON = #"{"title":"Project set up","outcome":"done","facts":[{"kind":"track","label":"Track","value":"claude-mouse.mp3","state":"ok"},{"kind":"title","label":"Title","value":"Claude Mouse","state":"info","note":"from file name"}]}"#

    private static func workOrder(_ task: String, phase: String?) -> AgentMessage {
        var selections: [AgentChoiceRecord.Selection] = [.init(label: "Task", values: [task])]
        if let phase { selections.append(.init(label: "Phase", values: [phase])) }
        return AgentMessage(role: .user, blocks: [.text("Host command")], hidden: true,
            userPresentation: .init(choiceRecord: .init(selections: selections, attachmentNames: [], confirmed: true),
                typedText: nil))
    }

    private static func summaryCall(_ id: String, json: String = summaryJSON) -> AgentContentBlock {
        .toolUse(id: id, name: "mcp__nexgen__" + ToolName.showResultSummary.rawValue, inputJSON: json)
    }

    @Test("a finished turn's summary becomes the card and its prose stays behind Full message")
    func summaryAndProse() throws {
        let request = Self.workOrder("Set up the project", phase: "project_init")
        let read = AgentMessage(role: .assistant, blocks: [.toolUse(id: "read", name: "get_project_state", inputJSON: "{}")])
        let readResult = AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "read", content: [.text("{}")], isError: false)])
        let answer = AgentMessage(role: .assistant, blocks: [.text("The project is ready."), Self.summaryCall("sum")])
        let result = try #require(AgentTranscriptProjection.lastResult(
            messages: [request, read, readResult, answer], isStreaming: false))
        #expect(result.message.id == answer.id)
        #expect(result.title == "Project set up")
        #expect(result.summary?.facts.map(\.label) == ["Track", "Title"])
        #expect(result.summary?.facts.last?.note == "from file name")
        #expect(result.prose?.blocks == [.text("The project is ready.")])
    }

    @Test("the running turn never reads as its own result")
    func runningTurnIsSkipped() throws {
        let earlier = AgentMessage(role: .assistant, blocks: [.text("The brief is approved.")])
        let request = Self.workOrder("Continue production", phase: "production_design")
        let streaming = AgentMessage(role: .assistant, blocks: [.text("Reading the brief")])
        let messages = [earlier, request, streaming]
        let running = try #require(AgentTranscriptProjection.lastResult(messages: messages, isStreaming: true))
        #expect(running.message.id == earlier.id)
        let finished = try #require(AgentTranscriptProjection.lastResult(messages: messages, isStreaming: false))
        #expect(finished.message.id == streaming.id)
        #expect(finished.title == "Continue production")
        #expect(finished.summary == nil)
    }

    @Test("an interrupted answer never displaces the last completed result")
    func interruptedAnswerIsSkipped() throws {
        let first = Self.workOrder("Set up the project", phase: "project_init")
        let answer = AgentMessage(role: .assistant, blocks: [.text("The project is ready."), Self.summaryCall("sum")])
        let second = Self.workOrder("Draft brief", phase: "brief")
        var partial = AgentMessage(role: .assistant, blocks: [.text("Drafting the bri")])
        partial.isIncompleteAPIResponse = true
        let aborted = try #require(AgentTranscriptProjection.lastResult(
            messages: [first, answer, second, partial], isStreaming: false))
        #expect(aborted.message.id == answer.id)
        #expect(aborted.title == "Project set up")

        let retried = AgentMessage(role: .assistant, blocks: [.text("Brief drafted.")])
        let completed = try #require(AgentTranscriptProjection.lastResult(
            messages: [first, answer, second, partial, retried], isStreaming: false))
        #expect(completed.message.id == retried.id)
        #expect(completed.prose?.blocks == [.text("Brief drafted.")])
    }

    @Test("a refused or invalid summary falls back to the work order title and the full message")
    func refusedSummaryFallsBack() throws {
        let request = Self.workOrder("Draft brief", phase: "brief")
        let answer = AgentMessage(role: .assistant, blocks: [.text("Draft ready."), Self.summaryCall("refused")])
        let refusal = AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "refused",
            content: [.text("show_result_summary.facts[0].state: expected one of ok, info")], isError: true)])
        let refused = try #require(AgentTranscriptProjection.lastResult(messages: [request, answer, refusal], isStreaming: false))
        #expect(refused.summary == nil)
        #expect(refused.title == "Draft brief")
        #expect(refused.prose?.blocks == [.text("Draft ready.")])

        let invalid = AgentMessage(role: .assistant, blocks: [Self.summaryCall("bad", json: #"{"title":"x"}"#)])
        let fallback = try #require(AgentTranscriptProjection.lastResult(messages: [invalid], isStreaming: false))
        #expect(fallback.summary == nil)
        #expect(fallback.title == "Agent message")
        #expect(fallback.prose == nil)
    }

    @Test("a summary without prose has no Full message")
    func summaryOnly() throws {
        let answer = AgentMessage(role: .assistant, blocks: [Self.summaryCall("only")])
        let result = try #require(AgentTranscriptProjection.lastResult(messages: [answer], isStreaming: false))
        #expect(result.summary?.title == "Project set up")
        #expect(result.prose == nil)
        #expect(AgentTranscriptProjection.lastResult(messages: [], isStreaming: false) == nil)
    }

    @Test("a result summary is persistent output, never an activity step")
    func summaryIsNotActivity() {
        let request = AgentMessage(role: .user, blocks: [.text("Set up the project")])
        let work = AgentMessage(role: .assistant, blocks: [
            .toolUse(id: "state", name: "get_project_state", inputJSON: "{}"), Self.summaryCall("sum"),
        ])
        let items = AgentTranscriptProjection.turns(messages: [request, work], isStreaming: false).flatMap(\.items)
        let steps = items.compactMap { item -> [String]? in
            guard case .activity(let activity) = item else { return nil }
            return activity.steps.map(\.id)
        }.flatMap { $0 }
        #expect(steps == ["state"])
        let results = items.compactMap { item -> AgentMessage? in
            guard case .assistantResult(let message) = item else { return nil }
            return message
        }
        #expect(results.first?.blocks == [Self.summaryCall("sum")])
        let tasks = AgentTranscriptProjection.taskItems(messages: [work], isStreaming: false)
        guard case .assistantResult(let visible)? = tasks.first else {
            Issue.record("The summary call must stay visible in the task list")
            return
        }
        #expect(visible.blocks == [Self.summaryCall("sum")])
    }
}
