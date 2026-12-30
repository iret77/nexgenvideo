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
        case timeRange = "time_range"

        /// Measured kinds carry these numbers instead of a text value; the host writes them out.
        var numberKeys: [String] {
            switch self {
            case .duration: ["seconds"]
            case .timeRange: ["startSeconds", "endSeconds"]
            case .tempo: ["bpm"]
            default: []
            }
        }

        static let textKinds = allCases.filter { $0.numberKeys.isEmpty }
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
    static let secondsRange = 0.0...86_400.0
    static let bpmRange = 1.0...999.0

    /// What a measured fact needs, for the tool schema and for the correction the agent reads.
    static func numberRule(_ kind: FactKind) -> String {
        switch kind {
        case .duration:
            "A duration fact takes the number 'seconds' and no 'value'; the app shows it as m:ss. Without a measured length use kind 'note'."
        case .timeRange:
            "A time_range fact takes the numbers 'startSeconds' and 'endSeconds' and no 'value'; the app shows it as m:ss–m:ss. Without measured times use kind 'note'."
        case .tempo:
            "A tempo fact takes the perceived tempo as the number 'bpm' and no 'value'; the app shows it as BPM. Without a measured tempo use kind 'note'."
        default: ""
        }
    }

    /// Strict parse of the tool arguments; the thrown message names the exact violation.
    static func parse(_ args: [String: Any]) throws -> AgentResultSummary {
        try parse(args, acceptsStoredText: false)
    }

    private static func parse(_ args: [String: Any], acceptsStoredText: Bool) throws -> AgentResultSummary {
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
            let kind = try value(FactKind.self, fact["kind"], path: "\(path).kind")
            let isText = kind.numberKeys.isEmpty
                || (acceptsStoredText && kind.numberKeys.allSatisfy { fact[$0] == nil })
            if !isText, fact["value"] != nil {
                throw ToolError("\(path).value is not allowed. \(numberRule(kind))")
            }
            try allowKeys(fact, Set(["kind", "label", "state", "note"] + (isText ? ["value"] : kind.numberKeys)), path: path)
            let note = try fact["note"].map { try text($0, path: "\(path).note", maxLength: maxNoteLength) }
            var state = try value(FactState.self, fact["state"], path: "\(path).state")
            if state == .attention, note == nil {
                guard acceptsStoredText else {
                    throw ToolError("\(path).note is required with state 'attention': state what the finding means for the video. A pending choice is 'info'.")
                }
                // Without a consequence nothing says that the video suffers, so a stored pending state stays neutral.
                state = .info
            }
            return Fact(
                kind: kind,
                label: try text(fact["label"], path: "\(path).label", maxLength: maxLabelLength),
                value: try isText
                    ? text(fact["value"], path: "\(path).value", maxLength: maxValueLength)
                    : measuredText(kind, fact, path: path),
                state: state,
                note: note
            )
        }
        if !acceptsStoredText {
            var texts: [(path: String, text: String)] = [("\(toolName).title", title)]
            for (index, fact) in facts.enumerated() {
                let path = "\(toolName).facts[\(index)]"
                texts += [("\(path).label", fact.label), ("\(path).value", fact.value), ("\(path).note", fact.note ?? "")]
            }
            if let wording = texts.first(where: { requestsApproval($0.text) }) {
                throw ToolError("\(wording.path) asks for an approval. The approval card asks the user; the summary states only the result, e.g. 'Brief drafted', with outcome needs_review.")
            }
        }
        return AgentResultSummary(title: title, outcome: outcome, facts: facts)
    }

    /// Approval wording stays visible after the approval, so only a given approval ("approved", "approval recorded") may be named.
    static func requestsApproval(_ text: String) -> Bool {
        let given = #"als?(?:\s+(?:is|was|has\s+been))?\s+(?:recorded|completed?|given|granted|confirmed|received|saved)\b(?!\s*\?)"#
        let request = [
            #"\bapprov(?!ed\b|\#(given))\w*"#,
            #"\b(?:no|missing|await|awaits|awaiting|waiting\s+(?:for|on)|pending|needs?|requires?|until|once|before|after|if|when)\s+(?:[\w-]+\s+){0,2}approvals?\b"#,
            #"\b(?:not|un|yet to be|awaiting|pending)\W*(?:yet\W*)?approved\b"#,
            #"\b(?:to|must|should|can)\s+be\s+(?:approved|signed\W?off)\b|\bsign\W?off\b|\bsign\s+(?:this|that|it|them|(?:the|your)\s+[\w-]+)\s+off\b"#,
            #"\b(?:awaiting|waiting\s+(?:for|on)|await|awaits)\s+(?:you|the\s+user)\b|\b(?:awaiting|awaits?)\s+(?:(?:a|the|your|final)\s+)?(?:ok|okay|go-ahead|review|decision|confirmation)\b"#,
        ].joined(separator: "|")
        return text.range(of: request, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Rendering reads the transcript's tool-use JSON; an invalid payload renders nothing.
    /// Facts stored before the measured kinds carried numbers keep their text value.
    static func parse(inputJSON: String) -> AgentResultSummary? {
        guard let data = inputJSON.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return try? parse(args, acceptsStoredText: true)
    }

    private static func measuredText(_ kind: FactKind, _ fact: [String: Any], path: String) throws -> String {
        let range = kind == .tempo ? bpmRange : secondsRange
        let numbers = try kind.numberKeys.map { key in
            guard let number = fact[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  range.contains(number.doubleValue) else {
                throw ToolError("\(path).\(key) must be a number from \(Int(range.lowerBound)) to \(Int(range.upperBound)). \(numberRule(kind))")
            }
            return number.doubleValue
        }
        if kind == .tempo { return "\(Int(numbers[0].rounded())) BPM" }
        if kind == .timeRange, numbers[1] <= numbers[0] {
            throw ToolError("\(path).endSeconds must be greater than startSeconds.")
        }
        return numbers.map(PackSurfaceFormat.mmss).joined(separator: "–")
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
