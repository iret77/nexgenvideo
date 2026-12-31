import Foundation
import ImageIO
import NexGenEngine

enum ProductionPlanningPresentation {
    private static let sketchPreviewPixels = 1280

    struct ScriptReview: Sendable {
        let script: ScriptV1
        let treatmentExcerpts: [String: [String]]
        let sourceExcerpts: [String: [String]]
        var analysis: AnalysisSurfaceData? = nil
        /// Per scene ID, the song sections and m:ss range its Treatment beats cover, else its adaptation header.
        var sceneSpans: [String: String] = [:]
        /// Per scene ID, the measured song sections for its header block in the full Script.
        var sceneSections: [String: [AnalysisSurfaceData.Section]] = [:]
        /// The Script file this review was read from.
        var sha256 = ""
    }

    static func scriptReview(dataRoot: URL) throws -> ScriptReview {
        let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: dataRoot)
        // Read before the content: a Script replaced in between counts as not shown yet.
        let sha256 = try FileDigest.sha256(of: ProjectLocalFile.resolve(ScriptV1.currentPath, dataRoot: dataRoot))
        let value = try script(dataRoot: dataRoot)
        let treatment = try TreatmentCausalityStoreV2.requireCurrent(dataRoot: dataRoot, approval: false)
        let beats = Dictionary(uniqueKeysWithValues: treatment.beats.map { ($0.id, $0.excerpt) })
        var sources: [String: Data] = [:]
        for input in value.header.inputs {
            sources[input.id] = try Data(contentsOf: ProjectLocalFile.requireHash(input.sha256, at: input.path, dataRoot: dataRoot))
        }
        var treatmentExcerpts: [String: [String]] = [:]
        var sourceExcerpts: [String: [String]] = [:]
        for event in value.events {
            treatmentExcerpts[event.id] = try event.treatmentBeatIDs.map {
                guard let excerpt = beats[$0] else { throw ToolError("The Treatment changed. Reload the Script to inspect its references.") }
                return excerpt
            }
            sourceExcerpts[event.id] = try event.sourceAnchors.map { anchor in
                guard let bytes = sources[anchor.sourceID], anchor.startByte >= 0,
                      anchor.endByte > anchor.startByte, anchor.endByte <= bytes.count else {
                    throw ToolError("The Script source changed. Reload the Script to inspect its references.")
                }
                let excerpt = bytes.subdata(in: anchor.startByte..<anchor.endByte)
                guard FileDigest.sha256(of: excerpt) == anchor.excerptSHA256,
                      let text = String(data: excerpt, encoding: .utf8) else {
                    throw ToolError("The Script source changed. Reload the Script to inspect its references.")
                }
                return text
            }
        }
        let analysis = TreatmentDocumentReader.verifiedAnalysis(dataRoot: dataRoot)?.analysis
        let body = (try? Data(contentsOf: ProjectLocalFile.resolve(PipelineLayout.treatmentCurrentFile, dataRoot: dataRoot)))
            .flatMap { try? Treatment.parsing(String(decoding: $0, as: UTF8.self)).bodyMarkdown }
        var sceneSpans: [String: String] = [:]
        var sceneSections: [String: [AnalysisSurfaceData.Section]] = [:]
        for scene in value.scenes {
            let excerpts = scene.events.flatMap { treatmentExcerpts[$0.id] ?? [] }
            sceneSpans[scene.id] = ScriptSceneSpan.span(for: scene, excerpts: excerpts, treatmentBody: body, sections: analysis?.sections)
            sceneSections[scene.id] = ScriptSceneSpan.sections(for: scene, excerpts: excerpts, treatmentBody: body,
                                                               sections: analysis?.sections)
        }
        try fence.requireUnchanged()
        return ScriptReview(script: value, treatmentExcerpts: treatmentExcerpts, sourceExcerpts: sourceExcerpts,
                            analysis: analysis, sceneSpans: sceneSpans, sceneSections: sceneSections, sha256: sha256)
    }

    /// The readable sketches by moment; one that changed or cannot be decoded is left out, so the others still show.
    static func sketchImages(_ snapshot: StoryboardBundleSnapshot, dataRoot: URL) -> [String: CGImage] {
        var images: [String: CGImage] = [:]
        var byHash: [String: CGImage] = [:]
        for moment in snapshot.timing.shots.flatMap(\.moments) {
            guard let asset = moment.asset, snapshot.sketchProblems[moment.id] == nil,
                  let url = try? ProjectLocalFile.resolve(asset.image.path, dataRoot: dataRoot),
                  let bytes = try? Data(contentsOf: url), FileDigest.sha256(of: bytes) == asset.image.sha256 else { continue }
            if let image = byHash[asset.image.sha256] { images[moment.id] = image; continue }
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: sketchPreviewPixels,
                  ] as CFDictionary) else { continue }
            images[moment.id] = image
            byHash[asset.image.sha256] = image
        }
        return images
    }

    static func script(dataRoot: URL) throws -> ScriptV1 {
        let path = try ProjectLocalFile.resolve(ScriptV1.currentPath, dataRoot: dataRoot)
        let value = try JSONDecoder().decode(ScriptV1.self, from: Data(contentsOf: path))
        let treatment = try TreatmentCausalityStoreV2.requireCurrent(dataRoot: dataRoot, approval: false)
        var sources: [String: Data] = [:]
        for input in value.header.inputs {
            sources[input.id] = try Data(contentsOf: ProjectLocalFile.requireHash(input.sha256, at: input.path, dataRoot: dataRoot))
        }
        return try ProductionPlanningStoreV1.readScript(dataRoot: dataRoot,
            treatmentBeatIDs: Set(treatment.beats.map(\.id)), sourceBytes: sources)
    }
}

extension EditorViewModel {
    var usesProductionPlanningV2: Bool {
        (declaredProductionContract == nil) != (declaredPluginBinding == nil)
    }
}

/// Which song sections a Script scene covers, read through the Treatment headings its beats sit under.
enum ScriptSceneSpan {
    static func label(excerpts: [String], treatmentBody: String, sections: [AnalysisSurfaceData.Section]) -> String? {
        guard let covered = coveredSections(excerpts: excerpts, treatmentBody: treatmentBody, sections: sections),
              let first = covered.first,
              let last = covered.max(by: { ($0.end, $0.index) < ($1.end, $1.index) }) else { return nil }
        let name = { (section: AnalysisSurfaceData.Section) in section.label ?? "Section \(section.index + 1)" }
        let names = first.index == last.index ? name(first) : "\(name(first)) – \(name(last))"
        return "\(names) · \(PackSurfaceFormat.mmss(first.start))–\(PackSurfaceFormat.mmss(last.end))"
    }

    /// The song sections a scene's beats cover in song order, or nil when any beat does not resolve.
    static func coveredSections(excerpts: [String], treatmentBody: String,
                                sections: [AnalysisSurfaceData.Section]) -> [AnalysisSurfaceData.Section]? {
        guard !excerpts.isEmpty else { return nil }
        let blocks = ArtifactDocumentBlock.parse(treatmentBody)
        let song = sections.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
        var byHeading: [Int: AnalysisSurfaceData.Section] = [:]
        for section in song {
            if let block = TreatmentSummary.headingBlock(for: section, in: blocks, sections: song) { byHeading[block] = section }
        }
        var covered: [AnalysisSurfaceData.Section] = []
        for excerpt in excerpts {
            guard let passage = ArtifactDocumentBlock.passage(excerpt, in: blocks) else { return nil }
            let prose = passage.filter { TreatmentDocumentReader.headingText(blocks[$0].source) == nil }
            for block in prose.isEmpty ? Array(passage) : prose {
                guard let section = enclosingSection(of: block, in: blocks, byHeading: byHeading) else { return nil }
                covered.append(section)
            }
        }
        var seen = Set<Int>()
        let unique = covered.filter { seen.insert($0.index).inserted }.sorted { ($0.start, $0.index) < ($1.start, $1.index) }
        return unique.isEmpty ? nil : unique
    }

    /// The song sections for a scene's header block: from its beats, else the measured section its header names.
    static func sections(for scene: ScriptV1.Scene, excerpts: [String], treatmentBody: String?,
                         sections: [AnalysisSurfaceData.Section]?) -> [AnalysisSurfaceData.Section] {
        guard let sections else { return [] }
        if let body = treatmentBody,
           let covered = coveredSections(excerpts: excerpts, treatmentBody: body, sections: sections) { return covered }
        let text = scene.adaptation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = header?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let name = Range(match.range(at: 1), in: text), let start = Range(match.range(at: 2), in: text),
              let end = Range(match.range(at: 3), in: text),
              let startSeconds = TreatmentDocumentReader.seconds(text[start]),
              let endSeconds = TreatmentDocumentReader.seconds(text[end]) else { return [] }
        let label = TreatmentDisplayText.plain(String(text[name]))
        return sections.filter {
            $0.label?.localizedCaseInsensitiveCompare(label) == .orderedSame
                && TreatmentDocumentReader.showsSameTime($0.start, startSeconds)
                && TreatmentDocumentReader.showsSameTime($0.end, endSeconds)
        }
    }

    /// The scene's range from its beats, else from its adaptation header.
    static func span(for scene: ScriptV1.Scene, excerpts: [String], treatmentBody: String?,
                     sections: [AnalysisSurfaceData.Section]?) -> String? {
        let fromBeats = sections.flatMap { sections in
            treatmentBody.flatMap { label(excerpts: excerpts, treatmentBody: $0, sections: sections) }
        }
        return fromBeats ?? headerLabel(scene.adaptation)
    }

    /// The range an adaptation names in its header sentence, "<Section>, <m:ss>–<m:ss>.".
    static func headerLabel(_ adaptation: String) -> String? {
        let text = adaptation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = header?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let name = Range(match.range(at: 1), in: text), let start = Range(match.range(at: 2), in: text),
              let end = Range(match.range(at: 3), in: text) else { return nil }
        let section = TreatmentDisplayText.plain(String(text[name]))
        guard !section.isEmpty else { return nil }
        return "\(section) · \(text[start])–\(text[end])"
    }

    /// The scene's one line: its "Function:" sentence without the label, else its first event action.
    static func line(for scene: ScriptV1.Scene) -> String? {
        let adaptation = TreatmentDisplayText.clean(scene.adaptation)
        if let match = function?.firstMatch(in: adaptation, range: NSRange(adaptation.startIndex..., in: adaptation)),
           let body = Range(match.range(at: 1), in: adaptation) {
            var text = String(adaptation[body])
            if let next = followingPart?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let cut = Range(next.range, in: text) {
                text = String(text[..<cut.lowerBound])
            }
            let sentence = TreatmentDisplayText.plain(text)
            if !sentence.isEmpty { return sentence }
        }
        let action = scene.events.lazy.map { TreatmentDisplayText.plain($0.action) }.first { !$0.isEmpty }
        return action ?? TreatmentDisplayText.firstSentence(scene.adaptation)
    }

    fileprivate static let header = try? NSRegularExpression(
        pattern: #"^([^\n]+?),\s*(\d+:\d{2})\s*[–—-]\s*(\d+:\d{2})\s*\."#)
    private static let followingPart = try? NSRegularExpression(
        pattern: #"(?:(?<=[.!?;])[ \t]+|\n[ \t]*)(?:\*\*)?(?:Pace|Constant(?: [A-Za-z'’]+){0,4}|Change|Simpler fallback)(?:\*\*)?:|(?:(?<=[.!?;])[ \t]+|\n[ \t]*(?:[-*+][ \t]+)?)\*\*[^*:\n]{1,40}(?::\*\*|\*\*:)"#)
    private static let function = try? NSRegularExpression(
        pattern: #"(?:^|[\s.;])(?:\*\*)?Function(?:\*\*)?:(?:\*\*)?[ \t]*([^\n]+)"#, options: [.caseInsensitive])

    /// The section of the nearest enclosing heading (each step outward must be a higher heading level).
    private static func enclosingSection(of block: Int, in blocks: [ArtifactDocumentBlock],
                                         byHeading: [Int: AnalysisSurfaceData.Section]) -> AnalysisSurfaceData.Section? {
        var level = Int.max
        for candidate in blocks.prefix(through: block).reversed() {
            guard TreatmentDocumentReader.headingText(candidate.source) != nil else { continue }
            let depth = candidate.source.prefix(while: { $0 == "#" }).count
            guard depth < level else { continue }
            if let section = byHeading[candidate.id] { return section }
            level = depth
        }
        return nil
    }
}

/// A Script adaptation split into its parts: the "<Section>, <m:ss>–<m:ss>." header, the setting sentence,
/// the Function sentence, the labelled parts with any markdown facts, and any other text.
struct ScriptAdaptation: Equatable {
    struct Part: Equatable {
        let label: String
        let value: String
    }

    var setting: String?
    var function: String?
    var parts: [Part] = []
    var remainder: String?

    static func parse(_ adaptation: String) -> Self {
        let text = TreatmentDisplayText.clean(adaptation).trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = label?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        let preambleEnd = matches.first.flatMap { Range($0.range, in: text)?.lowerBound } ?? text.endIndex
        var result = Self()
        var extra: [String] = []
        for (offset, match) in matches.enumerated() {
            guard let whole = Range(match.range, in: text),
                  let name = Range(match.range(at: 1), in: text) ?? Range(match.range(at: 2), in: text) else { continue }
            let end = matches.dropFirst(offset + 1).first.flatMap { Range($0.range, in: text)?.lowerBound } ?? text.endIndex
            let value = String(text[whole.upperBound..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if text[name] == "Function", result.function == nil {
                let lines = value.split(separator: "\n", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                result.function = TreatmentDisplayText.inline(lines[0])
                if lines.count > 1, !lines[1].isEmpty { extra.append(lines[1]) }
            } else {
                result.parts.append(Part(label: String(text[name]), value: TreatmentDisplayText.line(value)))
            }
        }
        var preamble = String(text[..<preambleEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = ScriptSceneSpan.header?.firstMatch(in: preamble, range: NSRange(preamble.startIndex..., in: preamble)),
           let whole = Range(match.range, in: preamble) {
            preamble = String(preamble[whole.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = TreatmentDisplayText.sentenceEnd(in: preamble) {
                result.setting = TreatmentDisplayText.plain(String(preamble[..<end]))
                preamble = String(preamble[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if !preamble.isEmpty { extra.insert(preamble, at: 0) }
        result.remainder = extra.isEmpty ? nil : extra.joined(separator: "\n\n")
        if result.setting?.isEmpty == true { result.setting = nil }
        return result
    }

    private static let label = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[.!?;])[ \t]+|\n[ \t]*(?:[-*+][ \t]+)?)"#
            + #"(?:(?:\*\*)?(Function|Pace|Constant(?: [A-Za-z'’]+){0,4}|Change|Simpler fallback)(?:\*\*)?:(?:\*\*)?"#
            + #"|\*\*([^*:\n]{1,40})(?::\*\*|\*\*:))[ \t]*"#)
}
