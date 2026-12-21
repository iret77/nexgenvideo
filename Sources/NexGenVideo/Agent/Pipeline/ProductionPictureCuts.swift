import Foundation
import NexGenEngine

/// One visible change of picture in the edited film. Frames count from the start of the review film.
struct ProductionPictureCut: Codable, Sendable, Equatable, Identifiable {
    let outgoingClipID: String
    let incomingClipID: String
    /// Nil for footage that was added to the timeline without a planned shot.
    let outgoingShotID: String?
    let incomingShotID: String?
    let cutFrame: Int
    /// The frames next to a hard cut; around a fade or dissolve the last and first frame outside it.
    let outgoingFrame: Int
    let incomingFrame: Int

    var id: Int { cutFrame }
}

/// A generated or AI-enhanced shot that the timeline shows flipped horizontally.
struct ProductionMirroredClip: Codable, Sendable, Equatable {
    let clipID: String
    let shotID: String
}

/// Everything a film review has to answer cut by cut.
struct ProductionCutScope: Sendable, Equatable {
    let cuts: [ProductionPictureCut]
    let mirrored: [ProductionMirroredClip]
    let plan: SceneContinuityPlanV1?

    init(cuts: [ProductionPictureCut], mirrored: [ProductionMirroredClip] = [], plan: SceneContinuityPlanV1? = nil) {
        self.cuts = cuts
        self.mirrored = mirrored
        self.plan = plan
    }

    /// `range` is the reviewed output range of the timeline, `shotID` the planned shot a clip shows, if any.
    init(timeline: Timeline, range: Range<Int>, shotID: (Clip) -> String?, generatedShotIDs: Set<String>,
         plan: SceneContinuityPlanV1?) {
        let picture = VisiblePicture(timeline: timeline, shotID: shotID)
        self.init(cuts: picture.cuts(in: range), mirrored: picture.mirrored(in: range, shotIDs: generatedShotIDs), plan: plan)
    }

    /// The planned shot a clip shows. A split or copied clip has a new ID, so its source range names the shot.
    static func shotID(of clip: Clip, sourceSHA256: String?, placements: [ProductionPlanAssemblyProofV1.Placement],
                       assembled: [String: Clip]) -> String? {
        let matching = placements.filter { $0.output.sha256 == sourceSHA256 }
        if let own = matching.first(where: { $0.clipID == clip.id }) { return own.shotID }
        let covering = matching.first { placement in
            guard let original = assembled[placement.clipID] else { return false }
            return clip.trimStartFrame >= original.trimStartFrame
                && clip.trimStartFrame < original.trimStartFrame + original.sourceFramesConsumed
        }
        return (covering ?? (matching.count == 1 ? matching.first : nil))?.shotID
    }
}

/// The picture the audience sees at each frame, without titles and overlays.
private struct VisiblePicture {
    private struct Run {
        let clip: Clip
        let start: Int
        var end: Int
    }

    /// Topmost track first.
    private let tracks: [[Clip]]
    private let shots: [String: String]

    init(timeline: Timeline, shotID: (Clip) -> String?) {
        tracks = timeline.tracks.filter { !$0.hidden }.map { track in
            track.clips.filter { ($0.mediaType == .video || $0.mediaType == .image) && $0.durationFrames > 0 }
        }
        shots = Dictionary(tracks.joined().compactMap { clip in shotID(clip).map { (clip.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    func cuts(in range: Range<Int>) -> [ProductionPictureCut] {
        let runs = runs(in: range)
        return zip(runs, runs.dropFirst()).compactMap { previous, next in
            guard !playsOn(previous, next) else { return nil }
            return ProductionPictureCut(outgoingClipID: previous.clip.id, incomingClipID: next.clip.id,
                outgoingShotID: shots[previous.clip.id], incomingShotID: shots[next.clip.id],
                cutFrame: max(previous.end, min(next.start, next.clip.startFrame)) - range.lowerBound,
                outgoingFrame: previous.end - 1 - range.lowerBound, incomingFrame: next.start - range.lowerBound)
        }
    }

    func mirrored(in range: Range<Int>, shotIDs: Set<String>) -> [ProductionMirroredClip] {
        tracks.joined().filter {
            $0.transform.flipHorizontal && $0.startFrame < range.upperBound && $0.endFrame > range.lowerBound
                && ($0.opacity > 0 || $0.opacityTrack != nil)
        }.sorted { ($0.startFrame, $0.id) < ($1.startFrame, $1.id) }.compactMap { clip in
            shots[clip.id].flatMap { shotIDs.contains($0) ? ProductionMirroredClip(clipID: clip.id, shotID: $0) : nil }
        }
    }

    /// Stretches that steadily show one clip. Fades and dissolves between them belong to no stretch.
    private func runs(in range: Range<Int>) -> [Run] {
        var edges: Set<Int> = [range.lowerBound, range.upperBound]
        for clip in tracks.joined() {
            edges.formUnion([clip.startFrame, clip.startFrame + clip.fadeInFrames, clip.endFrame - clip.fadeOutFrames, clip.endFrame])
            edges.formUnion(clip.opacityTrack?.keyframes.map { clip.startFrame + $0.frame } ?? [])
        }
        let bounds = edges.filter { $0 >= range.lowerBound && $0 <= range.upperBound }.sorted()
        var runs: [Run] = []
        for (start, end) in zip(bounds, bounds.dropFirst()) {
            guard let clip = clip(at: start), self.clip(at: end - 1)?.id == clip.id, isSteady(clip, from: start, to: end - 1) else { continue }
            if let last = runs.last, last.clip.id == clip.id { runs[runs.count - 1].end = end }
            else { runs.append(Run(clip: clip, start: start, end: end)) }
        }
        return runs
    }

    private func clip(at frame: Int) -> Clip? {
        let visible = tracks.compactMap { clips in
            clips.first { $0.contains(timelineFrame: frame) && $0.opacityAt(frame: frame) > 0 }
        }
        return visible.first { shots[$0.id] != nil || fillsFrame($0, at: frame) } ?? visible.first
    }

    private func isSteady(_ clip: Clip, from first: Int, to last: Int) -> Bool {
        [first, last].allSatisfy { clip.opacityAt(frame: $0) == clip.rawOpacityAt(frame: $0) }
            && clip.rawOpacityAt(frame: first) == clip.rawOpacityAt(frame: last)
    }

    /// Added footage replaces the picture only when it covers it. An added image can be transparent, so it never hides a shot.
    private func fillsFrame(_ clip: Clip, at frame: Int) -> Bool {
        let fullOpacity = clip.opacityTrack?.keyframes.map(\.value).max() ?? clip.opacity
        let transform = clip.transformAt(frame: frame)
        guard clip.mediaType == .video, clip.compositing == nil, fullOpacity >= 1, transform.rotation == 0,
              clip.cropAt(frame: frame).isIdentity else { return false }
        let tolerance = 0.001
        let left = transform.topLeft.x, top = transform.topLeft.y
        let right = left + transform.width, bottom = top + transform.height
        return left <= tolerance && top <= tolerance && right >= 1 - tolerance && bottom >= 1 - tolerance
    }

    /// The same picture continues across a split: one shot's still, or its video without a jump in the source.
    private func playsOn(_ previous: Run, _ next: Run) -> Bool {
        let before = previous.clip, after = next.clip
        guard previous.end == next.start, shots[before.id] == shots[after.id], before.mediaRef == after.mediaRef,
              before.transform.flipHorizontal == after.transform.flipHorizontal else { return false }
        if before.mediaType == .image { return true }
        return before.speed == after.speed && after.startFrame == before.endFrame
            && abs(before.trimStartFrame + before.sourceFramesConsumed - after.trimStartFrame) <= 1
    }
}
