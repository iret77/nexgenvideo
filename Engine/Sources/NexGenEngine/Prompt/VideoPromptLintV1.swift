import Foundation

/// Native port of the ai-film-production `scripts/lint_prompt.py` of 3.6.0 and 3.8.2 (`RuleSet`): the
/// seven-measure Lint row of a VIDEO prompt (video-prompting ch. 12h, SKILL checklist step 5).
///
/// The conserved scripts are `docs/production-knowledge/ai-film-production-<3.6|3.8>/scripts/lint_prompt.py.source.txt`.
/// NGV never executes them; this type reproduces their counting byte for byte: the same Lint row, the
/// same fails and the same findings, in the same order. The conformance fixtures in
/// `Tests/NexGenEngineTests/Fixtures/lint-prompt-<3.6|3.8>/conformance.json` are checked against the script
/// by `scripts/test_lint_prompt_conformance.py` and against this port by `VideoPromptLintV1Tests`.
///
/// Machine-decided (a fail blocks delivery): negations above 1, absolute measures above 0, a broken
/// timeline chain. Shown as CHECK and never decided here: numerals outside the exceptions, double
/// mention candidates, reference-line clauses, contradictions.
///
/// Python parity: `str.splitlines`, `str.split`, `str.strip`, `str.startswith`, `\w` of `normalise`
/// and the word token test use Python's own character classes (`PythonText`). The regular expressions
/// run on ICU; ICU and Python `re` agree for these patterns except on combining marks and non-ASCII
/// connector punctuation, which ICU treats as word characters, and on U+001F, which only Python's `\s`
/// matches inside a line.
public enum VideoPromptLintV1 {
    /// The script revision whose counting is reproduced.
    public enum RuleSet: String, Sendable, Equatable, CaseIterable {
        case v3_6_0 = "3.6.0"
        case v3_8_2 = "3.8.2"

        /// The rules a project pinned to `revision` counts with.
        public init(revision: ProductionKnowledgeRevisionV1) {
            self = revision.appliesEvidenceDoctrine ? .v3_8_2 : .v3_6_0
        }

        /// `review_required` of the script: a held count is no production verdict (3.8.2).
        public var requiresReview: Bool { self == .v3_8_2 }

        /// The script's `Result:` line for `report`.
        public func result(of report: Report) -> String {
            let fails = report.fails.joined(separator: "; ")
            switch self {
            case .v3_6_0:
                return report.passes ? "PASS on the machine-counted measures" : "FAIL — " + fails
            case .v3_8_2:
                return report.passes ? "COUNTS ONLY. Production review pending (check_review.py)." : "FAIL: " + fails
            }
        }
    }

    /// The prompt technique the script detects (SKILL rule 4): C when `MUST NOT APPEAR` appears, B with
    /// three or more block labels, else A.
    public enum Technique: String, Sendable, Codable, Equatable {
        case a = "A"
        case b = "B"
        case c = "C"
    }

    /// One finding line of the script: the measure and the sentence it was found in.
    public struct Finding: Sendable, Codable, Equatable {
        public let measure: String
        public let sentence: String

        public init(measure: String, sentence: String) {
            self.measure = measure
            self.sentence = sentence
        }
    }

    /// The script's report (`lint()` return value), field for field.
    public struct Report: Sendable, Codable, Equatable {
        public let technique: Technique
        public let words: Int
        public let negations: Int
        public let musicBleed: Bool
        public let musicStatements: Int
        public let numeralsOutsideTC: Int
        public let absoluteMeasures: Int
        public let doubleMentionCandidates: Int
        public let timeline: String
        public let duration: Int?
        public let fails: [String]
        public let findings: [Finding]
        public let lintRow: String

        /// True when every machine-counted measure holds (the script's exit code 0).
        public var passes: Bool { fails.isEmpty }

        /// Throws when a machine-counted measure fails: such a prompt is repaired, never delivered.
        public func requireDeliverable() throws {
            guard passes else { throw LintFailure(report: self) }
        }
    }

    /// A failed machine-counted measure.
    public struct LintFailure: Error, LocalizedError, Sendable, Equatable {
        public let report: Report

        public var errorDescription: String? {
            "The video prompt fails its Lint row (\(report.fails.joined(separator: "; "))). "
                + "Repair it in the rule-15 order (remove, change, add) without making it longer."
        }
    }

    // MARK: - Conventions (lint_prompt.py, same names)

    static let blockLabel = Rx.compile(#"^([A-Z][A-Z0-9 /+&\-]{2,40}):\s*(.*)$"#)
    static let mustNotAppear = Rx.compile(#"\bMUST NOT APPEAR\b"#, caseInsensitive: true)
    static let prohibition = Rx.compile(
        #"\b(no|never|not|nothing|none|don't|do not|must not|mustn't|avoid)\b"#, caseInsensitive: true
    )
    static let referenceLine = Rx.compile(#"^\s*@\w+"#)
    static let music = Rx.compile(
        #"\b(music|musical|BGM|score|soundtrack|instrumental|melody|melodies|synth|pad)\b"#, caseInsensitive: true
    )
    /// From 3.8.2 on a pad is music only as a synth, ambient, string, drone or musical pad.
    static let music382 = Rx.compile(
        #"\b(music|musical|BGM|score|soundtrack|instrumental|melody|melodies|synth|"#
            + #"(?:ambient|synth|string|drone|musical)\s+pads?)\b"#,
        caseInsensitive: true
    )
    static let clausePadding: Set<Unicode.Scalar> = [" ", ".", "!", "?"]
    static let clauseSplit = Rx.compile(#"([;:])|,|\b(?:and|or|nor)\b"#, caseInsensitive: true)
    static let referenceBlocks: Set<String> = ["ACTIVE REFERENCES"]

    /// True when `text` names music the way the script's `--music-bleed` statement test does.
    public static func mentionsMusic(_ text: String) -> Bool {
        mentionsMusic(text, rules: .v3_6_0)
    }

    public static func mentionsMusic(_ text: String, rules: RuleSet) -> Bool {
        Rx.search(text, rules == .v3_6_0 ? music : music382)
    }

    /// `ban_clauses(probe)` of the 3.8.2 script: whether one sentence bans music, and anything else. A
    /// ban carries over a coordinated list; a semicolon or colon ends it.
    static func banClauses(_ probe: String) -> (music: Bool, other: Bool) {
        let ns = probe as NSString
        var bans = (music: false, other: false)
        var banning = false
        var start = 0
        func read(_ clause: String) {
            if Rx.search(clause, prohibition) { banning = true }
            guard banning, clause.unicodeScalars.contains(where: { !clausePadding.contains($0) }) else { return }
            if mentionsMusic(clause, rules: .v3_8_2) { bans.music = true } else { bans.other = true }
        }
        for match in clauseSplit.matches(in: probe, range: Rx.fullRange(probe)) {
            read(ns.substring(with: NSRange(location: start, length: match.range.location - start)))
            if match.range(at: 1).location != NSNotFound { banning = false }
            start = match.range.location + match.range.length
        }
        read(ns.substring(from: start))
        return bans
    }

    static func isReferenceBlock(_ label: String?) -> Bool {
        guard let label else { return false }
        return referenceBlocks.contains(label)
    }

    static let timePattern = #"\d{1,2}(?::\d{2})?(?:\.\d)?"#
    static let timeToken = Rx.compile(timePattern)
    static let tcRange = Rx.compile(
        #"\[?"# + timePattern + #"[ \t]*(?:–|-|—|to)[ \t]*"# + timePattern
            + #"(?:[ \t]*(?:s|sec|seconds))?\b(?:[ \t]*\])?"#,
        caseInsensitive: true
    )
    static let tcPoint = Rx.compile(
        #"\b(?:at|by|from|until|till)\s+"# + timePattern + #"\s*(?:s|sec|seconds)\b"#, caseInsensitive: true
    )

    static let notANumber: [NSRegularExpression] = [
        Rx.compile(#"\b[23]D\b"#),
        Rx.compile(#"@\w*\d\w*"#),
        Rx.compile(#"@(?:Image|Video|Audio|Clay Render)\s*\d+"#, caseInsensitive: true),
        Rx.compile(#"\bshots?\s*\d+[A-Za-z]?(?:\s*(?:,|and|&|to|–|-)\s*\d+[A-Za-z]?)*\b"#, caseInsensitive: true),
        Rx.compile(#"\bTK\d+\b"#),
        Rx.compile(#"\b100\s?%\s+matches\s+the\s+reference\b"#, caseInsensitive: true),
    ]
    static let durationPattern = Rx.compile(
        #"\b(\d{1,2})\s*(?:-|–|\s)?\s*(?:s|sec|second|seconds)\b"#, caseInsensitive: true
    )
    static let vendorLockSentences = ["100% matches the reference"]

    static let numberWords = "a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|"
        + "twenty|thirty|forty|fifty|sixty|hundred|half a|a few|several|some"
    static let units = "(?:m|cm|km|metres?|meters?|centimetres?|centimeters?|kilometres?|kilometers?|"
        + #"ft|feet|foot|inch|inches|yards?|miles?|body[- ]lengths?|paces|steps|storeys?|stories)\b"#
    static let measure = Rx.compile(
        #"\b(?:\d+(?:[.,]\d+)?\s*"# + units + "|(?:" + numberWords + #")\s+"# + units + ")",
        caseInsensitive: true
    )
    static let measureFalseFriends = Rx.compile(
        #"\b\d+\s*(?:m|s)\s*(?:in|ms)\b|\bsteps? (?:back|forward|aside|in|out|up|down|toward|towards|away)\b"#,
        caseInsensitive: true
    )
    static let numeral = Rx.compile(#"\d+(?:[.,:]\d+)?%?"#)

    /// Run length of the repeated-phrase search for double-mention candidates.
    static let ngram = 6

    static let sentenceEnd = Rx.compile(#"(?<=[.!?])\s+(?=["'“”A-Z@\[(0-9])"#)
    static let quoted = Rx.compile(#"["“][^"”]*["”]"#)

    // MARK: - Helpers (same names as the script)

    static func words(_ text: String) -> Int {
        PythonText.split(text).filter { token in token.unicodeScalars.contains(where: PythonText.isAlnum) }.count
    }

    static func stripFences(_ text: String) -> String {
        let lines = PythonText.splitLines(text).filter { !PythonText.startsWith(PythonText.strip($0), "```") }
        return PythonText.strip(lines.joined(separator: "\n"))
    }

    typealias Block = (label: String?, body: String)

    static func splitBlocks(_ text: String) -> (Technique, [Block]) {
        var blocks: [Block] = []
        var label: String?
        var buffer: [String] = []
        var labelled = 0
        for line in PythonText.splitLines(text) {
            if let match = blockLabel.firstMatch(in: line, range: Rx.fullRange(line)),
               let name = Rx.group(match, 1, in: line) {
                if !buffer.isEmpty { blocks.append((label, buffer.joined(separator: "\n"))) }
                label = PythonText.strip(name)
                buffer = [Rx.group(match, 2, in: line) ?? ""]
                labelled += 1
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty { blocks.append((label, buffer.joined(separator: "\n"))) }
        let technique: Technique
        if Rx.search(text, mustNotAppear) {
            technique = .c
        } else if labelled >= 3 {
            technique = .b
        } else {
            technique = .a
        }
        return (technique, blocks)
    }

    static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        for rawLine in PythonText.splitLines(text) {
            let line = PythonText.strip(rawLine)
            if line.isEmpty { continue }
            for piece in split(line, by: sentenceEnd) {
                let sentence = PythonText.strip(piece)
                if !sentence.isEmpty { out.append(sentence) }
            }
        }
        return out
    }

    /// `re.split(pattern, text)` for a pattern without groups that never matches empty.
    static func split(_ text: String, by pattern: NSRegularExpression) -> [String] {
        let ns = text as NSString
        var pieces: [String] = []
        var start = 0
        for match in pattern.matches(in: text, range: Rx.fullRange(text)) {
            pieces.append(ns.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location + match.range.length
        }
        pieces.append(ns.substring(from: start))
        return pieces
    }

    /// `re.match(pattern, text)`: a match that starts at the beginning of `text`.
    static func matchesAtStart(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, options: [.anchored], range: Rx.fullRange(text)) != nil
    }

    /// `str.replace(old, " ", 1)`.
    static func replaceFirst(_ text: String, _ old: String) -> String {
        guard let range = text.range(of: old, options: .literal) else { return text }
        return text.replacingCharacters(in: range, with: " ")
    }

    static func normalise(_ sentence: String) -> String {
        let kept = String(String.UnicodeScalarView(sentence.lowercased().unicodeScalars.filter {
            PythonText.isWordCharacter($0) || PythonText.isSpace($0)
        }))
        return PythonText.split(kept).joined(separator: " ")
    }

    static func toSeconds(_ token: String) -> Double {
        let ascii = PythonText.asciiDigits(token)
        if let colon = ascii.firstIndex(of: ":") {
            let minutes = Double(Int(ascii[..<colon]) ?? 0)
            return minutes * 60 + (Double(ascii[ascii.index(after: colon)...]) ?? 0)
        }
        return Double(ascii) ?? 0
    }

    static func fmt(_ seconds: Double) -> String {
        String(format: "%g", seconds)
    }

    // MARK: - Lint

    private enum BlockKey: Hashable {
        case label(String)
        case index(Int)
    }

    /// `lint(raw, music_bleed)` of the 3.6.0 script.
    public static func lint(_ raw: String, musicBleed: Bool = false) -> Report {
        lint(raw, musicBleed: musicBleed, rules: .v3_6_0)
    }

    /// `lint(raw, music_bleed)` of the script `rules` names.
    public static func lint(_ raw: String, musicBleed: Bool = false, rules: RuleSet) -> Report {
        let text = stripFences(raw)
        let (technique, blocks) = splitBlocks(text)
        let wordCount = words(text)
        var findings: [Finding] = []

        // --- negations ---
        var counted: [String] = []
        var referenceClauses: [String] = []
        var musicStatements: [String] = []
        var blocksWithBan = Set<BlockKey>()
        var blocksWithMusic = Set<BlockKey>()
        var cListSeen = false
        var cListMusic = false
        for (index, block) in blocks.enumerated() {
            let key: BlockKey = block.label.map { .label($0) } ?? .index(index)
            if technique == .c, let label = block.label, Rx.search(label, mustNotAppear) {
                cListSeen = true
                if rules == .v3_8_2, mentionsMusic(block.body, rules: rules) { cListMusic = true }
                let entry = label + ": " + PythonText.split(block.body).joined(separator: " ")
                counted.append(String(String.UnicodeScalarView(entry.unicodeScalars.prefix(160))))
                continue
            }
            for sentence in sentences(block.body) {
                let probe = Rx.sub(sentence, quoted, with: "")
                if technique == .c, Rx.search(sentence, mustNotAppear) {
                    cListSeen = true
                    if rules == .v3_8_2, mentionsMusic(probe, rules: rules) { cListMusic = true }
                    counted.append(sentence)
                    continue
                }
                if !Rx.search(probe, prohibition) { continue }
                if isReferenceBlock(block.label) || matchesAtStart(sentence, referenceLine) {
                    referenceClauses.append(sentence)
                    continue
                }
                let bans = rules == .v3_6_0
                    ? (music: mentionsMusic(probe, rules: rules), other: false) : banClauses(probe)
                if musicBleed, bans.music {
                    musicStatements.append(sentence)
                    blocksWithMusic.insert(key)
                    if !bans.other { continue }
                }
                counted.append(sentence)
                blocksWithBan.insert(key)
            }
        }
        var negations: Int
        switch technique {
        case .b: negations = blocksWithBan.count
        case .c: negations = blocksWithBan.count + (cListSeen ? 1 : 0)
        case .a: negations = counted.count
        }
        let listCarriesMusic = cListMusic && musicBleed
        if !listCarriesMusic, !musicStatements.isEmpty,
           !(technique == .b && !blocksWithMusic.isDisjoint(with: blocksWithBan)),
           !musicStatements.contains(where: { counted.contains($0) }) {
            negations += 1
        }
        let musicStatementCount = musicStatements.count + (cListMusic ? 1 : 0)
        findings += counted.map { Finding(measure: "negation", sentence: $0) }
        findings += musicStatements.map {
            Finding(measure: "music exclusion (--music-bleed: all statements count as one negation)", sentence: $0)
        }
        findings += referenceClauses.map {
            Finding(
                measure: "CHECK reference-line clause (scoping = not counted; exclusion after a non-transfer = counts once)",
                sentence: $0
            )
        }

        // --- numerals outside the exceptions ---
        var scrubbed = text
        let firstSentence = sentences(text).first ?? ""
        var duration: Int?
        for block in blocks where block.label == "FORMAT MODE" {
            if let match = durationPattern.firstMatch(in: block.body, range: Rx.fullRange(block.body)) {
                duration = PythonText.integer(Rx.group(match, 1, in: block.body) ?? "")
                scrubbed = replaceFirst(scrubbed, Rx.group(match, 0, in: block.body) ?? "")
            }
        }
        if let match = durationPattern.firstMatch(in: firstSentence, range: Rx.fullRange(firstSentence)) {
            if duration == nil { duration = PythonText.integer(Rx.group(match, 1, in: firstSentence) ?? "") }
            scrubbed = replaceFirst(scrubbed, Rx.group(match, 0, in: firstSentence) ?? "")
        }
        for pattern in notANumber { scrubbed = Rx.sub(scrubbed, pattern, with: " ") }
        scrubbed = Rx.sub(scrubbed, tcRange, with: " ")
        scrubbed = Rx.sub(scrubbed, tcPoint, with: " ")
        var quotedNumerals: [(String, String)] = []
        if rules == .v3_8_2 {
            for quote in Rx.allGroup0(scrubbed, quoted) {
                for value in Rx.allGroup0(quote, numeral) { quotedNumerals.append((value, quote)) }
            }
            scrubbed = Rx.sub(scrubbed, quoted, with: " ")
        }
        var numerals: [(String, String)] = []
        for sentence in sentences(scrubbed) {
            for value in Rx.allGroup0(sentence, numeral) { numerals.append((value, sentence)) }
        }
        findings += numerals.map {
            Finding(measure: "CHECK numeral \($0.0) — a look control named in Crew choices, or a fault", sentence: $0.1)
        }
        findings += quotedNumerals.map {
            Finding(
                measure: "CHECK numeral \($0.0) inside quotes, not counted: in-frame text a renderability section 2 exception admits, or a quoted line",
                sentence: $0.1
            )
        }

        // --- absolute measures ---
        var measures: [(String, String)] = []
        for sentence in sentences(text) {
            let probe = Rx.sub(sentence, measureFalseFriends, with: " ")
            for value in Rx.allGroup0(probe, measure) { measures.append((value, sentence)) }
        }
        findings += measures.map {
            Finding(
                measure: "absolute measure '\($0.0)' — write a visible relation between two things in the frame (SKILL rule 7)",
                sentence: $0.1
            )
        }

        // --- double mentions ---
        let vendorKeys = Set(vendorLockSentences.map(normalise))
        var normed: [(key: String, sentence: String)] = []
        for sentence in sentences(text) {
            let key = normalise(sentence)
            if !key.isEmpty, !vendorKeys.contains(key) { normed.append((key, sentence)) }
        }
        var doubles: [(String, String)] = []
        var seen = Set<String>()
        for item in normed {
            if seen.contains(item.key) { doubles.append(("sentence repeated", item.sentence)) }
            seen.insert(item.key)
        }
        var closing = Set<String>()
        for block in blocks where block.label == "ENDING STATE" {
            closing.formUnion(sentences(block.body).map(normalise))
        }
        closing.formUnion(sentences(text).filter { PythonText.startsWith($0.lowercased(), "end with") }.map(normalise))
        var referenceKeys = Set<String>()
        for block in blocks {
            for sentence in sentences(block.body)
            where isReferenceBlock(block.label) || matchesAtStart(sentence, referenceLine) {
                referenceKeys.insert(normalise(sentence))
            }
        }
        var grams: [String: String] = [:]
        for item in normed {
            if closing.contains(item.key) || referenceKeys.contains(item.key) { continue }
            let tokens = PythonText.split(item.key)
            guard tokens.count >= ngram else { continue }
            for start in 0...(tokens.count - ngram) {
                let gram = tokens[start..<(start + ngram)].joined(separator: " ")
                if let first = grams[gram], first != item.sentence {
                    doubles.append(("'\(gram)' also in: \(first)", item.sentence))
                    break
                }
                if grams[gram] == nil { grams[gram] = item.sentence }
            }
        }
        findings += doubles.map {
            Finding(
                measure: "CHECK double mention (\($0.0); the End with / ENDING STATE sentence restates the last frame by contract)",
                sentence: $0.1
            )
        }

        // --- beats: timeline continuity ---
        var ranges: [(Double, Double)] = []
        for value in Rx.allGroup0(text, tcRange) {
            let numbers = Rx.allGroup0(value, timeToken)
            if numbers.count >= 2 { ranges.append((toSeconds(numbers[0]), toSeconds(numbers[1]))) }
        }
        var timelineOK = true
        var timelineNote = "no timecode beats found"
        if !ranges.isEmpty {
            var problems: [String] = []
            var chain: [(Double, Double)] = []
            for (start, end) in ranges {
                if end <= start {
                    problems.append("beat \(fmt(start))–\(fmt(end)) ends before it starts")
                    continue
                }
                if chain.isEmpty, start == 0 {
                    chain.append((start, end))
                } else if let last = chain.last, start == last.1 {
                    chain.append((start, end))
                }
            }
            if chain.isEmpty {
                problems.append("no beat starts at 0 s (first range found: \(fmt(ranges[0].0))–\(fmt(ranges[0].1)))")
            } else if let duration, let last = chain.last, last.1 != Double(duration) {
                problems.append(
                    "the beats run consecutively to \(fmt(last.1)) s, the take is \(duration) s — a gap, or a beat missing"
                )
            }
            timelineOK = problems.isEmpty
            if timelineOK, let last = chain.last {
                timelineNote = "consecutive, \(chain.count) beats, \(fmt(last.1)) s"
            } else {
                timelineNote = problems.joined(separator: "; ")
            }
        }

        // --- verdict ---
        var fails: [String] = []
        if negations > 1 { fails.append("negations \(negations)/1") }
        if !measures.isEmpty { fails.append("absolute measures \(measures.count)/0") }
        if !timelineOK { fails.append("beats: " + timelineNote) }
        let negationNote = musicBleed
            ? " (music-bleed escalation: the music exclusion stated \(musicStatementCount)×, counted once)"
            : ""
        let doubleCell = doubles.isEmpty ? "none" : "<CHECK \(doubles.count)>"
        let beatsCell: String
        if rules == .v3_8_2 {
            beatsCell = "<CHECK action and outcome: \(timelineNote)>"
        } else if timelineOK, !ranges.isEmpty {
            beatsCell = "complete"
        } else if !ranges.isEmpty {
            beatsCell = "<CHECK: \(timelineNote)>"
        } else {
            beatsCell = "<CHECK: no timecodes>"
        }
        let row = "words \(wordCount) · negations \(negations)/1\(negationNote) · numerals outside TC \(numerals.count)/0 · "
            + "absolute measures \(measures.count)/0 · double mentions \(doubleCell) · "
            + "contradictions <read: 12h checks 1, 5, 6> · beats \(beatsCell)"
        return Report(
            technique: technique,
            words: wordCount,
            negations: negations,
            musicBleed: musicBleed,
            musicStatements: musicStatementCount,
            numeralsOutsideTC: numerals.count,
            absoluteMeasures: measures.count,
            doubleMentionCandidates: doubles.count,
            timeline: timelineNote,
            duration: duration,
            fails: fails,
            findings: findings,
            lintRow: row
        )
    }
}

/// Python `str` primitives the lint depends on, reproduced on Unicode scalars.
enum PythonText {
    /// `str.isspace()` (also `\s` of Python `re` on `str`).
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    /// `str.isalnum()` for one character: letters and numbers.
    static func isAlnum(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// `\w` of Python `re` on `str`.
    static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || isAlnum(scalar)
    }

    /// `str.startswith(prefix)`: code point by code point, without canonical equivalence.
    static func startsWith(_ text: String, _ prefix: String) -> Bool {
        text.unicodeScalars.starts(with: prefix.unicodeScalars)
    }

    /// `str.splitlines()` without line ends.
    static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var pendingCarriageReturn = false
        for scalar in text.unicodeScalars {
            if pendingCarriageReturn {
                pendingCarriageReturn = false
                if scalar == "\n" { continue }
            }
            switch scalar.value {
            case 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029:
                lines.append(String(current))
                current = String.UnicodeScalarView()
                pendingCarriageReturn = scalar == "\r"
            default:
                current.append(scalar)
            }
        }
        if !current.isEmpty { lines.append(String(current)) }
        return lines
    }

    /// `str.split()` without arguments.
    static func split(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isSpace(scalar) {
                if !current.isEmpty { tokens.append(String(current)); current = String.UnicodeScalarView() }
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty { tokens.append(String(current)) }
        return tokens
    }

    /// `str.strip()` without arguments.
    static func strip(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
              let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(String.UnicodeScalarView(scalars[first...last]))
    }

    /// Unicode decimal digits mapped to ASCII, as `int()` and `float()` read them.
    static func asciiDigits(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar -> Unicode.Scalar in
            guard scalar.properties.numericType == .decimal, let value = scalar.properties.numericValue,
                  let ascii = Unicode.Scalar(UInt32(48 + Int(value))) else { return scalar }
            return ascii
        }))
    }

    /// `int(text)` for a run of decimal digits.
    static func integer(_ text: String) -> Int? {
        Int(asciiDigits(text))
    }
}
