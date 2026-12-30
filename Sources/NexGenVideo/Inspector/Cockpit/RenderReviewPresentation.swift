import Foundation
import NexGenEngine

/// What Render Review shows for a shot's inputs, its findings and the AI review.
enum RenderReviewPresentation {
    typealias Finding = RenderReviewV1.Finding
    typealias Shot = PipelineRenderReviewWriter.CapturedShot

    // MARK: Findings

    struct Row: Identifiable {
        enum Origin: Equatable { case unsaved, recorded, earlier }
        enum Weight: Equatable { case blocking, accepted, note }

        let finding: Finding
        let origin: Origin
        var id: String { "\(origin):\(finding.id)" }

        var weight: Weight {
            if finding.acceptance != nil { return .accepted }
            return origin != .earlier && RenderReviewPresentation.blocks(finding) ? .blocking : .note
        }

        /// The review only accepts a reason for a concern or a suggestion of the current inputs.
        var canKeep: Bool {
            origin == .recorded && finding.acceptance == nil && (finding.kind == .semanticConcern || finding.kind == .creativeAdvice)
        }
    }

    /// The kinds that keep Render Review from being approved.
    static func blocks(_ finding: Finding) -> Bool {
        switch finding.kind {
        case .structuralError, .unresolved: true
        case .semanticConcern: finding.acceptance == nil
        case .creativeAdvice, .information: false
        }
    }

    static func rows(review: RenderReviewV1?, isCurrent: Bool, unsaved: [Finding]) -> [Row] {
        (review?.findings ?? []).map { Row(finding: $0, origin: isCurrent ? .recorded : .earlier) }
            + unsaved.map { Row(finding: $0, origin: .unsaved) }
    }

    /// Findings of the shot whose card carries them: the first affected shot in film order. `nil` collects those without a shot in this plan.
    static func cards(_ rows: [Row], order: [String]) -> [String?: [Row]] {
        Dictionary(grouping: rows) { row in order.first { row.finding.shotIDs.contains($0) } }
    }

    struct Elsewhere: Equatable {
        let blocking: Bool
        let shotNumbers: [Int]
    }

    /// The glyph of a shot whose finding sits in another shot's card.
    static func elsewhere(_ shotID: String, rows: [Row], order: [String]) -> Elsewhere? {
        let affecting = rows.filter { row in
            row.finding.shotIDs.contains(shotID) && order.first { row.finding.shotIDs.contains($0) } != shotID
        }
        guard !affecting.isEmpty else { return nil }
        let blocking = affecting.filter { $0.weight == .blocking }
        let owners = (blocking.isEmpty ? affecting : blocking).compactMap { row in
            order.firstIndex { row.finding.shotIDs.contains($0) }.map { $0 + 1 }
        }
        return .init(blocking: !blocking.isEmpty, shotNumbers: Array(Set(owners)).sorted())
    }

    static func shots(of finding: Finding, order: [String]) -> String {
        order.enumerated().filter { finding.shotIDs.contains($0.element) }.map { "Shot \($0.offset + 1)" }.joined(separator: ", ")
    }

    // MARK: Inputs

    struct Input: Identifiable, Equatable {
        enum Medium: Equatable { case image, video, audio }

        let title: String
        let medium: Medium
        let reference: CanonicalArtifactReferenceV1
        var range: ProductionInputRange?
        var id: String { reference.path }

        var detail: String? {
            guard let range else { return nil }
            let start = range.timebase.seconds(for: range.startTicks), length = range.timebase.seconds(for: range.durationTicks)
            return "\(PackSurfaceFormat.position(start)) · \(ProductionPlanPresentation.exactDuration(length))"
        }
    }

    struct Inputs: Equatable {
        /// What the shot is made from, in the order it is bound.
        let used: [Input]
        /// Storyboard and other references that were reviewed but are not sent.
        let planning: [Input]
    }

    private struct Candidate {
        let reference: CanonicalArtifactReferenceV1
        let label: String
        var range: ProductionInputRange?
    }

    /// Names are the subjects the approved References assign to exactly these bytes, by file hash.
    static func inputs(of shot: Shot, animatedStill: Bool, names: [String: String]) -> Inputs {
        var candidates: [Candidate] = []
        if let source = shot.sourceInput {
            let range = shot.sourceInputRange.map {
                ProductionInputRange(timebase: $0.timebase, startTicks: $0.startTicks, durationTicks: $0.durationTicks)
            }
            candidates.append(.init(reference: source, label: String(localized: "Original footage"),
                range: medium(source.path) == .image ? nil : range))
        }
        if animatedStill {
            candidates += shot.review.evidence.filter { $0.role == "host.render-review-input" && medium($0.path) == .image }
                .map { Candidate(reference: $0, label: String(localized: "Start frame")) }
        }
        candidates += shot.review.conditioning.map { Candidate(reference: $0, label: names[$0.sha256] ?? label(role: $0.role, path: $0.path)) }
        let used = numbered(candidates)
        let shown = Set(used.map(\.reference.path))
        let planning = shot.review.evidence.filter { !shown.contains($0.path) }
            .map { Candidate(reference: $0, label: names[$0.sha256] ?? String(localized: "Review reference")) }
        return .init(used: used, planning: numbered(planning))
    }

    private static func numbered(_ values: [Candidate]) -> [Input] {
        var paths = Set<String>(), counts: [String: Int] = [:]
        return values.compactMap { value in
            guard let medium = medium(value.reference.path), paths.insert(value.reference.path).inserted else { return nil }
            let count = counts[value.label, default: 0] + 1
            counts[value.label] = count
            return Input(title: count == 1 ? value.label : "\(value.label) \(count)", medium: medium,
                reference: value.reference, range: value.range)
        }
    }

    /// What the prompt states beyond the shot's action, with the reason of each.
    static func steering(_ steering: [PromptSteeringV1]) -> String? {
        guard !steering.isEmpty else { return nil }
        let reasons = RenderSlateCompileFactsV1.crewChoices(steering: steering).decidedByCrew.joined(separator: "; ")
        return String(localized: "Set on purpose: \(reasons)")
    }

    static func medium(_ path: String) -> Input.Medium? {
        switch ClipType(fileExtension: (path as NSString).pathExtension.lowercased()) {
        case .image: .image
        case .video: .video
        case .audio: .audio
        default: nil
        }
    }

    static func label(role: String, path: String) -> String {
        switch role {
        case CoreReferenceSemanticJobIDV1.firstFrame: String(localized: "Start frame")
        case CoreReferenceSemanticJobIDV1.lastFrame: String(localized: "End frame")
        case CoreReferenceSemanticJobIDV1.sourceVideo: String(localized: "Prepared source video")
        case CoreReferenceSemanticJobIDV1.audioTiming: String(localized: "Timing audio")
        case CoreReferenceSemanticJobIDV1.voiceReference: String(localized: "Voice reference")
        case CoreReferenceSemanticJobIDV1.styleReference: String(localized: "Style reference")
        case CoreReferenceSemanticJobIDV1.lightingReference: String(localized: "Lighting reference")
        case CoreReferenceSemanticJobIDV1.motionReference: String(localized: "Motion reference")
        default:
            switch medium(path) {
            case .audio: String(localized: "Reference audio")
            case .video: String(localized: "Reference video")
            case .image, nil: String(localized: "Reference image")
            }
        }
    }

    // MARK: Predecessor

    enum Predecessor: Equatable, Sendable {
        case notMade
        case unavailable
        case ready(path: String, sha256: String, range: ProductionInputRange?)
    }

    static func title(_ strategy: RenderReviewV1.PredecessorRecipe.Strategy, shotNumber: Int?) -> String {
        let shot = shotNumber.map { "Shot \($0)" } ?? String(localized: "an unavailable shot")
        return strategy == .frameContinuation ? String(localized: "End frame of \(shot)") : String(localized: "Video of \(shot)")
    }

    static func predecessor(_ recipe: RenderReviewV1.PredecessorRecipe, dataRoot: URL) -> Predecessor {
        let selection = dataRoot.appendingPathComponent(PipelineProductionRenderWriter.selectionPath(recipe.predecessorShotID))
        guard FileManager.default.fileExists(atPath: selection.path) else { return .notMade }
        // Rendering continues only from a selection that runs to the end of its video, and extends only its selected part.
        guard let selected = try? PipelineProductionRenderWriter.requireSelected(shotID: recipe.predecessorShotID, dataRoot: dataRoot),
              let source = try? PipelineProductionRenderWriter.sourceRange(record: selected.record, selection: selected.selection, dataRoot: dataRoot),
              source.endTicks == source.fullDurationTicks else {
            return .unavailable
        }
        switch recipe.strategy {
        case .nativeExtension:
            let range = ProductionInputRange(timebase: .init(ticksPerSecond: source.timebase.ticksPerSecond, fpsNumerator: 1),
                startTicks: source.startTicks, durationTicks: source.endTicks - source.startTicks)
            return .ready(path: selected.record.output.path, sha256: selected.record.output.sha256, range: source.startTicks > 0 ? range : nil)
        case .frameContinuation:
            guard let frame = selected.selection.lastFrame else { return .unavailable }
            return .ready(path: frame.path, sha256: frame.sha256, range: nil)
        }
    }

    /// Reads the approved References once; a file that no longer matches the review names nothing, and its role label stays.
    static func names(in references: [CanonicalArtifactReferenceV1], dataRoot: URL) -> [String: String] {
        func data(_ reference: CanonicalArtifactReferenceV1) -> Data? {
            guard let url = try? ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot),
                  let bytes = try? Data(contentsOf: url), FileDigest.sha256(of: bytes) == reference.sha256 else { return nil }
            return bytes
        }
        guard let bibleReference = references.first(where: { $0.path == PipelineLayout.bibleFile }),
              let bible = data(bibleReference).flatMap({ try? YAMLCoding.decode(Bible.self, from: String(decoding: $0, as: UTF8.self)) }) else {
            return [:]
        }
        let assets = references.filter { $0.role == AssetGraphV1.artifactRole }
            .compactMap { data($0).flatMap { try? AssetGraphCanonicalCodecV1.decodeGraph($0) } }.flatMap(\.assets)
        return names(assets: assets, bible: bible)
    }

    static func names(assets: [AssetGraphNodeV1], bible: Bible) -> [String: String] {
        let canon = ContinuityCanonV1(bible: bible)
        var names: [String: String] = [:], ambiguous = Set<String>()
        for asset in assets where asset.approval == .approved {
            guard let entity = asset.entityID, bible.lookupId(entity) != nil else { continue }
            let name = canon.name(of: entity)
            if let known = names[asset.sha256], known != name { ambiguous.insert(asset.sha256) }
            names[asset.sha256] = name
        }
        return names.filter { !ambiguous.contains($0.key) }
    }

    // MARK: AI review

    /// The page being read while pages are left, afterwards the runner's own stage.
    static func progress(completedPages: Int, pageCount: Int?, stage: String) -> String {
        guard let pageCount, completedPages < pageCount else { return stage }
        return String(localized: "Page \(completedPages + 1) of \(pageCount)")
    }

    static func pages(_ proposal: PipelineRenderReviewRun.Proposal) -> String {
        proposal.remainingPages == proposal.pageCount
            ? (proposal.pageCount == 1 ? String(localized: "1 page to review") : String(localized: "\(proposal.pageCount) pages to review"))
            : String(localized: "\(proposal.remainingPages) of \(proposal.pageCount) pages left")
    }

    static func summary(_ proposal: PipelineRenderReviewRun.Proposal) -> String {
        proposal.pageCount == 1 ? String(localized: "The summary covers this page")
            : String(localized: "The summary covers all \(proposal.pageCount) pages")
    }

    static func billing(_ proposal: PipelineRenderReviewRun.Proposal) -> String {
        proposal.backend == AgentBackend.claudeCode.displayName
            ? String(localized: "Claude plan · price unknown") : String(localized: "Anthropic API key · price unknown")
    }

    /// How to start the review from its unreviewed page; a prepared AI review is started above it.
    static func startHint(_ state: PipelineRenderReviewRun.State, isResume: Bool) -> String {
        let own = String(localized: "To review it yourself, inspect every shot and record your inspection.")
        switch state {
        case .awaitingApproval:
            return (isResume ? String(localized: "Resume review above continues the AI review.")
                : String(localized: "Start review above hands the review to the AI.")) + " " + own
        case .preparing, .running, .stopping:
            return own
        case .idle, .interrupted, .failed, .completed:
            return String(localized: "Start below hands the review to the AI.") + " " + own
        }
    }

    // MARK: Labels

    static func label(_ kind: Finding.Kind) -> String {
        switch kind {
        case .structuralError: String(localized: "Structural error")
        case .unresolved: String(localized: "Unresolved issue")
        case .semanticConcern: String(localized: "Continuity concern")
        case .creativeAdvice: String(localized: "Creative suggestion")
        case .information: String(localized: "Information")
        }
    }

    static func label(_ category: SequenceReviewCategoryV1) -> String {
        switch category {
        case .identity: String(localized: "Identity")
        case .stateAndProps: String(localized: "State and props")
        case .geographyAndScreenDirection: String(localized: "Geography and screen direction")
        case .actionAndTransition: String(localized: "Action and transition")
        case .timingAndPacing: String(localized: "Timing and pacing")
        case .camera: String(localized: "Camera")
        case .visualArtifact: String(localized: "Image quality")
        case .audio: String(localized: "Audio")
        }
    }
}
