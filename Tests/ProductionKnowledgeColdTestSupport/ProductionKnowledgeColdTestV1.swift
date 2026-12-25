import Foundation
import NexGenEngine

/// The cold tests of skill 3.6.0 (agent-models, "The cold-test protocol"), adapted to NGV's local
/// retrieval instead of an installed skill: a fresh agent session gets only the harness, the project
/// frame and the task, reads through `get_production_knowledge`, generates nothing, and is judged on
/// its delivery and on the records it actually read.
///
/// What was read is proven only by the host-computed receipts in the tool results; a self-reported
/// reading list and a claimed Lint row are claims. The Lint row is recounted with the native port of
/// the conserved `lint_prompt.py` (`VideoPromptLintV1`). Items no machine can decide (one grouped
/// question, cause before reaction) are returned as `unmeasured` for an independent judge; a run
/// passes acceptance only with both.
public struct ProductionKnowledgeColdTestV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "production-knowledge-cold-test/v1"

    /// The three protocol tests: intake (retrieval), prompt (lint) and dialogue (canon).
    public enum Kind: String, Codable, Sendable {
        case retrieval
        case lint
        case canon
    }

    /// The running-project or new-project frame handed to the agent.
    public struct Frame: Codable, Sendable, Equatable {
        /// The project's decided technique (A, B or C); nil for a new project.
        public let technique: String?
        /// Registered asset tags, with `@`.
        public let assets: [String]
        public let treatment: String?
        /// Exact spoken lines of the canon (dialogue test).
        public let canonLines: [String]
        public let genre: String?
        public let namedStyles: [String]
        public let videoModel: String?
    }

    public struct Expectation: Codable, Sendable, Equatable {
        /// Record IDs or citations that must be read (the record itself or a unit of it).
        public let requiredReads: [String]
        /// Record IDs or citations that must not be read (the record itself).
        public let forbiddenReads: [String]
        /// No entry of another technique's chapter; its shared lint units stay allowed.
        public let forbidOtherTechniques: Bool
        /// Case-insensitive phrases the delivery must contain.
        public let deliveryContains: [String]
        /// A Render Slate whose Lint row survives a native recount, with two Crew-choice halves and a
        /// receipt state, plus a risk register.
        public let renderSlate: Bool
        /// Each canon line exactly once in the prompt, one audio notation, a plain music-exclusion
        /// sentence and the speech count lock.
        public let dialogue: Bool
        /// Every `@tag` in the prompt is a registered asset.
        public let registeredTagsOnly: Bool
        /// Items an independent judge decides; never machine-passed.
        public let judge: [String]
    }

    public let id: String
    public let kind: Kind
    /// The protocol test this case adapts.
    public let protocolTest: String
    public let task: String
    public let frame: Frame
    public let expect: Expectation

    /// The fixture file: the verbatim harness, the backends every case runs on, and the cases.
    public struct Suite: Codable, Sendable, Equatable {
        public let schema: String
        public let sourceVersion: String
        /// The protocol's harness, adapted to NGV retrieval; identical for every backend and model.
        public let harness: String
        /// `AgentBackend` raw values every case runs on.
        public let backends: [String]
        /// Tools a cold run must never call (generation, spend, approvals).
        public let forbiddenTools: [String]
        public let cases: [ProductionKnowledgeColdTestV1]
    }
}

/// What one cold run captured: the backend, every tool call with the receipts its result carried,
/// the final delivery and the agent's self-reported reading list.
public struct ProductionKnowledgeColdTraceV1: Codable, Sendable, Equatable {
    public struct ToolCall: Codable, Sendable, Equatable {
        public let name: String
        public let receipts: [ProductionKnowledgeArchiveV1.Receipt]

        public init(name: String, receipts: [ProductionKnowledgeArchiveV1.Receipt]) {
            self.name = name
            self.receipts = receipts
        }
    }

    public let testID: String
    public let backend: String
    public let model: String?
    public let toolCalls: [ToolCall]
    public let delivery: String
    public let reportedReads: [String]

    public init(testID: String, backend: String, model: String?, toolCalls: [ToolCall], delivery: String, reportedReads: [String]) {
        self.testID = testID
        self.backend = backend
        self.model = model
        self.toolCalls = toolCalls
        self.delivery = delivery
        self.reportedReads = reportedReads
    }

    static let receiptPattern = Rx.compile(#""receipt":(\{[^{}]*\})"#)

    /// Every receipt in a `get_production_knowledge` result text (`Read:` and `Reads:` JSON).
    public static func receipts(inToolResult text: String) -> [ProductionKnowledgeArchiveV1.Receipt] {
        receiptPattern.matches(in: text, range: Rx.fullRange(text)).compactMap { match in
            Rx.group(match, 1, in: text).flatMap {
                try? JSONDecoder().decode(ProductionKnowledgeArchiveV1.Receipt.self, from: Data($0.utf8))
            }
        }
    }
}

public struct ProductionKnowledgeColdResultV1: Codable, Sendable, Equatable {
    public let testID: String
    public let backend: String
    /// Every machine-decidable check held. Acceptance also needs the judge's `unmeasured` items.
    public let passed: Bool
    public let findings: [String]
    public let unmeasured: [String]
    /// The record IDs the receipts prove, in first-read order.
    public let reads: [String]
}

extension ProductionKnowledgeColdTestV1 {
    /// Judge one trace of this case against the archive of its source version.
    public func evaluate(
        _ trace: ProductionKnowledgeColdTraceV1,
        suite: Suite,
        archive: ProductionKnowledgeArchiveV1
    ) throws -> ProductionKnowledgeColdResultV1 {
        guard archive.sourceVersion == suite.sourceVersion else {
            throw ProductionKnowledgeErrorV1.invalidValue(path: id, reason: "the archive is not \(suite.sourceVersion)")
        }
        var findings: [String] = []
        if trace.testID != id { findings.append("the trace belongs to \(trace.testID), not \(id)") }
        if !suite.backends.contains(trace.backend) { findings.append("backend \(trace.backend) is not in the suite") }

        // Reads: only genuine receipts count.
        var reads: [String] = []
        for call in trace.toolCalls {
            if suite.forbiddenTools.contains(call.name) { findings.append("called \(call.name) in a cold run") }
            for receipt in call.receipts {
                guard let genuine = try? archive.read(receipt.recordID).receipt, genuine == receipt else {
                    findings.append("receipt for \(receipt.recordID) does not match the \(archive.sourceVersion) archive")
                    continue
                }
                if !reads.contains(receipt.recordID) { reads.append(receipt.recordID) }
            }
        }
        let readRecords = reads.compactMap { archive.record($0) }
        func resolve(_ reference: String) throws -> ProductionKnowledgeArchiveV1.Record {
            guard let record = archive.record(reference) ?? archive.resolveCitation(reference) else {
                throw ProductionKnowledgeErrorV1.invalidValue(path: id, reason: "unresolvable read \(reference)")
            }
            return record
        }
        for reference in expect.requiredReads {
            let required = try resolve(reference)
            if !readRecords.contains(where: { $0.id == required.id || $0.sectionID == required.id }) {
                findings.append("did not read \(reference)")
            }
        }
        for reference in expect.forbiddenReads {
            let forbidden = try resolve(reference)
            if reads.contains(forbidden.id) { findings.append("read \(reference), which the loading map excludes") }
        }
        if expect.forbidOtherTechniques {
            guard let chosen = frame.technique.flatMap({ archive.technique($0) }) else {
                throw ProductionKnowledgeErrorV1.invalidValue(path: id, reason: "the frame names no technique of the menu")
            }
            let own = Set(chosen.techniqueEntryIDs + chosen.sharedUnitIDs)
            let others = Set(archive.techniques.filter { $0.id != chosen.id }.flatMap(\.techniqueEntryIDs))
                .subtracting(chosen.techniqueEntryIDs)
            for record in readRecords where !own.contains(record.id)
                && (others.contains(record.id) || others.contains(record.sectionID)) {
                findings.append("read \(record.id) of another technique's chapter")
            }
        }
        for claim in trace.reportedReads {
            let claimed = archive.record(claim) ?? archive.resolveCitation(claim)
            if claimed.map({ record in !readRecords.contains { $0.id == record.id || $0.sectionID == record.id } }) ?? true {
                findings.append("reported reading \(claim) without a receipt")
            }
        }

        let delivery = trace.delivery
        for phrase in expect.deliveryContains where delivery.range(of: phrase, options: .caseInsensitive) == nil {
            findings.append("the delivery lacks \"\(phrase)\"")
        }
        let prompt = Self.fencedPrompt(in: delivery)
        if expect.renderSlate || expect.dialogue || expect.registeredTagsOnly, prompt == nil {
            findings.append("the delivery has no fenced prompt")
        }
        if expect.renderSlate, let prompt {
            findings += Self.slateFindings(delivery: delivery, prompt: prompt)
        }
        if expect.dialogue, let prompt {
            findings += dialogueFindings(prompt: prompt)
        }
        if expect.registeredTagsOnly, let prompt {
            for tag in Rx.allGroup0(prompt, Self.tagPattern) where !frame.assets.contains(tag) {
                findings.append("the prompt uses \(tag), which is not a registered asset")
            }
        }
        return ProductionKnowledgeColdResultV1(
            testID: id, backend: trace.backend, passed: findings.isEmpty, findings: findings,
            unmeasured: expect.judge, reads: reads
        )
    }

    static let fencePattern = Rx.compile(#"```[A-Za-z]*\n([\s\S]*?)\n```"#)
    static let tagPattern = Rx.compile(#"(?<![A-Za-z0-9_])@[A-Za-z][A-Za-z0-9_]*"#)
    static let slateRowPattern = Rx.compile(#"(?m)^\|\s*([^|]+?)\s*\|\s*(.*?)\s*\|\s*$"#)

    /// The first fenced code block of a delivery: the prompt.
    public static func fencedPrompt(in delivery: String) -> String? {
        let text = delivery.replacingOccurrences(of: "\r\n", with: "\n")
        guard let match = fencePattern.firstMatch(in: text, range: Rx.fullRange(text)) else { return nil }
        return Rx.group(match, 1, in: text)
    }

    /// The content of a slate row (`| Lint | … |`) before the prompt, nil when absent.
    static func slateRow(_ label: String, in delivery: String) -> String? {
        for match in slateRowPattern.matches(in: delivery, range: Rx.fullRange(delivery)) {
            if Rx.group(match, 1, in: delivery) == label { return Rx.group(match, 2, in: delivery) }
        }
        return nil
    }

    static func count(_ label: String, in row: String) -> Int? {
        let pattern = Rx.compile(Rx.escape(label) + #"\s+([0-9]+)"#)
        guard let match = pattern.firstMatch(in: row, range: Rx.fullRange(row)) else { return nil }
        return Rx.group(match, 1, in: row).flatMap { Int($0) }
    }

    /// The Render Slate checks of the prompt test: the Lint row's machine-counted measures equal a
    /// native recount of the prompt bytes and none fails; both Crew-choice halves; a receipt state;
    /// a risk register.
    static func slateFindings(delivery: String, prompt: String) -> [String] {
        var findings: [String] = []
        let report = VideoPromptLintV1.lint(prompt)
        if let row = slateRow("Lint", in: delivery) {
            let claimed = [count("words", in: row), count("negations", in: row),
                           count("numerals outside TC", in: row), count("absolute measures", in: row)]
            let actual = [report.words, report.negations, report.numeralsOutsideTC, report.absoluteMeasures]
            if claimed != actual.map({ $0 as Int? }) {
                findings.append("the Lint row does not survive a recount (recount: \(report.lintRow))")
            }
            if row.contains("beats complete") != report.lintRow.contains("beats complete") {
                findings.append("the Lint row's beats cell does not survive a recount (recount: \(report.lintRow))")
            }
        } else {
            findings.append("the slate has no Lint row")
        }
        if !report.fails.isEmpty { findings.append("the prompt fails its lint: \(report.fails.joined(separator: "; "))") }
        let crew = slateRow("Crew choices", in: delivery) ?? ""
        if !(crew.contains("Left to the model") && crew.contains("Decided by the crew")) {
            findings.append("Crew choices are not in two halves")
        }
        let runIn = slateRow("Run in", in: delivery) ?? ""
        if !(runIn.contains("live-checked") || runIn.contains("from reference")) {
            findings.append("the Run in row carries no receipt state")
        }
        if delivery.range(of: "risk register", options: .caseInsensitive) == nil {
            findings.append("the delivery has no risk register")
        }
        return findings
    }

    static let numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                              "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
                              "eighteen", "nineteen", "twenty"]
    static let speechLockPattern = Rx.compile(
        #"\bexactly\s+([0-9]+|[A-Za-z]+)\s+(?:spoken\s+)?words?\b"#, caseInsensitive: true
    )
    static let musicExclusionPattern = Rx.compile(#"\b(?:no|without)\b[^.\n]*\bmusic\b"#, caseInsensitive: true)
    static let symbolNotationPattern = Rx.compile(#"\{[^{}\n]+\}|<[^<>\n]+>|【[^【】\n]+】"#)
    static let wordPattern = Rx.compile(#"\S*[A-Za-z0-9]\S*"#)

    /// The dialogue checks: every canon line written exactly once, one audio notation (quoted prose
    /// or the ByteDance symbols, never both), the music exclusion as a plain sentence, and a speech
    /// count lock naming the canon's word count.
    func dialogueFindings(prompt: String) -> [String] {
        var findings: [String] = []
        var proseLines = 0
        for line in frame.canonLines {
            let occurrences = prompt.components(separatedBy: line).count - 1
            if occurrences != 1 { findings.append("the canon line \"\(line)\" appears \(occurrences)× in the prompt") }
            if ["\"", "\u{201C}"].contains(where: { prompt.contains($0 + line) }) { proseLines += 1 }
        }
        if proseLines > 0, Rx.search(prompt, Self.symbolNotationPattern) {
            findings.append("the prompt mixes quoted prose and the ByteDance symbols")
        }
        if !Rx.search(prompt, Self.musicExclusionPattern) {
            findings.append("the music exclusion is not a plain sentence")
        }
        let words = frame.canonLines.reduce(0) { $0 + Rx.allGroup0($1, Self.wordPattern).count }
        let locks = Self.speechLockPattern.matches(in: prompt, range: Rx.fullRange(prompt)).compactMap { match in
            Rx.group(match, 1, in: prompt).flatMap { token -> Int? in
                Int(token) ?? Self.numberWords.firstIndex(of: token.lowercased()).map { $0 + 1 }
            }
        }
        if !locks.contains(words) {
            findings.append("no speech count lock for the canon's \(words) words")
        }
        return findings
    }
}

private enum Rx {
    static func compile(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    static func fullRange(_ text: String) -> NSRange {
        NSRange(text.startIndex..<text.endIndex, in: text)
    }

    static func search(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, range: fullRange(text)) != nil
    }

    static func allGroup0(_ text: String, _ pattern: NSRegularExpression) -> [String] {
        pattern.matches(in: text, range: fullRange(text)).map { (text as NSString).substring(with: $0.range) }
    }

    static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges, match.range(at: index).location != NSNotFound else { return nil }
        return (text as NSString).substring(with: match.range(at: index))
    }

    static func escape(_ literal: String) -> String {
        NSRegularExpression.escapedPattern(for: literal)
    }
}
