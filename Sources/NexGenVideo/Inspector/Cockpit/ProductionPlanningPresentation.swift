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
    }

    static func scriptReview(dataRoot: URL) throws -> ScriptReview {
        let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: dataRoot)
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
        for scene in value.scenes {
            sceneSpans[scene.id] = ScriptSceneSpan.span(for: scene, excerpts: scene.events.flatMap { treatmentExcerpts[$0.id] ?? [] },
                                                        treatmentBody: body, sections: analysis?.sections)
        }
        try fence.requireUnchanged()
        return ScriptReview(script: value, treatmentExcerpts: treatmentExcerpts, sourceExcerpts: sourceExcerpts,
                            analysis: analysis, sceneSpans: sceneSpans)
    }

    static func sketchImages(_ snapshot: StoryboardBundleSnapshot, dataRoot: URL) throws -> [String: CGImage] {
        var images: [String: CGImage] = [:]
        var byHash: [String: CGImage] = [:]
        for moment in snapshot.timing.shots.flatMap(\.moments) {
            guard let asset = moment.asset, snapshot.sketchProblems[moment.id] == nil else { continue }
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve(asset.image.path, dataRoot: dataRoot))
            guard FileDigest.sha256(of: bytes) == asset.image.sha256 else {
                throw ToolError("A Storyboard sketch changed. Reload or replace the sketch.")
            }
            if let image = byHash[asset.image.sha256] { images[moment.id] = image; continue }
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: sketchPreviewPixels,
                  ] as CFDictionary) else {
                throw ToolError("A Storyboard sketch changed or could not be decoded. Reload or replace the sketch.")
            }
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
        if declaredProductionContract == .current { return declaredPluginBinding == nil }
        guard let binding = declaredPluginBinding else { return false }
        return binding.id == "musicvideo" && HostWorkflowKey.isMusicvideoV2(version: binding.version)
            && binding.projectSchema == HostWorkflowKey.musicvideoV2Schema
    }
}

/// Which song sections a Script scene covers, read through the Treatment headings its beats sit under.
enum ScriptSceneSpan {
    static func label(excerpts: [String], treatmentBody: String, sections: [AnalysisSurfaceData.Section]) -> String? {
        guard !excerpts.isEmpty else { return nil }
        let blocks = ArtifactDocumentBlock.parse(treatmentBody)
        let song = sections.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
        var byHeading: [Int: AnalysisSurfaceData.Section] = [:]
        for section in song {
            if let block = TreatmentSummary.headingBlock(for: section, in: blocks, sections: song) { byHeading[block] = section }
        }
        var covered: [AnalysisSurfaceData.Section] = []
        for excerpt in excerpts {
            guard let block = ArtifactDocumentBlock.passage(excerpt, in: blocks),
                  let section = enclosingSection(of: block, in: blocks, byHeading: byHeading) else { return nil }
            covered.append(section)
        }
        guard let first = covered.min(by: { ($0.start, $0.index) < ($1.start, $1.index) }),
              let last = covered.max(by: { ($0.end, $0.index) < ($1.end, $1.index) }) else { return nil }
        let name = { (section: AnalysisSurfaceData.Section) in section.label ?? "Section \(section.index + 1)" }
        let names = first.index == last.index ? name(first) : "\(name(first)) – \(name(last))"
        return "\(names) · \(PackSurfaceFormat.mmss(first.start))–\(PackSurfaceFormat.mmss(last.end))"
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

    private static let header = try? NSRegularExpression(
        pattern: #"^([^\n]+?),\s*(\d+:\d{2})\s*[–—-]\s*(\d+:\d{2})\s*\."#)
    private static let followingPart = try? NSRegularExpression(
        pattern: #"(?:(?<=[.!?;])[ \t]+|\n[ \t]*)(?:\*\*)?(?:Pace|Constant(?: [A-Za-z'’]+){0,4}|Change|Simpler fallback)(?:\*\*)?:"#)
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
