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

    private static func approvalTurn(note: String?, request: String, record: AgentHostStateRecord.State?) -> [AgentMessage] {
        let result = #"{"status":"approval_pending","request_id":"\#(request)","phase":"production_design","new_request":true}"#
        var turn = [
            AgentMessage(role: .user, blocks: [.text("Continue the current phase.")], hidden: true,
                userPresentation: .init(choiceRecord: .init(selections: [.init(label: "Task", values: ["Continue"])],
                    attachmentNames: [], confirmed: true), typedText: note)),
            AgentMessage(role: .assistant, blocks: [.text("The look is warm.")]),
            AgentMessage(role: .assistant, blocks: [summaryCall("sum",
                json: summaryJSON.replacingOccurrences(of: #""outcome":"done""#, with: #""outcome":"needs_review""#))]),
            AgentMessage(role: .assistant, blocks: [.toolUse(id: "gate", name: "mcp__nexgen__approve_gate",
                inputJSON: #"{"phase":"production_design"}"#)]),
            AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "gate", content: [.text(result)], isError: false)]),
            AgentMessage(role: .assistant, blocks: [.text("The approval for Production Design is waiting for you.")]),
        ]
        if let record {
            turn.append(AgentMessage(role: .assistant, blocks: [], hostStateRecords: [
                AgentHostStateRecord(state: record, phase: "production_design", toolName: "approve_gate", action: .none,
                    artifactPath: nil, byteComparison: nil, previousSHA256: nil, currentSHA256: nil),
            ]))
        }
        return turn
    }

    private static func texts(_ items: [AgentTranscriptItem]) -> [String] {
        items.flatMap { item -> [String] in
            guard case .assistantResult(let message) = item else { return [] }
            return message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }
        }
    }

    @Test("a line about an approval disappears once that approval is decided")
    func decidedApprovalLineIsDropped() throws {
        let waiting = "The approval for Production Design is waiting for you."
        let open = Self.approvalTurn(note: nil, request: "one", record: nil)
        let pending = AgentTranscriptProjection.finishedResults(messages: open, isStreaming: false, openApprovalID: "one")
        #expect(pending.first?.prose?.blocks.contains(.text(waiting)) == true)
        #expect(pending.first?.summary?.outcome == .needsReview)

        let approved = Self.approvalTurn(note: nil, request: "one", record: .approved)
        for current in [nil, "two"] as [String?] {
            let results = AgentTranscriptProjection.finishedResults(messages: approved, isStreaming: false, openApprovalID: current)
            #expect(results.count == 1)
            #expect(results.first?.summary?.title == "Project set up")
            #expect(results.first?.summary?.outcome == .done)
            #expect(results.first?.prose == nil)
            #expect(Self.texts(AgentTranscriptProjection.taskItems(messages: approved, isStreaming: false,
                openApprovalID: current)).isEmpty)
        }
        let declined = Self.approvalTurn(note: nil, request: "one", record: .declined)
        let later = try #require(AgentTranscriptProjection.lastResult(messages: declined, isStreaming: false, openApprovalID: nil))
        #expect(later.prose == nil)
        #expect(later.summary?.outcome == .needsReview)
    }

    @Test("an answer to the user's own words outlives the approval that followed it")
    func answerBeforeApprovalIsKept() {
        let approved = Self.approvalTurn(note: "Is the look warm? Then finish the step.", request: "one", record: .approved)
        #expect(Self.texts(AgentTranscriptProjection.taskItems(messages: approved, isStreaming: false,
            openApprovalID: nil)) == ["The look is warm."])
    }

    @Test("an answer written beside the approval request stays visible, open or decided")
    func answerBesideApprovalIsKept() throws {
        let pending = #"{"status":"approval_pending","request_id":"one","phase":"production_design","new_request":true}"#
        let question = AgentMessage(role: .user, blocks: [.text("Is the look warm?")])
        let answer = AgentMessage(role: .assistant, blocks: [.text("The look is warm."),
            .toolUse(id: "gate", name: "mcp__nexgen__approve_gate", inputJSON: #"{"phase":"production_design"}"#)])
        let request = AgentMessage(role: .user, blocks: [.toolResult(toolUseId: "gate", content: [.text(pending)], isError: false)])
        for open in ["one", nil] as [String?] {
            let shown = try #require(AgentTranscriptProjection.lastResult(messages: [question, answer, request],
                isStreaming: false, openApprovalID: open))
            #expect(shown.prose?.blocks == [.text("The look is warm.")])
        }
        let shownBeside = AgentMessage(role: .assistant, blocks: [.text("The look is warm."),
            .toolUse(id: "show", name: "mcp__nexgen__show_artifact", inputJSON: #"{"path":"brief.yaml"}"#),
            .toolUse(id: "gate", name: "mcp__nexgen__approve_gate", inputJSON: #"{"phase":"production_design"}"#)])
        let withTool = try #require(AgentTranscriptProjection.lastResult(messages: [question, shownBeside, request],
            isStreaming: false, openApprovalID: "one"))
        #expect(withTool.prose?.blocks == [.text("The look is warm.")])
        let order = Self.workOrder("Continue", phase: "production_design")
        #expect(AgentTranscriptProjection.lastResult(messages: [order, answer, request], isStreaming: false,
            openApprovalID: "one") == nil)
    }

    @Test("a message without a title of its own is listed by its first line")
    func headlineOfPlainMessage() throws {
        let answer = AgentMessage(role: .assistant, blocks: [.text("## Ending\nThe quiet ending fits the last chorus.")])
        let plain = try #require(AgentTranscriptProjection.lastResult(messages: [answer], isStreaming: false))
        #expect(plain.title == "Agent message")
        #expect(plain.headline == "Ending")
        let ordered = try #require(AgentTranscriptProjection.lastResult(
            messages: [Self.workOrder("Draft brief", phase: "brief"), answer], isStreaming: false))
        #expect(ordered.headline == "Draft brief")
    }
}
