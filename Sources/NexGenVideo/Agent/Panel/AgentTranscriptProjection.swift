import Foundation
import SwiftUI

struct AgentActivity: Identifiable {
    struct Step: Identifiable {
        let id: String
        let name: String
        let inputJSON: String
        var thinkingSummaries: [String] = []
    }

    let id: UUID
    let statuses: [String]
    let steps: [Step]
    let isRunning: Bool
    var trailingThinkingSummaries: [String] = []

    var currentStatus: String? { statuses.last }
    var operationLabel: String {
        steps.last.map { ToolRunPresentation.label(for: $0.name, inputJSON: $0.inputJSON) } ?? "Thinking"
    }
}

struct AgentTurnActivity: Equatable {
    let title: String
    let phase: String?
    var mediaOrganizationScope: MediaOrganizationScope? = nil
    var mediaOrganizationFinished = false
    var captionRevisionScope: CaptionRevisionScope? = nil
    var captionRevisionFinished = false

    static func workOrder(_ presentation: AgentUserPresentation?) -> Self? {
        guard let selections = presentation?.choiceRecord?.selections,
              let title = selections.first(where: { $0.label == "Task" })?.values.first else { return nil }
        return .init(title: title, phase: selections.first(where: { $0.label == "Phase" })?.values.first)
    }
}

struct AgentTaskActivityPresentation: Equatable {
    let title: String
    let expectedResult: String?

    /// The headline of a running turn: the task as the user knows it. A task that only names its phase
    /// reads as the work on that phase's document instead.
    static func runningTitle(task: AgentTurnActivity?, hasDocument: (String) -> Bool) -> String {
        guard let task, let phase = task.phase, namesOnlyPhase(task.title, phase: phase) else { return Self(task: task).title }
        return PhaseWorkActivity(phase: phase, source: .agent, step: nil, startedAt: nil, canStop: true)
            .title(hasResult: hasDocument(phase))
    }

    private static func namesOnlyPhase(_ task: String, phase: String) -> Bool {
        if task == String(localized: "Continue production") { return true }
        let words = task.split(separator: " ", maxSplits: 1)
        return words.count == 2 && words[1].localizedCaseInsensitiveCompare(PhaseDisplay.label(phase)) == .orderedSame
    }

    init(task: AgentTurnActivity?) {
        let phaseLabel = task?.phase.map(PhaseDisplay.label)
        title = Self.title(task?.title ?? String(localized: "Project task"), phase: phaseLabel)
        expectedResult = phaseLabel.map { String(localized: "Prepare \($0) for review") }
    }

    init(messages: [AgentMessage], phase: String?) {
        let taskRecord = messages.reversed().compactMap { $0.userPresentation?.choiceRecord }
            .first { $0.selections.contains { $0.label == "Task" } }
        let task = taskRecord?.selections.first { $0.label == "Task" }?.values.first
        let taskPhase = taskRecord?.selections.first { $0.label == "Phase" }?.values.first
        let phaseLabel = (taskRecord == nil ? phase : taskPhase).map(PhaseDisplay.label)
        title = Self.title(task ?? (phaseLabel == nil ? String(localized: "Project task") : String(localized: "Continue production")),
            phase: phaseLabel)
        expectedResult = phaseLabel.map { String(localized: "Prepare \($0) for review") }
    }

    private static func title(_ task: String, phase: String?) -> String {
        // A task that already names its phase ("Draft brief") needs no "· Brief" suffix.
        guard let phase, !task.localizedCaseInsensitiveContains(phase) else { return task }
        return "\(task) · \(phase)"
    }
}

struct AgentUserIntent: Identifiable {
    let id: UUID
    let text: String
}

struct AgentTranscriptReceipt: Identifiable {
    enum Content {
        case choice(AgentChoiceRecord)
        case workflow(AgentWorkflowRecord)
    }

    let id: UUID
    let content: Content
}

struct AgentReceiptGroup: Identifiable {
    let id: UUID
    let phase: String?
    var receipts: [AgentTranscriptReceipt]
}

struct AgentNoticeReceipt: Identifiable {
    let id: UUID
    let text: String
}

struct AgentHostState: Identifiable {
    enum Disposition: Equatable {
        case current
        case superseded
        case resetByRevision
    }

    let record: AgentHostStateRecord
    var disposition: Disposition = .current
    var id: UUID { record.id }
}

enum AgentTranscriptItem: Identifiable {
    case userIntent(AgentUserIntent)
    case assistantResult(AgentMessage)
    case activity(AgentActivity)
    case hostState(AgentHostState)
    case receipts(AgentReceiptGroup)
    case notice(AgentNoticeReceipt)

    var id: String {
        switch self {
        case .userIntent(let intent): "intent-\(intent.id.uuidString)"
        case .assistantResult(let message): "result-\(message.id.uuidString)"
        case .activity(let activity): "activity-\(activity.id.uuidString)"
        case .hostState(let state): "host-state-\(state.id.uuidString)"
        case .receipts(let group): "receipts-\(group.id.uuidString)"
        case .notice(let notice): "notice-\(notice.id.uuidString)"
        }
    }
}

struct AgentTranscriptTurn: Identifiable {
    let id: UUID
    let items: [AgentTranscriptItem]
}

struct AgentLastResult {
    let message: AgentMessage
    let summary: AgentResultSummary?
    let title: String
    let prose: AgentMessage?
    var titleIsGeneric = false
    /// Whether the decision this turn asked for is still open; nil when it asked for none.
    var ownApprovalIsOpen: Bool? = nil

    /// One line for a collapsed row: the title, or the message's first line when the result has no title of its own.
    var headline: String {
        guard titleIsGeneric, let prose else { return title }
        return Self.firstLine(of: prose) ?? title
    }

    static func firstLine(of message: AgentMessage) -> String? {
        let marks = CharacterSet(charactersIn: "#*->").union(.whitespaces)
        for case .text(let text) in message.blocks {
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: marks)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}

enum AgentTranscriptProjection {
    static func taskItems(messages: [AgentMessage], isStreaming: Bool,
                          openApprovalID: String? = nil) -> [AgentTranscriptItem] {
        let streamingID = isStreaming ? messages.last(where: { $0.role == .assistant })?.id : nil
        let current = splitIntoTurns(messages).flatMap { withoutDecidedApprovalLines($0, openApprovalID: openApprovalID) }
        return current.flatMap { message -> [AgentTranscriptItem] in
            if message.role == .assistant, !message.hidden {
                var visible = message
                visible.blocks = message.blocks.filter { block in
                    if case .text(let text) = block {
                        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    return !message.isIncompleteAPIResponse && isPersistentTool(block)
                }
                var items: [AgentTranscriptItem] = visible.blocks.isEmpty ? [] : [.assistantResult(visible)]
                if message.isIncompleteAPIResponse, message.id != streamingID {
                    items.append(.notice(.init(id: message.id, text: interruptionNotice(message))))
                }
                return items
            }
            if let notice = message.userPresentation?.notice?.trimmingCharacters(in: .whitespacesAndNewlines),
               !notice.isEmpty {
                return [.notice(.init(id: message.id, text: notice))]
            }
            return []
        }
    }

    private static func interruptionNotice(_ message: AgentMessage) -> String {
        message.blocks.isEmpty
            ? String(localized: "Stopped before the agent answered. Send a new request to continue.")
            : String(localized: "Response interrupted. This partial answer is not included in the agent’s context. Send a new request to continue.")
    }

    static func turns(messages: [AgentMessage], isStreaming: Bool) -> [AgentTranscriptTurn] {
        HangDiagnosticSelfTest.injectReplayControl(messages)
        let diagnosticID = HangDiagnosticRecorder.shared.record(.projection, values: [Double(messages.count)])
        defer { HangDiagnosticRecorder.shared.record(.projection, correlation: diagnosticID, end: true) }
        let messageTurns = splitIntoTurns(messages)
        let turns = messageTurns.enumerated().compactMap { index, messages in
            project(messages, isRunning: isStreaming && index == messageTurns.count - 1)
        }
        return markingHistoricalHostStates(turns)
    }

    /// Older host states stay visible as history but never read as the current call to action.
    private static func markingHistoricalHostStates(
        _ turns: [AgentTranscriptTurn]
    ) -> [AgentTranscriptTurn] {
        var dispositions: [UUID: AgentHostState.Disposition] = [:]
        var live: [AgentHostState] = []
        for turn in turns {
            for case .hostState(let state) in turn.items {
                if state.record.state == .rewound {
                    let reset = Set(state.record.resetPhases ?? [state.record.phase])
                    live.removeAll { earlier in
                        guard reset.contains(earlier.record.phase) else { return false }
                        dispositions[earlier.id] = .resetByRevision
                        return true
                    }
                }
                live.removeAll { earlier in
                    guard earlier.record.phase == state.record.phase,
                          replaces(state.record.state, earlier: earlier.record.state) else {
                        return false
                    }
                    dispositions[earlier.id] = .superseded
                    return true
                }
                live.append(state)
            }
        }
        guard !dispositions.isEmpty else { return turns }
        return turns.map { turn in
            AgentTranscriptTurn(id: turn.id, items: turn.items.map { item in
                guard case .hostState(var state) = item,
                      let disposition = dispositions[state.id] else { return item }
                state.disposition = disposition
                return .hostState(state)
            })
        }
    }

    private static func splitIntoTurns(_ messages: [AgentMessage]) -> [[AgentMessage]] {
        var turns: [[AgentMessage]] = []
        var current: [AgentMessage] = []

        for message in messages {
            if beginsTurn(message), !current.isEmpty {
                turns.append(current)
                current = []
            }
            current.append(message)
        }
        if !current.isEmpty { turns.append(current) }
        return turns
    }

    private static func project(
        _ messages: [AgentMessage],
        isRunning: Bool
    ) -> AgentTranscriptTurn? {
        guard let first = messages.first else { return nil }
        let activity = makeActivity(messages, isRunning: isRunning)
        var intents: [AgentTranscriptItem] = []
        var resultMessage: AgentMessage?
        var hostStates: [AgentHostState] = []
        var receipts: [AgentTranscriptItem] = []
        var notices: [AgentTranscriptItem] = []
        let streamingMessageID = isRunning ? messages.last(where: { $0.role == .assistant })?.id : nil
        let answerApprovals = answeredApprovalCalls(in: messages)

        for message in messages {
            for hostState in message.hostStateRecords {
                appendHostState(.init(record: hostState), to: &hostStates)
            }
            switch message.role {
            case .user:
                if !message.hidden, let text = authoredText(message) {
                    intents.append(.userIntent(.init(id: message.id, text: text)))
                }
                if let presentation = message.userPresentation {
                    if let hostState = presentation.hostStateRecord {
                        appendHostState(
                            .init(record: hostState),
                            to: &hostStates
                        )
                    }
                    if let workflow = presentation.workflowRecord {
                        appendReceipt(
                            .init(id: message.id, content: .workflow(workflow)),
                            phase: workflow.phase,
                            to: &receipts
                        )
                    }
                    if let choice = presentation.choiceRecord {
                        appendReceipt(
                            .init(id: message.id, content: .choice(choice)),
                            phase: nil,
                            to: &receipts
                        )
                    }
                    if let notice = presentation.notice?.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ), !notice.isEmpty {
                        notices.append(.notice(.init(id: message.id, text: notice)))
                    }
                }
            case .assistant:
                if message.isIncompleteAPIResponse, message.id != streamingMessageID {
                    notices.append(.notice(.init(
                        id: message.id,
                        text: interruptionNotice(message)
                    )))
                }
                let hasActivityTool = message.blocks.contains(where: isActivityTool)
                let answersBesideApproval = message.blocks.contains { isCall($0, in: answerApprovals) }
                let persistentBlocks = message.blocks.filter { block in
                    if message.isIncompleteAPIResponse {
                        if case .text = block { return true }
                        return false
                    }
                    switch block {
                    case .thinking, .serverTool: return false
                    case .text where answersBesideApproval: return true
                    default: break
                    }
                    guard hasActivityTool else { return true }
                    return isPersistentTool(block)
                }
                if !persistentBlocks.isEmpty {
                    if resultMessage == nil {
                        var persistent = message
                        persistent.blocks = persistentBlocks
                        resultMessage = persistent
                    } else {
                        resultMessage?.blocks.append(contentsOf: persistentBlocks)
                    }
                }
            }
        }

        let activityItems = activity.map { [AgentTranscriptItem.activity($0)] } ?? []
        let results = resultMessage.map { [AgentTranscriptItem.assistantResult($0)] } ?? []
        let stateItems = hostStates.map(AgentTranscriptItem.hostState)
        let output = intents + stateItems + results + activityItems + receipts + notices
        guard !output.isEmpty else { return nil }
        return AgentTranscriptTurn(id: first.id, items: output)
    }

    private static func appendHostState(
        _ state: AgentHostState,
        to output: inout [AgentHostState]
    ) {
        if let exact = output.firstIndex(where: { $0.id == state.id }) {
            output[exact] = state
            return
        }
        if state.record.state != .rewound {
            output.removeAll {
                $0.record.phase == state.record.phase
                    && replaces(state.record.state, earlier: $0.record.state)
            }
        }
        output.append(state)
    }

    static func replaces(
        _ later: AgentHostStateRecord.State,
        earlier: AgentHostStateRecord.State
    ) -> Bool {
        switch later {
        case .approved, .checked, .persisted, .persistedPhaseRecordFailed, .rewound:
            true
        case .writeOutcomeUnavailable:
            earlier != .persistedPhaseRecordFailed
        case .draft, .writeBlocked, .writeRejected, .declined:
            !isCleanDurable(earlier) && !isRepairRequired(earlier)
        case .approvalFailed:
            !isRepairRequired(earlier)
        }
    }

    private static func isCleanDurable(_ state: AgentHostStateRecord.State) -> Bool {
        switch state {
        case .persisted, .checked, .approved: true
        default: false
        }
    }

    private static func isRepairRequired(_ state: AgentHostStateRecord.State) -> Bool {
        switch state {
        case .persistedPhaseRecordFailed, .writeOutcomeUnavailable: true
        default: false
        }
    }

    private static func appendReceipt(
        _ receipt: AgentTranscriptReceipt,
        phase: String?,
        to output: inout [AgentTranscriptItem]
    ) {
        if case .receipts(var group)? = output.last, group.phase == phase {
            group.receipts.append(receipt)
            output[output.count - 1] = .receipts(group)
        } else {
            output.append(.receipts(.init(
                id: receipt.id,
                phase: phase,
                receipts: [receipt]
            )))
        }
    }

    private static func makeActivity(_ turn: [AgentMessage], isRunning: Bool) -> AgentActivity? {
        var statuses: [String] = []
        var steps: [AgentActivity.Step] = []
        var thinkingSummaries: [String] = []
        let answerApprovals = answeredApprovalCalls(in: turn)

        for message in turn where message.role == .assistant {
            let hasActivityTool = !message.isIncompleteAPIResponse
                && message.blocks.contains(where: isActivityTool)
                && !message.blocks.contains { isCall($0, in: answerApprovals) }
            for block in message.blocks {
                switch block {
                case .thinking(let block):
                    if let summary = block.summary { thinkingSummaries.append(summary) }
                case .text(let text):
                    guard hasActivityTool else { continue }
                    let status = compactStatus(text)
                    if !status.isEmpty, statuses.last != status { statuses.append(status) }
                case .toolUse(let id, let name, let inputJSON):
                    guard !message.isIncompleteAPIResponse else { continue }
                    guard !isPresentationTool(name) else { continue }
                    steps.append(.init(
                        id: id, name: name, inputJSON: inputJSON,
                        thinkingSummaries: thinkingSummaries
                    ))
                    thinkingSummaries = []
                case .serverTool, .toolResult:
                    break
                }
            }
        }

        guard !steps.isEmpty || !thinkingSummaries.isEmpty else { return nil }
        return AgentActivity(
            id: turn.first?.id ?? UUID(),
            statuses: statuses,
            steps: steps,
            isRunning: isRunning,
            trailingThinkingSummaries: thinkingSummaries
        )
    }

    static func beginsTurn(_ message: AgentMessage) -> Bool {
        guard message.role == .user else { return false }
        if message.hidden {
            return message.blocks.contains {
                guard case .text(let text) = $0 else { return false }
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return authoredText(message) != nil
    }

    static func authoredText(_ message: AgentMessage) -> String? {
        if let typed = message.userPresentation?.typedText?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), !typed.isEmpty {
            return typed
        }
        guard message.userPresentation == nil else { return nil }
        let text = message.blocks.compactMap { block -> String? in
            guard case .text(let value) = block else { return nil }
            return value
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func isActivityTool(_ block: AgentContentBlock) -> Bool {
        guard case .toolUse(_, let name, _) = block else { return false }
        return !isPresentationTool(name)
    }

    private static func isPersistentTool(_ block: AgentContentBlock) -> Bool {
        guard case .toolUse(_, let name, _) = block else { return false }
        return isPresentationTool(name)
    }

    private static func isPresentationTool(_ name: String) -> Bool {
        let base = ToolRunPresentation.baseName(for: name)
        return base == ToolName.showBlocks.rawValue || base == ToolName.showResultSummary.rawValue
    }

    static func isResultSummary(_ name: String) -> Bool {
        ToolRunPresentation.baseName(for: name) == ToolName.showResultSummary.rawValue
    }

    private struct ApprovalRequest {
        let id: String?
        let phase: String?
    }

    /// The approval requests a turn raised, by the tool call that raised them.
    private static func approvalRequests(in turn: [AgentMessage]) -> [String: ApprovalRequest] {
        var requests: [String: ApprovalRequest] = [:]
        for case .toolResult(let toolUseID, let content, false) in turn.flatMap(\.blocks) {
            for case .text(let text) in content where text.contains("approval_pending") {
                guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      object["status"] as? String == "approval_pending" else { continue }
                requests[toolUseID] = ApprovalRequest(id: object["request_id"] as? String, phase: object["phase"] as? String)
            }
        }
        return requests
    }

    /// Prose around an approval request describes a step that is over once the request is decided.
    /// A turn the user started with own words keeps the answer it gave before the request.
    private static func withoutDecidedApprovalLines(_ turn: [AgentMessage], openApprovalID: String?) -> [AgentMessage] {
        let decided = approvalRequests(in: turn).filter { openApprovalID == nil || $0.value.id != openApprovalID }
        guard !decided.isEmpty else { return turn }
        var stale = !turn.contains(where: carriesUserWords)
        return turn.map { message in
            guard message.role == .assistant else { return message }
            var visible = message
            visible.blocks = message.blocks.filter { block in
                switch block {
                case .toolUse(let id, _, _):
                    if decided[id] != nil { stale = true }
                    return true
                case .text: return !stale
                default: return true
                }
            }
            return visible
        }
    }

    /// In a turn the user started with own words, text beside an approval request is the answer, not working text.
    private static func answeredApprovalCalls(in turn: [AgentMessage]) -> Set<String> {
        guard turn.contains(where: carriesUserWords) else { return [] }
        return Set(approvalRequests(in: turn).keys)
    }

    private static func isCall(_ block: AgentContentBlock, in ids: Set<String>) -> Bool {
        guard !ids.isEmpty, case .toolUse(let id, _, _) = block else { return false }
        return ids.contains(id)
    }

    /// Work orders are sent hidden, but the user's own note travels as their typed text.
    private static func carriesUserWords(_ message: AgentMessage) -> Bool {
        message.role == .user && (!message.hidden || message.userPresentation?.typedText != nil)
            && authoredText(message) != nil
    }

    /// Whether the turn asked for a phase approval that the user then gave.
    private static func requestedApprovalWasGiven(in turn: [AgentMessage]) -> Bool {
        let phases = Set(approvalRequests(in: turn).values.compactMap(\.phase))
        return turn.flatMap(\.hostStateRecords).contains { $0.state == .approved && phases.contains($0.phase) }
    }

    static func finishedResults(messages: [AgentMessage], isStreaming: Bool,
                                openApprovalID: String? = nil) -> [AgentLastResult] {
        let turns = splitIntoTurns(messages)
        return turns.enumerated().compactMap { index, turn in
            guard !(isStreaming && index == turns.count - 1) else { return nil }
            var result = lastResult(messages: turn, isStreaming: false, openApprovalID: openApprovalID)
            // An answer begins the next turn, so only the last turn's question can still be open.
            if index == turns.count - 1, result?.ownApprovalIsOpen == nil, asksQuestion(turn) { result?.ownApprovalIsOpen = true }
            return result
        }
    }

    /// Whether the turn put a question to the user that the host accepted.
    private static func asksQuestion(_ turn: [AgentMessage]) -> Bool {
        let questions: [ToolName] = [.showDialog, .proposeModel, .proposeMediaOrganization, .proposeCaptionRevision]
        let blocks = turn.flatMap(\.blocks)
        let answered = Set(blocks.compactMap { block -> String? in
            guard case .toolResult(let id, _, false) = block else { return nil }
            return id
        })
        return blocks.contains { block in
            guard case .toolUse(let id, let name, _) = block else { return false }
            let tool = ToolRunPresentation.baseName(for: name)
            return answered.contains(id) && questions.contains { $0.rawValue == tool }
        }
    }

    /// The newest finished turn's answer; the running turn never reads as its own result.
    /// An interrupted answer is no result either: its notice stands on its own beside the earlier result.
    static func lastResult(messages: [AgentMessage], isStreaming: Bool,
                           openApprovalID: String? = nil) -> AgentLastResult? {
        let turns = splitIntoTurns(messages)
        for index in turns.indices.reversed() where !(isStreaming && index == turns.count - 1) {
            guard turns[index].last(where: { $0.role == .assistant })?.isIncompleteAPIResponse != true else { continue }
            let turn = withoutDecidedApprovalLines(turns[index], openApprovalID: openApprovalID)
                .filter { !($0.role == .assistant && $0.isIncompleteAPIResponse) }
            guard let projected = project(turn, isRunning: false),
                  let message = projected.items.lazy.compactMap({ item -> AgentMessage? in
                      guard case .assistantResult(let message) = item else { return nil }
                      return message
                  }).first else { continue }
            let failedCalls = Set(turn.flatMap(\.blocks).compactMap { block -> String? in
                guard case .toolResult(let id, _, let isError) = block, isError else { return nil }
                return id
            })
            let summary = message.blocks.compactMap { block -> AgentResultSummary? in
                guard case .toolUse(let id, let name, let inputJSON) = block, isResultSummary(name),
                      !failedCalls.contains(id) else { return nil }
                return AgentResultSummary.parse(inputJSON: inputJSON)
            }.last.map { summary in
                summary.outcome == .needsReview && requestedApprovalWasGiven(in: turn)
                    ? AgentResultSummary(title: summary.title, outcome: .done, facts: summary.facts) : summary
            }
            var prose = message
            prose.blocks = message.blocks.filter { block in
                guard case .toolUse(_, let name, _) = block else { return true }
                return !isResultSummary(name)
            }
            let hasProse = prose.blocks.contains { block in
                switch block {
                case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case .toolUse: true
                default: false
                }
            }
            let requests = approvalRequests(in: turn).values
            let workOrder = turn.lazy.compactMap { AgentTurnActivity.workOrder($0.userPresentation) }.first
            return AgentLastResult(
                message: message,
                summary: summary,
                title: summary?.title ?? workOrder?.title ?? String(localized: "Agent message"),
                prose: hasProse ? prose : nil,
                titleIsGeneric: summary == nil && workOrder == nil,
                ownApprovalIsOpen: requests.isEmpty ? nil : requests.contains { $0.id != nil && $0.id == openApprovalID }
            )
        }
        return nil
    }

    private static func compactStatus(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// What the panel shows of one state of the transcript; every part is projected once, on its first use.
@MainActor
final class AgentTranscriptState {
    let messages: [AgentMessage]
    let isStreaming: Bool
    let openApprovalID: String?

    init(messages: [AgentMessage], isStreaming: Bool, openApprovalID: String?) {
        self.messages = messages
        self.isStreaming = isStreaming
        self.openApprovalID = openApprovalID
    }

    private(set) lazy var taskItems = AgentTranscriptProjection.taskItems(
        messages: messages, isStreaming: isStreaming, openApprovalID: openApprovalID)

    private(set) lazy var finishedResults = AgentTranscriptProjection.finishedResults(
        messages: messages, isStreaming: isStreaming, openApprovalID: openApprovalID)

    private(set) lazy var turns = AgentTranscriptProjection.turns(messages: messages, isStreaming: isStreaming)

    private(set) lazy var toolResults: [String: ToolRunResult] = {
        var out: [String: ToolRunResult] = [:]
        for message in messages where message.role == .user {
            for case .toolResult(let id, let content, let isError) in message.blocks {
                out[id] = ToolRunResult(content: content, isError: isError)
            }
        }
        return out
    }()
}

enum AgentTaskResultMarker {
    static func lastEarlierResultID(
        items: [AgentTranscriptItem],
        messages: [AgentMessage],
        currentTurnBaseline: UUID?,
        workIsRunning: Bool
    ) -> String? {
        guard workIsRunning else { return nil }
        var earlier: Set<UUID>?
        if let currentTurnBaseline {
            guard let index = messages.firstIndex(where: { $0.id == currentTurnBaseline }) else { return nil }
            earlier = Set(messages[...index].map(\.id))
        }
        return items.last(where: { item in
            guard case .assistantResult(let message) = item else { return false }
            return earlier?.contains(message.id) ?? true
        })?.id
    }
}

enum AgentTranscriptScrollPolicy {
    static let endID = "transcript-end"

    static func pinState(
        for phase: ScrollPhase,
        suppressProgrammaticUpdate: Bool,
        contentHeight: CGFloat,
        contentOffsetY: CGFloat,
        containerHeight: CGFloat,
        threshold: CGFloat
    ) -> Bool? {
        if suppressProgrammaticUpdate && (phase == .animating || phase == .idle) {
            return nil
        }
        guard phase == .interacting || phase == .decelerating || phase == .idle else {
            return nil
        }
        return isAwayFromBottom(
            contentHeight: contentHeight,
            contentOffsetY: contentOffsetY,
            containerHeight: containerHeight,
            threshold: threshold
        )
    }

    static func isAwayFromBottom(
        contentHeight: CGFloat,
        contentOffsetY: CGFloat,
        containerHeight: CGFloat,
        threshold: CGFloat
    ) -> Bool {
        contentHeight - contentOffsetY - containerHeight > threshold
    }
}
