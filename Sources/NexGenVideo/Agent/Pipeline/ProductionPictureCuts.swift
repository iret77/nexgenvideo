import CoreGraphics
import Foundation
import ImageIO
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
    /// Both sides show the same planned shot, so the scene plan has no boundary for this cut.
    var isInsideShot: Bool { outgoingShotID != nil && outgoingShotID == incomingShotID }
}

/// A generated or AI-enhanced shot that the timeline shows flipped horizontally.
struct ProductionMirroredClip: Codable, Sendable, Equatable {
    let clipID: String
    let shotID: String
}

/// A required result of a selected take that the edited film no longer shows.
struct ProductionLostResult: Sendable, Equatable {
    let shotID: String
    let shotNumber: Int
    let problem: String

    var message: String { String(localized: "Shot \(shotNumber): \(problem)") }

    /// The placements whose take the film still has to show. A visible clip that now plays other footage, such as an
    /// upscaled take, replaces its take; a deleted clip or a hidden track does not.
    static func expected(_ placements: [ProductionPlanAssemblyProofV1.Placement], timeline: Timeline,
                         sourceSHA256: (Clip) -> String?) -> [ProductionPlanAssemblyProofV1.Placement] {
        let visible = timeline.tracks.filter { !$0.hidden }.flatMap(\.clips)
        return placements.filter { placement in
            guard let clip = visible.first(where: { $0.id == placement.clipID }) else { return true }
            return sourceSHA256(clip) == placement.output.sha256
        }
    }

    /// `used` holds the source seconds of every planned shot on the timeline, over all of its clips. A shot without
    /// an entry is not in the film.
    static func find(used: [String: [Range<Double>]], placements: [ProductionPlanAssemblyProofV1.Placement], shotIDs: [String],
                     fps: Int, dataRoot: URL) throws -> [Self] {
        let required = try TakeReview.requiredResults(dataRoot: dataRoot)
        return try placements.compactMap { placement -> Self? in
            guard let takeID = placement.takeID, let index = shotIDs.firstIndex(of: placement.shotID) else { return nil }
            let source = used[placement.shotID] ?? []
            let take = try PipelineRenderTakeStore.take(id: takeID, dataRoot: dataRoot)
            let review = try TakeReview.recorded(take: take, dataRoot: dataRoot)?.checked(against: required(take.shotID))
            return TakeReview.rangeProblem(review: review, usedSeconds: source, frameSeconds: 1 / Double(fps))
                .map { Self(shotID: placement.shotID, shotNumber: index + 1, problem: $0) }
        }
    }
}

/// Everything a film review has to answer cut by cut.
struct ProductionCutScope: Sendable, Equatable {
    let cuts: [ProductionPictureCut]
    var mirrored: [ProductionMirroredClip] = []
    var lostResults: [ProductionLostResult] = []
    var plan: SceneContinuityPlanV1?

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
struct ProductionVisiblePicture: Sendable, Equatable {
    /// Successive frames that show one clip.
    private struct Piece {
        let clip: Clip
        let start: Int
        var end: Int
    }

    /// One picture between two changes, from its first to its last frame outside a fade or dissolve.
    private struct Run {
        let pieces: [Piece]
        let start: Int
        let end: Int

        func clip(at frame: Int) -> Clip { (pieces.last { $0.start <= frame } ?? pieces[0]).clip }
    }

    /// Topmost track first.
    private let tracks: [[Clip]]
    private let shots: [String: String]
    private let opaqueImages: Set<String>
    private let canvas: CGSize

    /// `shotID` names the planned shot a clip shows, if any; `isOpaqueImage` is asked only for added images.
    init(timeline: Timeline, shotID: (Clip) -> String?, isOpaqueImage: (Clip) -> Bool) {
        tracks = timeline.tracks.filter { !$0.hidden }.map { track in
            track.clips.filter { ($0.mediaType == .video || $0.mediaType == .image) && $0.durationFrames > 0 }
        }
        var shots: [String: String] = [:]
        var opaqueImages: Set<String> = []
        for clip in tracks.joined() {
            if let shot = shotID(clip) { shots[clip.id] = shot }
            else if clip.mediaType == .image, isOpaqueImage(clip) { opaqueImages.insert(clip.id) }
        }
        self.shots = shots
        self.opaqueImages = opaqueImages
        canvas = CGSize(width: timeline.width, height: timeline.height)
    }

    /// Whether an added image hides what lies below it. Up to a tenth of transparency still reads as a full picture.
    static func isOpaqueImage(at url: URL) -> Bool {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256]
        let solid: [CGImageAlphaInfo] = [.none, .noneSkipFirst, .noneSkipLast]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !solid.contains(image.alphaInfo) else { return true }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return true }
        let alpha = stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
        return Double(alpha) >= 0.9 * 255 * Double(width * height)
    }

    /// The source frames of every planned shot that reach the screen, over all of its clips. A shot whose clips are
    /// completely covered has an empty entry.
    func usedSource(in range: Range<Int>) -> [String: [Range<Double>]] {
        var used: [String: [(start: Int, source: Range<Double>)]] = [:]
        var above: [Clip] = []
        for clips in tracks {
            for clip in clips {
                guard let shot = shots[clip.id] else { continue }
                let frames = clip.startFrame..<max(clip.startFrame, clip.endFrame)
                let covers = above.filter { $0.startFrame < clip.endFrame && $0.endFrame > clip.startFrame }
                // The composition spreads exactly these source frames over the clip.
                let rate = Double(clip.renderedSourceFrames) / Double(clip.durationFrames)
                for seen in frames.clamped(to: range).split(whereSeparator: { !isSeen(clip, under: covers, at: $0) }) {
                    let first = Double(clip.trimStartFrame) + Double(seen.lowerBound - clip.startFrame) * rate
                    used[shot, default: []].append((seen.lowerBound, first..<(first + Double(seen.count) * rate)))
                }
            }
            above += clips.filter(isOpaquePicture)
        }
        return Dictionary(shots.values.map { shot in
            (shot, (used[shot] ?? []).sorted { $0.start < $1.start }.map(\.source))
        }, uniquingKeysWith: { first, _ in first })
    }

    private func isSeen(_ clip: Clip, under covers: [Clip], at frame: Int) -> Bool {
        (clip.opacityAt(frame: frame) > 0 || isFadeEdge(clip, at: frame))
            && PipelineProductionSequenceReviewStore.isUncovered(clip, under: covers, at: frame, canvas: canvas)
    }

    /// The first or last frame of a clip where its own fade reaches zero. It belongs to the shown picture; every other
    /// frame without opacity shows nothing.
    private func isFadeEdge(_ clip: Clip, at frame: Int) -> Bool {
        let step = frame == clip.startFrame ? 1 : -1
        guard frame == clip.startFrame || frame == clip.endFrame - 1, clip.contains(timelineFrame: frame + step) else { return false }
        let next = clip.opacityAt(frame: frame + step)
        return next > 0 && (clip.rawOpacityAt(frame: frame) > 0 || clip.opacityAt(frame: frame + 2 * step) > next)
    }

    /// The planned shots seen at a timeline frame, down to the first layer that hides everything below it.
    func shotIDs(at frame: Int) -> Set<String> {
        var shown: Set<String> = []
        for clips in tracks {
            guard let clip = clips.first(where: { $0.contains(timelineFrame: frame) }), clip.opacityAt(frame: frame) > 0,
                  isInPicture(clip, at: frame) else { continue }
            if let shot = shots[clip.id] { shown.insert(shot) }
            if hidesLayersBelow(clip, at: frame) { break }
        }
        return shown
    }

    func cuts(in range: Range<Int>) -> [ProductionPictureCut] {
        let runs = runs(in: range)
        return zip(runs, runs.dropFirst()).map { previous, next in
            let outgoing = previous.clip(at: previous.end - 1), incoming = next.clip(at: next.start)
            return ProductionPictureCut(outgoingClipID: outgoing.id, incomingClipID: incoming.id,
                outgoingShotID: shots[outgoing.id], incomingShotID: shots[incoming.id],
                cutFrame: max(previous.end, min(next.start, next.pieces[0].clip.startFrame)) - range.lowerBound,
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

    /// Every shown picture has exactly one run, so no change of picture can be missing between two of them.
    private func runs(in range: Range<Int>) -> [Run] {
        let bounds = bounds(in: range)
        let stretches = zip(bounds, bounds.dropFirst()).filter { $0.1 - $0.0 > 1 }
        let pieces = self.pieces(in: range)
        var groups: [[Piece]] = []
        for piece in pieces {
            if let last = groups.last?.last, carriesOn(last, piece) { groups[groups.count - 1].append(piece) }
            else { groups.append([piece]) }
        }
        var before: Piece?
        return groups.enumerated().map { index, group -> Run in
            let first = group[0], last = group[group.count - 1]
            defer { before = last }
            let steady = group.flatMap { piece in
                stretches.filter { $0.0 >= piece.start && $0.1 <= piece.end && isSteady(piece.clip, from: $0.0, to: $0.1 - 1) }
            }
            let fullest = fullestFrame(group)
            let startsHard = first.start == range.lowerBound || entersHard(first, after: before)
            let endsHard = last.end == range.upperBound || leavesHard(last, before: index + 1 < groups.count ? groups[index + 1][0] : nil)
            return Run(pieces: group, start: startsHard ? first.start : steady.first?.0 ?? fullest,
                end: endsHard ? last.end : steady.last?.1 ?? fullest + 1)
        }
    }

    private func pieces(in range: Range<Int>) -> [Piece] {
        var pieces: [Piece] = []
        for frame in range {
            guard let clip = self.clip(at: frame) else { continue }
            if let last = pieces.last, last.clip.id == clip.id, last.end == frame { pieces[pieces.count - 1].end = frame + 1 }
            else { pieces.append(Piece(clip: clip, start: frame, end: frame + 1)) }
        }
        return pieces
    }

    /// The frame of a picture that never holds still at which it is shown most fully, nearest to its middle.
    private func fullestFrame(_ group: [Piece]) -> Int {
        let middle = (group[0].start + group[group.count - 1].end) / 2
        var best = (frame: group[0].start, opacity: -1.0)
        for piece in group {
            for frame in piece.start..<piece.end {
                let opacity = piece.clip.opacityAt(frame: frame)
                if opacity > best.opacity || (opacity == best.opacity && abs(frame - middle) < abs(best.frame - middle)) {
                    best = (frame, opacity)
                }
            }
        }
        return best.frame
    }

    /// Whether the picture is there at once, whatever its animation does next, and does not fade or slide in.
    private func entersHard(_ piece: Piece, after previous: Piece?) -> Bool {
        let clip = piece.clip, start = piece.start
        guard jumps(clip, at: start, next: start + 1, in: piece) else { return false }
        guard isShown(clip, at: start - 1) else { return true }
        // It was there before: it slid in, grew over the picture below it, or lay below a picture that is gone now.
        return isInPicture(clip, at: start - 1) && !(previous.map { isShown($0.clip, at: start) && isInPicture($0.clip, at: start) } ?? false)
    }

    /// Whether the picture ends at once and is not faded, dissolved or moved away.
    private func leavesHard(_ piece: Piece, before next: Piece?) -> Bool {
        let clip = piece.clip, end = piece.end
        guard isShown(clip, at: end) else { return jumps(clip, at: end - 1, next: end - 2, in: piece) }
        guard isInPicture(clip, at: end), let next, next.start == end else { return false }
        return entersHard(next, after: piece)
    }

    /// Opacity at the edge of a picture far above what its own animation changes in one frame is a jump, not a fade.
    private func jumps(_ clip: Clip, at frame: Int, next: Int, in piece: Piece) -> Bool {
        guard next >= piece.start, next < piece.end else { return true }
        let opacity = clip.opacityAt(frame: frame)
        return opacity > 4 * abs(clip.opacityAt(frame: next) - opacity)
    }

    private func isShown(_ clip: Clip, at frame: Int) -> Bool {
        clip.contains(timelineFrame: frame) && clip.opacityAt(frame: frame) > 0
    }

    /// Every frame at which a clip, one of its fades or one of its animations starts or ends.
    private func bounds(in range: Range<Int>) -> [Int] {
        var edges: Set<Int> = [range.lowerBound, range.upperBound]
        for clip in tracks.joined() {
            edges.formUnion([clip.startFrame, clip.startFrame + clip.fadeInFrames, clip.endFrame - clip.fadeOutFrames, clip.endFrame])
            var keys = clip.opacityTrack?.keyframes.map(\.frame) ?? []
            keys += (clip.positionTrack?.keyframes.map(\.frame) ?? []) + (clip.scaleTrack?.keyframes.map(\.frame) ?? [])
            keys += (clip.rotationTrack?.keyframes.map(\.frame) ?? []) + (clip.cropTrack?.keyframes.map(\.frame) ?? [])
            edges.formUnion(keys.filter { $0 >= 0 && $0 <= clip.durationFrames }.map { clip.startFrame + $0 })
        }
        return edges.filter { $0 >= range.lowerBound && $0 <= range.upperBound }.sorted()
    }

    private func clip(at frame: Int) -> Clip? {
        let visible = tracks.compactMap { clips in
            clips.first { $0.contains(timelineFrame: frame) && $0.opacityAt(frame: frame) > 0 && isInPicture($0, at: frame) }
        }
        return visible.first { shots[$0.id] != nil || fillsFrame($0, at: frame) } ?? visible.first
    }

    private func isInPicture(_ clip: Clip, at frame: Int) -> Bool {
        PipelineProductionSequenceReviewStore.PictureArea(clip, at: frame, canvas: canvas).area > 1
    }

    private func isSteady(_ clip: Clip, from first: Int, to last: Int) -> Bool {
        [first, last].allSatisfy { clip.opacityAt(frame: $0) == clip.rawOpacityAt(frame: $0) }
            && clip.rawOpacityAt(frame: first) == clip.rawOpacityAt(frame: last)
    }

    private func hidesLayersBelow(_ clip: Clip, at frame: Int) -> Bool {
        clip.opacityAt(frame: frame) >= 1 && fillsFrame(clip, at: frame)
    }

    /// A picture without transparency of its own; a keyed or blended layer shows what lies below it.
    private func isOpaquePicture(_ clip: Clip) -> Bool {
        (clip.mediaType == .video || shots[clip.id] != nil || opaqueImages.contains(clip.id)) && clip.compositing == nil
            && !(clip.effects ?? []).contains { $0.enabled && $0.type == "key.chroma" }
    }

    /// Added footage replaces the picture only when it covers it.
    private func fillsFrame(_ clip: Clip, at frame: Int) -> Bool {
        let fullOpacity = clip.opacityTrack?.keyframes.map(\.value).max() ?? clip.opacity
        guard isOpaquePicture(clip), fullOpacity >= 1 else { return false }
        return PipelineProductionSequenceReviewStore.PictureArea.fills(clip, at: frame, canvas: canvas)
    }

    /// The same picture continues after a moment without any, or across a split, also where a fade reaches zero at it.
    private func carriesOn(_ previous: Piece, _ next: Piece) -> Bool {
        if previous.clip.id == next.clip.id { return true }
        if previous.end == next.start { return continues(previous.clip, into: next.clip, at: next.start) }
        return previous.clip.endFrame == next.clip.startFrame && continues(previous.clip, into: next.clip, at: next.clip.startFrame)
    }

    /// One shot's still, or its video without a jump in the source.
    private func continues(_ before: Clip, into after: Clip, at frame: Int) -> Bool {
        guard shots[before.id] == shots[after.id], before.mediaRef == after.mediaRef,
              keepsFraming(before, after, at: frame) else { return false }
        if before.mediaType == .image { return true }
        return before.speed == after.speed && after.startFrame == before.endFrame
            && abs(before.trimStartFrame + before.sourceFramesConsumed - after.trimStartFrame) <= 1
    }

    /// No jump in size, position, rotation, flip, crop or opacity. The halves of an untouched split carry the same
    /// animation on, so they agree at the split frame.
    private func keepsFraming(_ before: Clip, _ after: Clip, at frame: Int) -> Bool {
        func framing(_ clip: Clip) -> [Double] {
            let transform = clip.transformAt(frame: frame), crop = clip.cropAt(frame: frame)
            return [transform.centerX, transform.centerY, transform.width, transform.height, transform.rotation / 360,
                    crop.left, crop.top, crop.right, crop.bottom, clip.rawOpacityAt(frame: frame)]
        }
        return before.transform.flipHorizontal == after.transform.flipHorizontal
            && before.transform.flipVertical == after.transform.flipVertical
            && zip(framing(before), framing(after)).allSatisfy { abs($0 - $1) <= 0.002 }
    }
}
