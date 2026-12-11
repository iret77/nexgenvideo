import Foundation

/// The still-prompt lint of ai-film-production 3.6.0 (image-model-logic ch. 24i): eight checks on the
/// finished text of every still prompt (plate, sheet, anchor, edit) before delivery.
///
/// Checks the text can decide are machine-counted (budget when the routed model has a measured
/// budget, quantifiers, the Avoid budget, reference roles, measures). Checks that need reading (one
/// statement per axis, first mention, default state) are reported as `read` with the candidates the
/// text shows; they never pass or fail by machine. A failed check is repaired by replacing text, never
/// by appending (24b item 8); three or more failing checks call for a short rewrite (24i).
public enum StillPromptLintV1 {
    /// The eight checks of ch. 24i, numbered as in the skill.
    public enum Check: Int, CaseIterable, Sendable, Codable, Equatable {
        case budget = 1
        case oneStatementPerAxis = 2
        case firstMention = 3
        case quantifiers = 4
        case defaultState = 5
        case avoidBudget = 6
        case referenceRoles = 7
        case measures = 8
    }

    public enum Status: String, Sendable, Codable, Equatable {
        case pass
        case fail
        /// A reading check: shown with its candidates, never decided by machine.
        case read
    }

    public struct Result: Sendable, Codable, Equatable {
        public let check: Check
        public let status: Status
        public let findings: [String]
    }

    public struct Report: Sendable, Codable, Equatable {
        public let words: Int
        public let results: [Result]

        public var failedChecks: [Check] { results.filter { $0.status == .fail }.map(\.check) }
        public var passes: Bool { failedChecks.isEmpty }
        /// Three or more failing checks: rewrite short from scratch and move the failing aspect to a
        /// stronger channel (24i, SKILL rule 15, 24b item 7).
        public var requiresRewrite: Bool { failedChecks.count >= 3 }

        public func result(_ check: Check) -> Result? { results.first { $0.check == check } }
    }

    /// Working ceiling of the Avoid list (24f): about ten atomic entries.
    public static let avoidEntryCeiling = 10

    static let quantifier = Rx.compile(#"\b(?:a few|several|some|multiple)\b"#, caseInsensitive: true)
    static let avoidList = Rx.compile(#"\bAvoid:\s*([^\n]*)"#, caseInsensitive: true)
    static let referenceToken = Rx.compile(#"@\w+"#)
    static let percentOfFrame = Rx.compile(
        #"\b\d+(?:[.,]\d+)?\s*%\s*of\s+(?:the\s+)?(?:frame|canvas|image|picture)(?:\s+(?:width|height))?"#,
        caseInsensitive: true
    )
    static let frameFraction = Rx.compile(
        #"\b(?:half|a third|one third|two thirds|a quarter|one quarter|three quarters)\s+of\s+(?:the\s+)?(?:frame|canvas|image|picture)\b"#,
        caseInsensitive: true
    )
    static let pixels = Rx.compile(#"\b\d+\s*(?:px|pixels?)\b"#, caseInsensitive: true)

    /// Lint a finished still prompt.
    /// - Parameters:
    ///   - wordBudget: the measured word budget of the routed model and version (24b item 8), or nil
    ///     when the skill documents none for it; then the count is reported for reading.
    ///   - referenceTags: the @tags the prompt's references are registered under (with or without
    ///     `@`), or nil when the caller does not bind references.
    ///   - negativeEntries: entries of a dedicated negative field, counted with the in-prompt Avoid list.
    ///   - allowsPercentOfFrame: the measured GPT Image 2.5/2.6 exception (24b item 5c).
    public static func lint(
        _ prompt: String,
        wordBudget: Int? = nil,
        referenceTags: [String]? = nil,
        negativeEntries: [String] = [],
        allowsPercentOfFrame: Bool = false
    ) -> Report {
        let text = VideoPromptLintV1.stripFences(prompt)
        let words = VideoPromptLintV1.words(text)
        let sentences = VideoPromptLintV1.sentences(text)
        var results: [Result] = []

        // 1. Budget
        if let wordBudget {
            results.append(words <= wordBudget
                ? Result(check: .budget, status: .pass, findings: [])
                : Result(check: .budget, status: .fail, findings: [
                    "words \(words) over the routed model's measured budget of \(wordBudget): cut, never keep text past the budget",
                ]))
        } else {
            results.append(Result(check: .budget, status: .read, findings: [
                "words \(words); no measured budget is documented for the routed model and version",
            ]))
        }

        // 2. One statement per axis: double-mention candidates are the reading list.
        let doubles = VideoPromptLintV1.lint(text).findings
            .filter { $0.measure.hasPrefix("CHECK double mention") }
            .map { "\($0.measure): \($0.sentence)" }
        results.append(Result(check: .oneStatementPerAxis, status: .read, findings: doubles))

        // 3. First mention: the opening sentence must carry the object the image exists for.
        results.append(Result(check: .firstMention, status: .read, findings: sentences.prefix(1).map { "opens with: \($0)" }))

        // 4. Quantifiers
        var quantifiers: [String] = []
        for sentence in sentences {
            for value in Rx.allGroup0(sentence, quantifier) {
                quantifiers.append("quantifier '\(value)' — an exact number up to four, or a mass noun: \(sentence)")
            }
        }
        results.append(Result(check: .quantifiers, status: quantifiers.isEmpty ? .pass : .fail, findings: quantifiers))

        // 5. Default state
        results.append(Result(check: .defaultState, status: .read, findings: []))

        // 6. Avoid budget
        var entries = negativeEntries.map { PythonText.strip($0) }.filter { !$0.isEmpty }
        let ns = text as NSString
        for match in avoidList.matches(in: text, range: Rx.fullRange(text)) {
            let list = ns.substring(with: match.range(at: 1))
            entries += list.split(whereSeparator: { $0 == "," || $0 == ";" }).map { entry in
                var value = PythonText.strip(String(entry))
                while value.hasSuffix(".") { value.removeLast() }
                return PythonText.strip(value)
            }.filter { !$0.isEmpty }
        }
        results.append(entries.count > avoidEntryCeiling
            ? Result(check: .avoidBudget, status: .fail, findings: [
                "\(entries.count) Avoid entries over the working ceiling of \(avoidEntryCeiling): cut the volatile ones first, never the protected world rules",
            ])
            : Result(check: .avoidBudget, status: .pass, findings: []))

        // 7. Reference roles
        var roleFindings: [String] = []
        for line in PythonText.splitLines(text).map(PythonText.strip) where line.hasPrefix("@") {
            let count = VideoPromptLintV1.sentences(line).count
            if count > 1 { roleFindings.append("reference line with \(count) sentences, one sentence per reference: \(line)") }
        }
        if let referenceTags {
            let tags = referenceTags.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }.filter { !$0.isEmpty }
            var remainder = text
            for tag in tags.sorted(by: { $0.count > $1.count }) {
                if remainder.range(of: "@" + tag, options: .literal) == nil {
                    roleFindings.append("reference @\(tag) has no job in the prompt: write its literal @token")
                }
                remainder = remainder.replacingOccurrences(of: "@" + tag, with: " ", options: .literal)
            }
            for token in Rx.allGroup0(remainder, referenceToken) {
                roleFindings.append("\(token) is not an attached reference: no tag without a reference")
            }
        }
        results.append(Result(check: .referenceRoles, status: roleFindings.isEmpty ? .pass : .fail, findings: roleFindings))

        // 8. Measures
        var measures: [String] = []
        for sentence in sentences {
            let probe = Rx.sub(sentence, VideoPromptLintV1.measureFalseFriends, with: " ")
            var hits = Rx.allGroup0(probe, VideoPromptLintV1.measure) + Rx.allGroup0(sentence, frameFraction)
                + Rx.allGroup0(sentence, pixels)
            if !allowsPercentOfFrame { hits += Rx.allGroup0(sentence, percentOfFrame) }
            measures += hits.map { "absolute measure '\($0)' — one relation to a named in-frame object: \(sentence)" }
        }
        results.append(Result(check: .measures, status: measures.isEmpty ? .pass : .fail, findings: measures))

        return Report(words: words, results: results)
    }
}
