import Foundation

/// The structured result of one finished phase step or task, presented by `show_result_summary`
/// as the Last result card in AI activity. Presentation only: nothing is stored or approved.
struct AgentResultSummary: Equatable, Sendable {
    enum Outcome: String, CaseIterable, Sendable {
        case done
        case needsReview = "needs_review"
        case blocked
    }

    enum FactKind: String, CaseIterable, Sendable {
        case track, lyrics, title, file, duration, tempo, key, structure, format
        case image, video, audio, character, location, style, shot, cost, count, note
    }

    enum FactState: String, CaseIterable, Sendable {
        case ok, info, attention, missing, failed
    }

    struct Fact: Equatable, Sendable {
        let kind: FactKind
        let label: String
        let value: String
        let state: FactState
        let note: String?
    }

    let title: String
    let outcome: Outcome
    let facts: [Fact]

    static let toolName = "show_result_summary"
    static let maxTitleLength = 60
    static let maxFacts = 6
    static let maxLabelLength = 32
    static let maxValueLength = 80
    static let maxNoteLength = 48

    /// Strict parse of the tool arguments; the thrown message names the exact violation.
    static func parse(_ args: [String: Any]) throws -> AgentResultSummary {
        try allowKeys(args, ["title", "outcome", "facts"], path: toolName)
        let title = try text(args["title"], path: "\(toolName).title", maxLength: maxTitleLength)
        let outcome = try value(Outcome.self, args["outcome"], path: "\(toolName).outcome")
        guard let raw = args["facts"] as? [[String: Any]], !raw.isEmpty else {
            throw ToolError("\(toolName).facts must be a non-empty array of fact objects.")
        }
        guard raw.count <= maxFacts else {
            throw ToolError("\(toolName).facts allows at most \(maxFacts) facts (got \(raw.count)).")
        }
        let facts: [Fact] = try raw.enumerated().map { index, fact in
            let path = "\(toolName).facts[\(index)]"
            try allowKeys(fact, ["kind", "label", "value", "state", "note"], path: path)
            let kind = try value(FactKind.self, fact["kind"], path: "\(path).kind")
            let shown = try text(fact["value"], path: "\(path).value", maxLength: maxValueLength)
            return Fact(
                kind: kind,
                label: try text(fact["label"], path: "\(path).label", maxLength: maxLabelLength),
                value: AgentFactWording.isName("value", kind: kind) ? shown : AgentFactWording.clockTimes(shown),
                state: try value(FactState.self, fact["state"], path: "\(path).state"),
                note: try fact["note"].map { AgentFactWording.clockTimes(try text($0, path: "\(path).note", maxLength: maxNoteLength)) }
            )
        }
        return AgentResultSummary(title: title, outcome: outcome, facts: facts)
    }

    /// New summaries must read plainly; recorded ones still render, so this runs only at the tool boundary.
    func requirePlainWording() throws {
        for (index, fact) in facts.enumerated() {
            for (field, text) in [("label", fact.label), ("value", fact.value), ("note", fact.note ?? "")] {
                guard let detail = AgentFactWording.internalDetail(in: text, field: field, kind: fact.kind) else { continue }
                throw ToolError("\(Self.toolName).facts[\(index)].\(field) shows the internal detail '\(detail)'. "
                    + "Say in plain words what the finding means for the video; technical detail belongs in your closing message.")
            }
        }
    }

    /// Rendering reads the transcript's tool-use JSON; an invalid payload renders nothing.
    static func parse(inputJSON: String) -> AgentResultSummary? {
        guard let data = inputJSON.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return try? parse(args)
    }

    private static func allowKeys(_ dict: [String: Any], _ allowed: Set<String>, path: String) throws {
        let unknown = Set(dict.keys).subtracting(allowed)
        guard unknown.isEmpty else {
            throw ToolError("\(path): unknown keys \(unknown.sorted()); allowed: \(allowed.sorted()).")
        }
    }

    private static func text(_ raw: Any?, path: String, maxLength: Int) throws -> String {
        guard let string = raw as? String else { throw ToolError("\(path) must be a string.") }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ToolError("\(path) must be a non-empty string.") }
        guard trimmed.count <= maxLength else { throw ToolError("\(path) exceeds \(maxLength) characters.") }
        return trimmed
    }

    private static func value<Value: RawRepresentable & CaseIterable>(
        _ type: Value.Type,
        _ raw: Any?,
        path: String
    ) throws -> Value where Value.RawValue == String {
        guard let string = raw as? String, let parsed = Value(rawValue: string) else {
            let allowed = Value.allCases.map(\.rawValue).joined(separator: ", ")
            throw ToolError("\(path) must be one of \(allowed).")
        }
        return parsed
    }
}
