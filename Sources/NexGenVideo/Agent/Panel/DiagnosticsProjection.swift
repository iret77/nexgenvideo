import Foundation

struct DiagnosticsProjection {
    struct Problem: Identifiable {
        let id: String
        let title: String
        let detail: String
        let retryEvidence: String?
        let order: Int
        /// The session does not show whether the failed call was made good; it counts as neither open nor resolved.
        var unclear = false
        var resolved: Bool { retryEvidence != nil }
        var isOpen: Bool { !resolved && !unclear }
    }
    struct Result: Identifiable {
        let id: String
        let summary: AgentResultSummary
    }
    let problems: [Problem]
    let notes: [Result]
    let checks: [Result]

    /// `batches` are the paused and blocked generation batches; they lead the list.
    init(messages: [AgentMessage], batches: [Problem] = []) {
        struct Call {
            let id: String
            let name: String
            let input: String
            let index: Int
            var failed: Bool?
            var detail = ""
            var resultOrder: Int? = nil
            /// Its result is a saved document, so only a later save of the same target makes a failure good.
            var saves: Bool { AgentActivityEvent.saves(tool: name) }
        }
        var calls: [Call] = []
        var states: [(index: Int, record: AgentHostStateRecord)] = []
        var order = 0
        for message in messages {
            for block in message.blocks {
                order += 1
                switch block {
                case .toolUse(let id, let name, let input):
                    calls.append(Call(id: id, name: ToolRunPresentation.baseName(for: name), input: input, index: order))
                case .toolResult(let id, let content, let failed):
                    if let position = calls.lastIndex(where: { $0.id == id }) {
                        calls[position].failed = failed
                        calls[position].resultOrder = order
                        calls[position].detail = content.compactMap { if case .text(let text) = $0 { return text }; return nil }
                            .joined(separator: "\n")
                    }
                default: break
                }
            }
            states += (message.hostStateRecords + [message.userPresentation?.hostStateRecord].compactMap { $0 })
                .map { (order, $0) }
            order += 1
        }
        var problems: [Problem] = []
        var seen: Set<String> = []
        func succeeded(_ later: Call, after call: Call) -> Bool {
            later.failed == false && (later.resultOrder ?? -1) > (call.resultOrder ?? Int.max)
        }
        for call in calls where call.failed == true && !AgentToolOutcome.wasNotRun(call.detail) {
            guard seen.insert(call.id).inserted else { continue }
            let retry = calls.first { later in
                succeeded(later, after: call) && later.name == call.name
                    && AgentActivityEvent.repeats(tool: call.name, input: call.input, later: later.input)
            }
            // Work that went on past a failed read, check or question shows nothing about that call itself.
            let unclear = retry == nil && !call.saves && calls.contains { succeeded($0, after: call) }
            problems.append(Problem(id: call.id, title: ToolRunPresentation.label(for: call.name, inputJSON: call.input),
                detail: call.detail, retryEvidence: retry.map { $0.detail.isEmpty ? String(localized: "A later call to the same operation and target succeeded.") : $0.detail }, order: call.index, unclear: unclear))
        }
        for item in states where [.writeBlocked, .writeRejected, .writeOutcomeUnavailable, .persistedPhaseRecordFailed, .approvalFailed].contains(item.record.state) {
            let record = item.record
            let id = record.toolUseID ?? record.id.uuidString
            guard seen.insert(id).inserted else { continue }
            let successes = states.filter { later in
                later.index > item.index && later.record.phase == record.phase && later.record.toolName == record.toolName
                    && [.persisted, .checked, .approved].contains(later.record.state)
            }
            // An approval covers one state of one document; another version approved later says nothing about this one.
            let isApproval = record.state == .approvalFailed
            let retry = successes.first { later in
                isApproval
                    ? record.artifactPath != nil && later.record.artifactPath == record.artifactPath
                        && later.record.currentSHA256 == record.currentSHA256
                    : record.artifactPath == nil || later.record.artifactPath == record.artifactPath
            }
            problems.append(Problem(id: id, title: PhaseDisplay.label(record.phase),
                detail: record.note ?? String(localized: "The host did not record a successful operation."),
                retryEvidence: retry.map { $0.record.note ?? String(localized: "A later operation on the same artifact succeeded.") }, order: item.index,
                unclear: retry == nil && (record.state == .writeOutcomeUnavailable || (isApproval && !successes.isEmpty))))
        }
        let failedIDs = Set(calls.filter { $0.failed == true }.map(\.id))
        let results: [Result] = messages.flatMap { message in
            message.blocks.compactMap { block in
                guard case .toolUse(let id, let name, let input) = block,
                      AgentTranscriptProjection.isResultSummary(name), !failedIDs.contains(id),
                      let summary = AgentResultSummary.parse(inputJSON: input) else { return nil }
                return Result(id: id, summary: summary)
            }
        }
        self.problems = batches + problems.sorted { $0.order < $1.order }
        notes = results.compactMap { result in
            let facts = result.summary.facts.filter { [.info, .attention, .missing, .failed].contains($0.state) }
            return facts.isEmpty ? nil : Result(id: result.id, summary: .init(title: result.summary.title,
                outcome: result.summary.outcome, facts: facts))
        }
        checks = results.compactMap { result in
            let facts = result.summary.facts.filter { $0.state == .ok }
            return facts.isEmpty ? nil : Result(id: result.id, summary: .init(title: result.summary.title,
                outcome: result.summary.outcome, facts: facts))
        }
    }

    var status: String {
        let open = problems.filter(\.isOpen).count
        let resolved = problems.filter(\.resolved).count
        let count = notes.reduce(0) { $0 + $1.summary.facts.count }
        let prefix = open == 0 ? String(localized: "No open problems")
            : open == 1 ? String(localized: "1 open problem") : String(localized: "\(open) open problems")
        let unclear = problems.filter(\.unclear).count
        return prefix + String(localized: " · \(resolved) resolved · \(count) notes")
            + (unclear == 0 ? "" : String(localized: " · \(unclear) without a recorded outcome"))
    }

    static func log(messages: [AgentMessage]) -> String {
        messages.map { message in
            var lines = [message.role.rawValue]
            for block in message.blocks {
                switch block {
                case .text(let text): lines.append(text)
                case .toolUse(let id, let name, let input): lines += ["\(name) [\(id)]", input]
                case .toolResult(let id, let content, let failed):
                    lines.append("\(id): \(failed ? "error" : "success")")
                    lines += content.compactMap { if case .text(let text) = $0 { return text }; return nil }
                default:
                    if let data = try? JSONEncoder().encode(block) { lines.append(String(decoding: data, as: UTF8.self)) }
                }
                if case .toolResult = block, let data = try? JSONEncoder().encode(block) {
                    lines.append(String(decoding: data, as: UTF8.self))
                }
            }
            for record in message.hostStateRecords + [message.userPresentation?.hostStateRecord].compactMap({ $0 }) {
                if let data = try? JSONEncoder().encode(record) { lines.append(String(decoding: data, as: UTF8.self)) }
            }
            if let presentation = message.userPresentation {
                lines += [presentation.choiceRecord?.summary, presentation.typedText, presentation.notice,
                    presentation.workflowRecord?.title, presentation.workflowRecord?.detail].compactMap { $0 }
                if let data = try? JSONEncoder().encode(presentation) { lines.append(String(decoding: data, as: UTF8.self)) }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
