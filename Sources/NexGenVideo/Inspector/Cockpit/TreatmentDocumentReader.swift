import Foundation
import NexGenEngine

struct TreatmentReviewData: Codable, Sendable, Equatable {
    struct TimedSection: Codable, Sendable, Equatable {
        let blockID: Int
        let label: String
    }
    /// The first story line of one scene in the causality plan.
    struct SceneLine: Codable, Sendable, Equatable {
        let sceneID: String
        let text: String
    }
    var sections: [TimedSection] = []
    var sceneLines: [SceneLine] = []
}

enum TreatmentDocumentReader {
    struct Beat {
        let id: String
        let excerpt: String
    }

    static func report(treatment: Treatment, dataRoot: URL) throws -> TreatmentReviewData? {
        let version = treatment.meta.version
        let blocks = ArtifactDocumentBlock.parse(treatment.bodyMarkdown)
        guard exists(TreatmentCausalityV2.versionPath(version), root: dataRoot),
              let plan = try TreatmentCausalityStoreV2.history(dataRoot: dataRoot, through: version) else { return nil }
        let beats = plan.beats.map { Beat(id: $0.id, excerpt: $0.excerpt) }
        var scenes = Set<String>()
        let sceneLines = plan.beats.compactMap { beat -> TreatmentReviewData.SceneLine? in
            guard !scenes.contains(beat.sceneID),
                  let text = TreatmentSummary.beatLine(in: ArtifactDocumentBlock.parse(beat.excerpt)) else { return nil }
            scenes.insert(beat.sceneID)
            return .init(sceneID: beat.sceneID, text: text)
        }
        return .init(sections: timedSections(blocks: blocks, beats: beats, sections: verifiedSections(dataRoot: dataRoot)),
                     sceneLines: sceneLines)
    }

    /// The first question of the current Treatment that the user still has to decide, or nil when none is recorded.
    static func openDecision(dataRoot: URL) throws -> String? {
        guard let version = try TreatmentStore.checkedVersions(dataRoot: dataRoot).max(),
              exists(TreatmentCausalityV2.versionPath(version), root: dataRoot),
              let plan = try TreatmentCausalityStoreV2.history(dataRoot: dataRoot, through: version) else { return nil }
        return plan.unresolvedDecisions.lazy.map { TreatmentDisplayText.plain($0.question) }.first { !$0.isEmpty }
    }

    static func timedSections(blocks: [ArtifactDocumentBlock], beats: [Beat],
                              sections: [AnalysisSurfaceData.Section]) -> [TreatmentReviewData.TimedSection] {
        let beatBlocks = Set(beats.flatMap { ArtifactDocumentBlock.passage($0.excerpt, in: blocks).map { Array($0) } ?? [] })
        return blocks.compactMap { block in
            guard let heading = timedHeading(block.source),
                  let section = sections.first(where: { section in
                      section.start.isFinite && section.end.isFinite && section.start >= 0 && section.end > section.start
                          && section.label?.localizedCaseInsensitiveCompare(heading.name) == .orderedSame
                          && showsSameTime(section.start, heading.start)
                          && (heading.end.map { showsSameTime($0, section.end) } ?? true)
                  }) else { return nil }
            let nextHeading = blocks.dropFirst(block.id + 1).first(where: { headingText($0.source) != nil })?.id ?? blocks.count
            guard beatBlocks.contains(where: { $0 >= block.id && $0 < nextHeading }) else { return nil }
            return .init(blockID: block.id, label: "\(PackSurfaceFormat.mmss(section.start))–\(PackSurfaceFormat.mmss(section.end)) · \(section.label ?? heading.name)")
        }
    }

    static func timedHeading(_ source: String) -> (name: String, start: Double, end: Double?)? {
        guard let heading = headingText(source),
              let regex = try? NSRegularExpression(pattern: #"^(.+?)\s*\((\d+:\d{2})(?:\s*[–—-]\s*(\d+:\d{2}))?\)"#),
              let match = regex.firstMatch(in: heading, range: NSRange(heading.startIndex..., in: heading)),
              let name = Range(match.range(at: 1), in: heading),
              let start = Range(match.range(at: 2), in: heading), let startSeconds = seconds(heading[start]) else { return nil }
        let end = Range(match.range(at: 3), in: heading).flatMap { seconds(heading[$0]) }
        return (String(heading[name]).trimmingCharacters(in: .whitespaces), startSeconds, end)
    }

    static func headingText(_ source: String) -> String? {
        let hashes = source.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count), source.dropFirst(hashes.count).hasPrefix(" ") else { return nil }
        return String(source.dropFirst(hashes.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The seconds of an `m:ss` text; one of a day or more is no song position.
    static func seconds(_ clock: Substring) -> Double? {
        let parts = clock.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[1] < 60, parts[0] < 24 * 60 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    /// Times in a text match a measurement when both show the same `m:ss`.
    static func showsSameTime(_ first: Double, _ second: Double) -> Bool {
        PackSurfaceFormat.mmss(first) == PackSurfaceFormat.mmss(second)
    }

    private static func verifiedSections(dataRoot: URL) -> [AnalysisSurfaceData.Section] {
        verifiedAnalysis(dataRoot: dataRoot)?.analysis.sections ?? []
    }

    /// The approved song analysis with canonical sections and its verified source track, or nil.
    static func verifiedAnalysis(dataRoot: URL) -> (analysis: AnalysisSurfaceData, source: URL)? {
        guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot) else { return nil }
        let relative = FrameInventory.relativePath(of: url, to: dataRoot)
        guard let resolved = try? ProjectLocalFile.resolve(relative, dataRoot: dataRoot),
              let bytes = try? Data(contentsOf: resolved),
              let analysis = try? JSONDecoder().decode(AnalysisSurfaceData.self, from: bytes),
              let source = analysis.verifiedSourceURL(dataRoot: dataRoot),
              analysis.hasCanonicalStructure else { return nil }
        return (analysis, source)
    }

    private static func exists(_ path: String, root: URL) -> Bool {
        let url = root.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}

/// The scannable front of a Treatment: premise, one beat line per song section, and the look in one line.
struct TreatmentSummary: Equatable {
    struct Row: Equatable, Identifiable {
        let section: AnalysisSurfaceData.Section
        let beat: String?
        var id: Int { section.index }
    }

    let premise: String?
    let rows: [Row]
    let look: String?

    static func make(treatment: TreatmentData, sections: [AnalysisSurfaceData.Section],
                     designNotes: String?) -> Self {
        let blocks = ArtifactDocumentBlock.parse(treatment.bodyMarkdown)
        let valid = sections.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
        let scenes = sceneLines(treatment.review?.sceneLines ?? [], sections: valid)
        let rows = valid.map { section in
            let heading = headingBlock(for: section, in: blocks, sections: valid)
            return Row(section: section, beat: heading.flatMap { beatLine(in: blocks.dropFirst($0 + 1)) } ?? scenes[section.index])
        }
        let lookFact = blocks.lazy.compactMap { block -> String? in
            guard case .facts(let facts) = block.kind else { return nil }
            return facts.first {
                TreatmentDisplayText.inline($0.label).localizedCaseInsensitiveCompare("Look") == .orderedSame
            }?.value
        }.first
        let look = lookFact.map { TreatmentDisplayText.sentence(TreatmentDisplayText.inline($0)) }
            ?? designNotes.flatMap { TreatmentDisplayText.firstSentence(TreatmentDisplayText.design($0)) }
        return Self(premise: TreatmentDisplayText.firstSentence(treatment.premise), rows: rows, look: look.flatMap(nonEmpty))
    }

    /// Story lines by section index for scenes whose ID names exactly one song section.
    private static func sceneLines(_ lines: [TreatmentReviewData.SceneLine],
                                   sections: [AnalysisSurfaceData.Section]) -> [Int: String] {
        let keys = ProductionDesignSummary.colorScriptKeys(lines.map(\.sceneID), sections: sections)
        return keys.filter { entry in keys.values.filter { $0 == entry.value }.count == 1 }
            .compactMapValues { scene in lines.first { $0.sceneID == scene }?.text }
    }

    static func headingBlock(for section: AnalysisSurfaceData.Section, in blocks: [ArtifactDocumentBlock],
                                     sections: [AnalysisSurfaceData.Section]) -> Int? {
        guard let label = section.label else { return nil }
        let same: (String) -> Bool = { $0.localizedCaseInsensitiveCompare(label) == .orderedSame }
        if let timed = blocks.first(where: { block in
            guard let heading = TreatmentDocumentReader.timedHeading(block.source) else { return false }
            return same(heading.name) && TreatmentDocumentReader.showsSameTime(heading.start, section.start)
                && (heading.end.map { TreatmentDocumentReader.showsSameTime($0, section.end) } ?? true)
        }) { return timed.id }
        // An untimed heading names the section only when both the heading and the label are unique.
        guard sections.filter({ $0.label.map(same) == true }).count == 1 else { return nil }
        let plain = blocks.filter { TreatmentDocumentReader.headingText($0.source).map(same) == true }
        return plain.count == 1 ? plain.first?.id : nil
    }

    /// The first sentence of prose before the next heading.
    static func beatLine(in blocks: some Sequence<ArtifactDocumentBlock>) -> String? {
        for block in blocks {
            if TreatmentDocumentReader.headingText(block.source) != nil { return nil }
            if case .markdown = block.kind, let line = TreatmentDisplayText.firstSentence(block.source) { return line }
        }
        return nil
    }

    private static func nonEmpty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Text for the user: internal agent markers such as "(ASSUMED)" or "(proposal, not canon)" never show.
enum TreatmentDisplayText {
    private static let markers: Set<String> = ["assumed", "assumption", "proposal", "proposed", "not canon",
        "non-canon", "not yet canon", "tbd", "todo", "placeholder", "unconfirmed", "draft", "to be confirmed",
        "open point", "open question"]
    private static let parenthetical = try? NSRegularExpression(pattern: #"[ \t]*[(\[]([^()\[\]\n]{1,48})[)\]]"#)
    private static let roleWords: Set<String> = ["director", "directors", "director's", "agent", "agent's", "internal",
        "note", "notes", "assumed", "assumption", "proposal", "todo", "tbd", "draft", "placeholder"]
    private static let roleLabel = try? NSRegularExpression(
        pattern: #"(?m)^([ \t]*(?:[-*+>][ \t]+|\d+[.)][ \t]+)?)(?:\*\*|__)?([A-Z][A-Z'’ ]{0,30}[A-Z])(?:\*\*|__)?:(?:\*\*|__)?[ \t]*"#)

    static func clean(_ text: String) -> String {
        stripParentheticals(text)
    }

    /// A Production Design text without markers and agent labels, in either order.
    static func design(_ text: String) -> String {
        withoutRoleLabels(clean(text))
    }

    /// Removes a leading upper-case agent label such as "DIRECTOR:" or "AGENT NOTE:" from each line. Only for design
    /// texts: in story texts the same shape is a character cue.
    static func withoutRoleLabels(_ text: String) -> String {
        guard let roleLabel else { return text }
        var result = text
        for match in roleLabel.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(match.range, in: result), let prefix = Range(match.range(at: 1), in: result),
                  let label = Range(match.range(at: 2), in: result) else { continue }
            let words = result[label].replacingOccurrences(of: "’", with: "'").lowercased().split(separator: " ")
            guard !words.isEmpty, words.allSatisfy({ roleWords.contains(String($0)) }) else { continue }
            result.replaceSubrange(whole, with: String(result[prefix]))
        }
        return result
    }

    private static func stripParentheticals(_ text: String) -> String {
        guard let parenthetical else { return text }
        var result = text
        let matches = parenthetical.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let whole = Range(match.range, in: result), let inner = Range(match.range(at: 1), in: result) else { continue }
            let parts = result[inner].split(whereSeparator: { ",;/".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard !parts.isEmpty, parts.allSatisfy(markers.contains) else { continue }
            var removed = whole
            let atLineStart = whole.lowerBound == result.startIndex || result[result.index(before: whole.lowerBound)] == "\n"
            if atLineStart, removed.upperBound < result.endIndex, result[removed.upperBound] == " " {
                removed = removed.lowerBound..<result.index(after: removed.upperBound)
            }
            result.removeSubrange(removed)
        }
        return result
    }

    /// One line of plain text: markdown emphasis, list and quote markers and internal markers removed.
    static func plain(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n").map { line -> String in
            var text = line.trimmingCharacters(in: .whitespaces)
            if let marker = text.range(of: #"^(?:[-*+>]|\d+[.)])\s+"#, options: .regularExpression) { text.removeSubrange(marker) }
            return text
        }
        let joined = lines.filter { !$0.isEmpty }.joined(separator: " ")
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
        return clean(joined).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One line that keeps its inline markdown, for views that render it.
    static func line(_ markdown: String) -> String {
        clean(markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Text without markdown emphasis and line breaks; every other character stays.
    static func inline(_ markdown: String) -> String {
        line(markdown.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"(?<![\w*\\])\*(?=\S)([^*\n]*[^*\s])\*(?![\w*])"#, with: "$1", options: .regularExpression))
    }

    static func firstSentence(_ markdown: String) -> String? {
        let text = plain(markdown)
        return text.isEmpty ? nil : sentence(text)
    }

    /// The first sentence of plain text, or all of it when no sentence ends in it.
    static func sentence(_ text: String) -> String {
        sentenceEnd(in: text).map { String(text[..<$0]) } ?? text
    }

    /// The end of the first sentence, closing quotes included. A quote inside a running sentence ("“Stop!” he shouts.")
    /// and a leading ordinal ("1. April") end none.
    static func sentenceEnd(in text: String) -> String.Index? {
        text.range(of: #"(?<!^\d)(?<!^\d\d)[.!?](?:["'”“’»«)\]]+(?=\s+[^\s\p{Ll}]|\s*$)|(?=\s|$))"#,
                   options: .regularExpression)?.upperBound
    }

    /// A document text split into its opening sentence and the rest. A text that opens with a heading, a list, a quote
    /// or facts has no opening sentence.
    static func opening(_ text: String) -> (sentence: String?, rest: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = ArtifactDocumentBlock.parse(text).first, case .markdown = first.kind,
              first.source.range(of: #"^\s*(?:#{1,6}\s|[-*+>•]\s|>|\d+[.)]\s|```|\|)"#, options: .regularExpression) == nil,
              text.hasPrefix(first.source) else { return (nil, text) }
        var end = sentenceEnd(in: first.source) ?? first.source.endIndex
        // Emphasis that runs on past the sentence keeps its paragraph together.
        if first.source[..<end].components(separatedBy: "**").count % 2 == 0 { end = first.source.endIndex }
        let sentence = String(first.source[..<end])
        return (plain(sentence), String(text.dropFirst(sentence.count)).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
