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
        guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot) else { return [] }
        let relative = FrameInventory.relativePath(of: url, to: dataRoot)
        guard let resolved = try? ProjectLocalFile.resolve(relative, dataRoot: dataRoot),
              let bytes = try? Data(contentsOf: resolved),
              let analysis = try? JSONDecoder().decode(AnalysisSurfaceData.self, from: bytes),
              analysis.verifiedSourceURL(dataRoot: dataRoot) != nil,
              analysis.hasCanonicalStructure else { return [] }
        return analysis.sections
    }

    private static func exists(_ path: String, root: URL) -> Bool {
        let url = root.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}
