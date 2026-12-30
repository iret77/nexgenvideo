import SwiftUI

extension AgentResultSummary.Fact {
    /// A fact the host itself lists, without a state of its own.
    static func plain(_ label: String, _ value: String) -> Self {
        Self(kind: .note, label: label, value: value, state: .info, note: nil)
    }
}

extension DiagnosticsProjection.Problem {
    var glyph: AgentResultGlyph {
        if resolved { return AgentResultSummary.Outcome.done.glyph }
        if unclear {
            return AgentResultGlyph(symbol: "minus", color: AppTheme.Text.mutedColor, label: String(localized: "Outcome not recorded"))
        }
        return AgentResultGlyph(symbol: "exclamationmark.triangle.fill", color: AppTheme.Status.errorColor, label: String(localized: "Open"))
    }

    var facts: [AgentResultSummary.Fact] {
        let state = resolved ? String(localized: "Succeeded on retry") : unclear ? String(localized: "Outcome not recorded") : String(localized: "Open")
        var facts = [AgentResultSummary.Fact.plain(String(localized: "State"), state)]
        if !detail.isEmpty { facts.append(.plain(String(localized: "Reason"), detail)) }
        if let retryEvidence { facts.append(.plain(String(localized: "Retry"), retryEvidence)) }
        return facts
    }
}

extension DiagnosticsProjection {
    /// The song-analysis steps without a full result, with the recorded reason.
    static func analysisFacts(_ stages: [AnalysisSurfaceData.StageDiagnostic]) -> [AgentResultSummary.Fact] {
        stages.map { stage in
            let status = switch stage.status {
            case "failed": String(localized: "Failed")
            case "unavailable": String(localized: "Not available")
            default: String(localized: "Partial")
            }
            return .plain(stage.displayName, stage.detail.isEmpty ? status : "\(status): \(stage.detail)")
        }
    }

    /// One entry per result, its open points before its passed checks.
    func results(in messages: [AgentMessage]) -> [Result] {
        let notes = Dictionary(notes.map { ($0.id, $0.summary) }) { first, _ in first }
        let checks = Dictionary(checks.map { ($0.id, $0.summary) }) { first, _ in first }
        var seen: Set<String> = []
        return messages.flatMap(\.blocks).compactMap { block in
            guard case .toolUse(let id, _, _) = block, let summary = notes[id] ?? checks[id], seen.insert(id).inserted else { return nil }
            return Result(id: id, summary: .init(title: summary.title, outcome: summary.outcome,
                facts: (notes[id]?.facts ?? []) + (checks[id]?.facts ?? [])))
        }
    }
}

/// One row of the technical log.
struct AgentLogEntry: Identifiable {
    enum Content {
        case message(AgentMessage)
        case call(name: String, inputJSON: String, result: ToolRunResult?)
        case facts([AgentResultSummary.Fact])
    }

    let id: String
    let probe: String
    let titleProbe: String
    let title: String
    /// nil while the call runs.
    let glyph: AgentResultGlyph?
    let content: Content
}

/// The technical log as rows in plain words; raw names and identifiers appear only in the opened facts.
@MainActor
enum AgentDiagnosticsLog {
    static func entries(
        messages: [AgentMessage],
        toolResults: [String: ToolRunResult],
        problems: [DiagnosticsProjection.Problem],
        results: AgentResultStates,
        isStreaming: Bool
    ) -> [AgentLogEntry] {
        let problemGlyphs = Dictionary(problems.map { ($0.id, $0.glyph) }) { first, _ in first }
        let runningMessageID = isStreaming ? messages.last { $0.role == .assistant }?.id : nil
        var entries: [AgentLogEntry] = []
        for message in messages {
            if message.role == .user {
                if let entry = userEntry(message) { entries.append(entry) }
            } else {
                entries += assistantEntries(message, toolResults: toolResults, problemGlyphs: problemGlyphs,
                    results: results, isRunning: message.id == runningMessageID)
            }
            let records = message.hostStateRecords + [message.userPresentation?.hostStateRecord].compactMap { $0 }
            entries += records.enumerated().map { index, record in
                stateEntry(record, id: "\(message.id.uuidString).state.\(index)", problemGlyphs: problemGlyphs)
            }
        }
        return entries
    }

    private static func assistantEntries(
        _ message: AgentMessage,
        toolResults: [String: ToolRunResult],
        problemGlyphs: [String: AgentResultGlyph],
        results: AgentResultStates,
        isRunning: Bool
    ) -> [AgentLogEntry] {
        var entries: [AgentLogEntry] = []
        var shown = message
        shown.blocks = message.blocks.filter { block in
            switch block {
            case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .toolUse(_, let name, let input): isRenderedReport(name: name, inputJSON: input)
            default: false
            }
        }
        if !shown.blocks.isEmpty {
            let result = AgentLastResult(message: shown, summary: nil, title: String(localized: "Agent message"),
                prose: shown, titleIsGeneric: true)
            entries.append(messageEntry(id: message.id.uuidString, title: result.headline, content: .message(shown)))
        }
        for (index, block) in message.blocks.enumerated() {
            switch block {
            case .thinking(let thinking):
                guard let summary = thinking.summary else { continue }
                entries.append(messageEntry(id: "\(message.id.uuidString).thinking.\(index)", title: String(localized: "Thinking"),
                    content: .facts([fact(String(localized: "Summary"), summary)])))
            case .toolUse(let id, let name, let input) where !isRenderedReport(name: name, inputJSON: input):
                let summary = AgentTranscriptProjection.isResultSummary(name) ? AgentResultSummary.parse(inputJSON: input) : nil
                let glyph: AgentResultGlyph?
                if let result = toolResults[id] {
                    if result.isError {
                        glyph = problemGlyphs[id] ?? AgentResultState.notFinished
                    } else {
                        glyph = summary.map { results.glyph(callID: id, outcome: $0.outcome) } ?? AgentResultSummary.Outcome.done.glyph
                    }
                } else {
                    glyph = isRunning ? nil : AgentResultState.notFinished
                }
                entries.append(AgentLogEntry(id: id, probe: "agent.activity.details.\(id)",
                    titleProbe: "agent.toolrow." + ToolRunPresentation.baseName(for: name),
                    title: summary?.title ?? ToolRunPresentation.label(for: name, inputJSON: input), glyph: glyph,
                    content: .call(name: name, inputJSON: input, result: toolResults[id])))
            default: continue
            }
        }
        return entries
    }

    private static func isRenderedReport(name: String, inputJSON: String) -> Bool {
        ToolRunPresentation.baseName(for: name) == ToolName.showBlocks.rawValue && AgentMessageView.parsedBlocks(inputJSON) != nil
    }

    private static func userEntry(_ message: AgentMessage) -> AgentLogEntry? {
        guard let presentation = message.userPresentation else {
            let text = message.blocks.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
            guard !message.hidden, !text.isEmpty else { return nil }
            return messageEntry(id: message.id.uuidString, title: firstLine(text), content: .facts([fact(String(localized: "You wrote"), text)]))
        }
        var facts: [AgentResultSummary.Fact] = []
        if let record = presentation.workflowRecord {
            facts.append(fact(DecisionText.visible(record.title), record.outcome.label))
            if let phase = record.phase { facts.append(fact(String(localized: "Phase"), PhaseDisplay.label(phase))) }
            if let detail = record.detail, !detail.isEmpty { facts.append(fact(String(localized: "Details"), detail)) }
            if !record.attachmentNames.isEmpty { facts.append(fact(String(localized: "Files"), DecisionText.files(record.attachmentNames))) }
        }
        if let record = presentation.choiceRecord {
            facts += record.selections.map { selection in
                let values = selection.values.isEmpty ? [selection.userText].compactMap { $0 } : selection.visibleValues
                return fact(selection.visibleLabel, values.joined(separator: ", "))
            }
            if !record.attachmentNames.isEmpty { facts.append(fact(String(localized: "Files"), DecisionText.files(record.attachmentNames))) }
        }
        if let text = presentation.typedText, !text.isEmpty { facts.append(fact(String(localized: "You wrote"), text)) }
        if let notice = presentation.notice, !notice.isEmpty { facts.append(fact(String(localized: "Notice"), notice)) }
        guard let first = facts.first else { return nil }
        let title = presentation.choiceRecord?.dialogTitle.map(DecisionText.visible)
            ?? (first.value.isEmpty ? first.label : "\(first.label): \(firstLine(first.value))")
        return messageEntry(id: message.id.uuidString, title: title, content: .facts(facts))
    }

    private static func stateEntry(_ record: AgentHostStateRecord, id: String,
                                   problemGlyphs: [String: AgentResultGlyph]) -> AgentLogEntry {
        let glyph: AgentResultGlyph = switch record.state {
        case .writeBlocked, .writeRejected, .writeOutcomeUnavailable, .persistedPhaseRecordFailed, .approvalFailed:
            problemGlyphs[record.toolUseID ?? record.id.uuidString] ?? AgentResultState.notFinished
        case .persisted, .checked, .approved: AgentResultSummary.Outcome.done.glyph
        case .draft, .declined, .rewound: messageGlyph
        }
        let values: [(String, String?)] = [
            (String(localized: "Note"), record.note), (String(localized: "Tool"), record.toolName),
            (String(localized: "Artifact"), record.artifactPath), (String(localized: "Previous fingerprint"), record.previousSHA256),
            (String(localized: "Current fingerprint"), record.currentSHA256),
        ]
        let facts = values.compactMap { label, value in value.flatMap { $0.isEmpty ? nil : fact(label, $0) } }
        return AgentLogEntry(id: id, probe: "agent.log.state.\(id)", titleProbe: "agent.log.title",
            title: record.title, glyph: glyph, content: .facts(facts))
    }

    private static func messageEntry(id: String, title: String, content: AgentLogEntry.Content) -> AgentLogEntry {
        AgentLogEntry(id: id, probe: "agent.log.message.\(id)", titleProbe: "agent.log.title", title: title,
            glyph: messageGlyph, content: content)
    }

    private static var messageGlyph: AgentResultGlyph {
        AgentResultState.glyph(outcome: nil, isNewest: false, decisionOpen: false, workRunning: false)
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    }

    static func fact(_ label: String, _ value: String) -> AgentResultSummary.Fact { .plain(label, value) }
}

/// A row of the activity panel whose content is a list of facts.
struct AgentFactsRow: View {
    let probe: String
    let titleProbe: String
    let title: String
    let glyph: AgentResultGlyph
    let facts: [AgentResultSummary.Fact]
    @State private var expanded: Bool
    @State private var width: CGFloat?

    init(probe: String, titleProbe: String, title: String, glyph: AgentResultGlyph, facts: [AgentResultSummary.Fact],
         startsExpanded: Bool = false) {
        self.probe = probe
        self.titleProbe = titleProbe
        self.title = title
        self.glyph = glyph
        self.facts = facts
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        AgentActivityRow(probe: probe, titleProbe: titleProbe, title: title, glyph: glyph,
            accessibilityTitle: title, isExpanded: $expanded) {
            AgentResultFactList(facts: facts, width: width, probePrefix: "\(probe).fact")
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}

/// Built when the log opens, so a closed log costs nothing.
struct AgentDiagnosticsLogView: View {
    let transcript: AgentTranscriptState
    let problems: [DiagnosticsProjection.Problem]
    let results: AgentResultStates

    var body: some View {
        let entries = AgentDiagnosticsLog.entries(messages: transcript.messages, toolResults: transcript.toolResults,
            problems: problems, results: results, isStreaming: transcript.isStreaming)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(entries) { entry in
                AgentLogRow(entry: entry, toolResults: transcript.toolResults)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentLogRow: View {
    let entry: AgentLogEntry
    let toolResults: [String: ToolRunResult]
    @State private var expanded = false

    var body: some View {
        AgentActivityRow(probe: entry.probe, titleProbe: entry.titleProbe, title: entry.title, glyph: entry.glyph,
            accessibilityTitle: entry.title, isExpanded: $expanded) {
            AgentLogContent(content: entry.content, toolResults: toolResults)
        }
    }
}

private struct AgentLogContent: View {
    let content: AgentLogEntry.Content
    let toolResults: [String: ToolRunResult]
    @State private var width: CGFloat?

    var body: some View {
        Group {
            switch content {
            case .message(let message):
                AgentMessageView(message: message, toolResults: toolResults)
            case .facts(let facts):
                AgentResultFactList(facts: facts, width: width, probePrefix: "agent.log.fact")
            case .call(let name, let inputJSON, let result):
                callFacts(name: name, inputJSON: inputJSON, result: result)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder private func callFacts(name: String, inputJSON: String, result: ToolRunResult?) -> some View {
        let text = (result?.content ?? []).compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(separator: "\n")
        let images = (result?.content ?? []).compactMap { block -> String? in
            if case .image(let base64, _) = block { return base64 }
            return nil
        }
        let outcome = result?.isError == true ? String(localized: "Error") : String(localized: "Result")
        let call = [AgentDiagnosticsLog.fact(String(localized: "Tool"), name),
            AgentDiagnosticsLog.fact(String(localized: "Input"), AgentMessageView.prettyInput(inputJSON))]
        let answer = text.isEmpty ? [] : [AgentDiagnosticsLog.fact(outcome, text)]
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            AgentResultFactList(facts: call + answer, width: width, probePrefix: "agent.log.fact")
                .reviewAcceptanceProbe("agent.tool.detail." + ToolRunPresentation.baseName(for: name),
                    text: (result?.isError == true ? "error|" : "result|") + text)
            ForEach(Array(images.enumerated()), id: \.offset) { _, base64 in
                ToolResultImageView(base64: base64)
            }
        }
    }
}
