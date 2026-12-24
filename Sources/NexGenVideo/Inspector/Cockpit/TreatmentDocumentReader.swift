import Foundation
import NexGenEngine

struct TreatmentReviewData: Codable, Sendable, Equatable {
    struct Passage: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let blockID: Int
    }
    struct Finding: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let text: String
        let passages: [Passage]
    }
    struct TimedSection: Codable, Sendable, Equatable {
        let blockID: Int
        let label: String
    }
    let findings: [Finding]
    let sections: [TimedSection]
}

enum TreatmentDocumentReader {
    struct Beat {
        let id: String
        let excerpt: String
    }

    static func report(treatment: Treatment, dataRoot: URL) throws -> TreatmentReviewData? {
        let version = treatment.meta.version
        let blocks = ArtifactDocumentBlock.parse(treatment.bodyMarkdown)
        let beats: [Beat]
        let review: StoryCausalityDraftV1.ChangeReview
        let decisions: [StoryCausalityDraftV1.Decision]
        if exists(TreatmentCausalityV2.versionPath(version), root: dataRoot) {
            guard let plan = try TreatmentCausalityStoreV2.history(dataRoot: dataRoot, through: version),
                  plan.header.revision == version else { return nil }
            beats = plan.beats.map { Beat(id: $0.id, excerpt: $0.excerpt) }
            review = plan.changeReview
            decisions = plan.unresolvedDecisions
        } else if exists(StoryCausalityStoreV1.versionPath(version), root: dataRoot) {
            guard let plan = try StoryCausalityStoreV1.history(dataRoot: dataRoot, through: version),
                  plan.treatmentVersion == version else { return nil }
            beats = plan.draft.beats.map { Beat(id: $0.id, excerpt: $0.excerpt) }
            review = plan.draft.changeReview
            decisions = plan.draft.unresolvedDecisions
        } else { return nil }

        func passages(_ ids: [String]) -> [TreatmentReviewData.Passage] {
            ids.compactMap { id in
                guard let beat = beats.first(where: { $0.id == id }),
                      let blockID = ArtifactDocumentBlock.passage(beat.excerpt, in: blocks) else { return nil }
                let heading = blocks.prefix(through: blockID).reversed().compactMap { headingText($0.source) }.first
                let title = heading ?? String(beat.excerpt.split(separator: "\n").first ?? "")
                return .init(id: id, title: title, blockID: blockID)
            }
        }
        let concerns = review.checks.filter { $0.verdict == .concern }.map {
            TreatmentReviewData.Finding(id: $0.question.rawValue, text: $0.explanation,
                passages: passages(review.affectedBeatIDs))
        }
        let openDecisions = decisions.map {
            TreatmentReviewData.Finding(id: "decision-" + $0.id,
                text: $0.question + "\n" + $0.alternatives.joined(separator: "; "), passages: passages($0.affectedBeatIDs))
        }
        return .init(findings: concerns + openDecisions,
            sections: timedSections(blocks: blocks, beats: beats, sections: verifiedSections(dataRoot: dataRoot)))
    }

    static func timedSections(blocks: [ArtifactDocumentBlock], beats: [Beat],
                              sections: [AnalysisSurfaceData.Section]) -> [TreatmentReviewData.TimedSection] {
        let beatBlocks = Set(beats.compactMap { ArtifactDocumentBlock.passage($0.excerpt, in: blocks) })
        return blocks.compactMap { block in
            guard let heading = timedHeading(block.source),
                  let section = sections.first(where: { section in
                      section.start.isFinite && section.end.isFinite && section.start >= 0 && section.end > section.start
                          && section.label?.localizedCaseInsensitiveCompare(heading.name) == .orderedSame
                          && abs(section.start - heading.start) < 0.5
                          && (heading.end.map { abs($0 - section.end) < 0.5 } ?? true)
                  }) else { return nil }
            let nextHeading = blocks.dropFirst(block.id + 1).first(where: { headingText($0.source) != nil })?.id ?? blocks.count
            guard beatBlocks.contains(where: { $0 >= block.id && $0 < nextHeading }) else { return nil }
            return .init(blockID: block.id, label: "\(clock(section.start))–\(clock(section.end)) · \(section.label ?? heading.name)")
        }
    }

    static func timedHeading(_ source: String) -> (name: String, start: Double, end: Double?)? {
        guard let heading = headingText(source),
              let regex = try? NSRegularExpression(pattern: #"^(.+?)\s*\((\d+:\d{2})(?:\s*[–—-]\s*(\d+:\d{2}))?\)"#),
              let match = regex.firstMatch(in: heading, range: NSRange(heading.startIndex..., in: heading)),
              let name = Range(match.range(at: 1), in: heading),
              let start = Range(match.range(at: 2), in: heading), let startSeconds = seconds(String(heading[start])) else { return nil }
        let end = Range(match.range(at: 3), in: heading).flatMap { seconds(String(heading[$0])) }
        return (String(heading[name]).trimmingCharacters(in: .whitespaces), startSeconds, end)
    }

    static func headingText(_ source: String) -> String? {
        let hashes = source.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count), source.dropFirst(hashes.count).hasPrefix(" ") else { return nil }
        return String(source.dropFirst(hashes.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func seconds(_ clock: String) -> Double? {
        let parts = clock.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[1] < 60 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    private static func clock(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return String(format: "%d:%02d", rounded / 60, rounded % 60)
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
        let rows = valid.map { section in
            Row(section: section, beat: headingBlock(for: section, in: blocks, sections: valid)
                .flatMap { beatLine(after: $0, in: blocks) })
        }
        let lookFact = blocks.lazy.compactMap { block -> String? in
            guard case .facts(let facts) = block.kind else { return nil }
            return facts.first { $0.label.localizedCaseInsensitiveCompare("Look") == .orderedSame }?.value
        }.first
        let look = (lookFact.map(TreatmentDisplayText.plain) ?? designNotes.flatMap(TreatmentDisplayText.firstSentence))
        return Self(premise: nonEmpty(TreatmentDisplayText.clean(treatment.premise)), rows: rows, look: look.flatMap(nonEmpty))
    }

    static func headingBlock(for section: AnalysisSurfaceData.Section, in blocks: [ArtifactDocumentBlock],
                                     sections: [AnalysisSurfaceData.Section]) -> Int? {
        guard let label = section.label else { return nil }
        let same: (String) -> Bool = { $0.localizedCaseInsensitiveCompare(label) == .orderedSame }
        if let timed = blocks.first(where: { block in
            guard let heading = TreatmentDocumentReader.timedHeading(block.source) else { return false }
            return same(heading.name) && abs(heading.start - section.start) < 0.5
                && (heading.end.map { abs($0 - section.end) < 0.5 } ?? true)
        }) { return timed.id }
        // An untimed heading names the section only when both the heading and the label are unique.
        guard sections.filter({ $0.label.map(same) == true }).count == 1 else { return nil }
        let plain = blocks.filter { TreatmentDocumentReader.headingText($0.source).map(same) == true }
        return plain.count == 1 ? plain.first?.id : nil
    }

    private static func beatLine(after heading: Int, in blocks: [ArtifactDocumentBlock]) -> String? {
        for block in blocks.dropFirst(heading + 1) {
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

    /// Text without markdown emphasis and line breaks; every other character stays.
    static func inline(_ markdown: String) -> String {
        let joined = markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return clean(joined.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func firstSentence(_ markdown: String) -> String? {
        let text = plain(markdown)
        guard !text.isEmpty else { return nil }
        if let end = text.range(of: #"[.!?](?=\s|$)"#, options: .regularExpression) {
            return String(text[..<end.upperBound])
        }
        return text
    }
}
