import Foundation

/// What answered one turn, recorded while it runs. Holds no account, key or token data.
struct AgentTurnModelRecord: Codable, Equatable, Sendable {
    let inputMessageID: UUID
    let connection: String
    var clientVersion: String? = nil
    var requestedModel: String? = nil
    /// Exact IDs from the responses, in the order they first answered.
    var modelIDs: [String] = []
    var seconds: Double? = nil
    var tokens: AgentTokenUsage? = nil

    mutating func report(_ modelID: String) {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !modelIDs.contains(id) else { return }
        modelIDs.append(id)
    }

    func answersLike(_ other: Self) -> Bool {
        connection == other.connection && clientVersion == other.clientVersion
            && requestedModel == other.requestedModel && modelIDs == other.modelIDs
    }
}

/// The models of a session and the turns each one answered.
struct AgentSessionModels: Equatable {
    struct Entry: Equatable, Identifiable {
        let firstTurn: Int
        var lastTurn: Int
        /// nil for turns from before models were recorded.
        var record: AgentTurnModelRecord?

        var id: Int { firstTurn }

        var turns: String {
            firstTurn == lastTurn ? String(localized: "Turn \(firstTurn)") : String(localized: "Turns \(firstTurn)–\(lastTurn)")
        }

        var modelName: String {
            guard let record else { return String(localized: "Not recorded") }
            guard !record.modelIDs.isEmpty else { return String(localized: "Model not reported by this connection") }
            return record.modelIDs.map { AgentSessionModels.name($0) ?? $0 }.joined(separator: ", ")
        }

        var title: String { modelName + " · " + turns }

        var facts: [AgentResultSummary.Fact] {
            guard let record else { return [.plain(String(localized: "Model"), String(localized: "Not recorded"))] }
            let values: [(String, String?)] = [
                (String(localized: "Connection"), AgentSessionModels.connection(record.connection)),
                (String(localized: "CLI version"), record.clientVersion),
                (String(localized: "Model"), modelName),
                (String(localized: "Model ID"), record.modelIDs.isEmpty ? nil : record.modelIDs.joined(separator: ", ")),
                (String(localized: "Selected"), record.requestedModel),
                (String(localized: "Part of session"), turns),
                (String(localized: "Work time"), record.seconds.map { AgentActivityTiming.clock(Int($0.rounded())) }),
                (String(localized: "Tokens"), record.tokens.map {
                    String(localized: "\($0.promptTokens.formatted()) in · \($0.outputTokens.formatted()) out")
                }),
            ]
            return values.compactMap { label, value in value.map { AgentResultSummary.Fact.plain(label, $0) } }
        }
    }

    let entries: [Entry]

    init(messages: [AgentMessage], records: [AgentTurnModelRecord]) {
        let recorded = Dictionary(records.map { ($0.inputMessageID, $0) }) { $1 }
        var entries: [Entry] = []
        var turn = 0
        func close(_ record: AgentTurnModelRecord?) {
            turn += 1
            if var last = entries.last, Self.same(last.record, record) {
                last.lastTurn = turn
                if let record { last.record?.addTotals(record) }
                entries[entries.count - 1] = last
            } else {
                entries.append(Entry(firstTurn: turn, lastTurn: turn, record: record))
            }
        }
        var waiting = false
        var inputs: [UUID] = []
        func finish() {
            let record = inputs.lazy.compactMap { recorded[$0] }.last
            if waiting || record != nil { close(record) }
            inputs = []
            waiting = false
        }
        for message in messages {
            if message.role == .assistant {
                if !message.blocks.isEmpty, !inputs.isEmpty { waiting = true }
            } else if Self.isInput(message) {
                if waiting || inputs.contains(where: { recorded[$0] != nil }) { finish() }
                inputs.append(message.id)
            }
        }
        finish()
        self.entries = entries
    }

    /// The recorded data as plain lines for the copied log.
    var log: String {
        entries.map { entry in
            ([entry.turns] + entry.facts.map { "\($0.label): \($0.value)" }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// "claude-opus-5-6" reads "Claude Opus 5.6"; an ID of another form has no derived name.
    static func name(_ modelID: String) -> String? {
        var parts = modelID.split(separator: "-").map(String.init)
        guard parts.first == "claude", parts.count >= 3 else { return nil }
        parts.removeFirst()
        let family = parts.removeFirst()
        guard family.allSatisfy(\.isLetter) else { return nil }
        if let date = parts.last, date.count == 8, date.allSatisfy(\.isNumber) { parts.removeLast() }
        guard (1...2).contains(parts.count), parts.allSatisfy({ $0.count <= 2 && $0.allSatisfy(\.isNumber) }) else { return nil }
        return "Claude \(family.capitalized) \(parts.joined(separator: "."))"
    }

    static func connection(_ id: String) -> String {
        switch AgentBackendID(rawValue: id) {
        case .claudeCode: String(localized: "Claude subscription (Claude Code)")
        case .anthropicAPI: String(localized: "Anthropic API key")
        case .codexAppServer: String(localized: "Codex")
        default: id
        }
    }

    private static func same(_ first: AgentTurnModelRecord?, _ second: AgentTurnModelRecord?) -> Bool {
        switch (first, second) {
        case (nil, nil): true
        case (let first?, let second?): first.answersLike(second)
        default: false
        }
    }

    private static func isInput(_ message: AgentMessage) -> Bool {
        message.role == .user && message.blocks.contains {
            if case .toolResult = $0 { return false }
            return true
        }
    }
}

private extension AgentTurnModelRecord {
    mutating func addTotals(_ other: Self) {
        if let more = other.seconds { seconds = (seconds ?? 0) + more }
        guard let more = other.tokens else { return }
        var total = tokens ?? AgentTokenUsage()
        total.inputTokens += more.inputTokens
        total.outputTokens += more.outputTokens
        total.cacheCreationInputTokens += more.cacheCreationInputTokens
        total.cacheReadInputTokens += more.cacheReadInputTokens
        tokens = total
    }
}
