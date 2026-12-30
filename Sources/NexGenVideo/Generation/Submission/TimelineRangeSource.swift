import Foundation
import NexGenEngine

/// A timeline range rendered for approval; it enters the media library only once the request is approved.
struct TimelineRangeSource: Sendable {
    let url: URL
    let sha256: String
    let label: String
    let seconds: Double
    let home: URL?
    private let frames: Range<Int>
    private let picture: Picture

    @MainActor
    static func render(startFrame: Int, endFrame: Int, seconds: Double, editor: EditorViewModel) async throws -> TimelineRangeSource {
        let home = editor.workingRoot, frames = startFrame..<endFrame
        let picture = Picture(of: frames, editor: editor)
        let url = try await TimelineRenderer.render(
            timeline: editor.timeline, resolver: editor.mediaResolver,
            startFrame: startFrame, frameCount: endFrame - startFrame,
            shortSide: 360, includeAudio: false
        )
        do {
            let source = TimelineRangeSource(url: url, sha256: try await digest(of: url),
                label: "Timeline source · \(startFrame)–\(endFrame)", seconds: seconds, home: home, frames: frames, picture: picture)
            try source.requireCurrent(editor: editor)
            return source
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static let staleText = "The cut in this timeline range changed. Prepare the request again."

    /// Why the rendered range no longer shows the current cut, nil while it does.
    @MainActor
    func staleReason(editor: EditorViewModel) -> String? {
        guard editor.workingRoot == home, Picture(of: frames, editor: editor) == picture else {
            return Self.staleText
        }
        return nil
    }

    @MainActor
    private func requireCurrent(editor: EditorViewModel) throws {
        if let reason = staleReason(editor: editor) { throw GenerationRequestError.outdated(reason) }
    }

    @MainActor
    func importToLibrary(editor: EditorViewModel) async throws -> MediaAsset {
        try requireCurrent(editor: editor)
        let destination = try editor.prepareWorkingMediaDirectory()
            .appendingPathComponent("timeline-source-" + UUID().uuidString + ".mp4")
        try await Self.copy(url, to: destination, sha256: sha256)
        do {
            try Task.checkCancellation()
            try requireCurrent(editor: editor)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        let asset = MediaAsset(url: destination, type: .video, name: label, duration: seconds,
            originalFilename: label + ".mp4")
        editor.importMediaAsset(asset)
        return asset
    }

    func discard() { try? FileManager.default.removeItem(at: url) }

    @concurrent
    private static func digest(of url: URL) async throws -> String { try FileDigest.sha256(of: url) }

    /// Checks the copy, so a change while copying is caught too.
    @concurrent
    private static func copy(_ source: URL, to destination: URL, sha256: String) async throws {
        guard (try? FileDigest.sha256(of: source)) == sha256 else { throw changed() }
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            guard try FileDigest.sha256(of: destination) == sha256 else { throw changed() }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func changed() -> GenerationRequestError {
        .outdated("The rendered timeline range changed after approval. Prepare the request again.")
    }

    /// Everything the range shows: its visible clips and the files behind them. Sound, markers and other frames stay out.
    struct Picture: Equatable, Sendable {
        private struct File: Equatable, Sendable {
            let url: URL?
            let size: Int?
            let modified: Date?
            let number: Int?
        }

        /// What one clip shows in one frame.
        private struct Look: Equatable, Sendable {
            let sourceFrame: Int
            let opacity: Double
            let transform: Transform
            let crop: Crop
            let effects: [[String: Double]]
        }

        private let timeline: Timeline
        private let looks: [[Look]]
        private let files: [String: File]

        @MainActor
        init(of frames: Range<Int>, editor: EditorViewModel) {
            var visible = editor.timeline
            visible.settingsConfigured = false
            visible.markers = []
            var looks: [[Look]] = []
            visible.tracks = visible.tracks.compactMap { track in
                guard !track.hidden, track.type != .audio else { return nil }
                var value = Track(type: track.type)
                value.id = track.id
                value.clips = track.clips.filter {
                    $0.durationFrames > 0 && $0.startFrame < frames.upperBound && $0.endFrame > frames.lowerBound
                }.map { clip in
                    let shown = max(clip.startFrame, frames.lowerBound)..<min(clip.endFrame, frames.upperBound)
                    looks.append(Self.looks(of: clip, in: shown))
                    return Self.still(clip, in: shown)
                }
                return value.clips.isEmpty ? nil : value
            }
            var files: [String: File] = [:]
            for clip in visible.tracks.flatMap(\.clips) {
                files[clip.mediaRef] = Self.file(editor.mediaResolver.expectedURL(for: clip.mediaRef))
                for effect in clip.effects ?? [] {
                    guard let key = EffectRegistry.descriptor(id: effect.type)?.resourceKey,
                          let path = effect.params[key]?.string else { continue }
                    files["effect " + path] = Self.file(editor.mediaResolver.effectResourceURL(for: path))
                }
            }
            timeline = visible
            self.looks = looks
            self.files = files
        }

        /// The clip cut to the range, without everything `looks` samples per frame.
        private static func still(_ clip: Clip, in shown: Range<Int>) -> Clip {
            var clip = clip
            // Splitting a clip outside the range gives its parts new ids and changes no picture.
            clip.id = ""
            clip.linkGroupId = nil
            clip.startFrame = shown.lowerBound
            clip.durationFrames = shown.count
            clip.trimStartFrame = 0
            clip.trimEndFrame = 0
            clip.speed = 1
            clip.volume = 1
            clip.volumeTrack = nil
            clip.fadeInFrames = 0
            clip.fadeOutFrames = 0
            clip.fadeInInterpolation = .linear
            clip.fadeOutInterpolation = .linear
            clip.opacity = 1
            clip.opacityTrack = nil
            clip.positionTrack = nil
            clip.scaleTrack = nil
            clip.rotationTrack = nil
            clip.crop = Crop()
            clip.cropTrack = nil
            clip.effects = (clip.effects ?? []).filter { $0.type != ClipAnimationEnvelope.effectType }.map { effect in
                var effect = effect
                effect.id = ""
                for key in Array(effect.params.keys) where effect.params[key]?.track?.isActive == true {
                    effect.params[key]?.track = nil
                }
                return effect
            }
            return clip
        }

        private static func looks(of clip: Clip, in shown: Range<Int>) -> [Look] {
            let fades = clip.fadeInFrames > 0 || clip.fadeOutFrames > 0 ? clip.animationEnvelope : nil
            let rate = Double(clip.renderedSourceFrames) / Double(clip.durationFrames)
            let moves = clip.mediaType != .image && clip.mediaType != .text
            let animated = (clip.effects ?? []).map { effect in effect.params.filter { $0.value.track?.isActive == true } }
                .filter { !$0.isEmpty }
            return shown.map { frame in
                let offset = frame - clip.startFrame
                return Look(
                    sourceFrame: moves ? clip.trimStartFrame + Int((Double(offset) * rate).rounded(.down)) : 0,
                    opacity: clip.rawOpacityAt(frame: frame) * (fades?.gain(at: offset) ?? 1),
                    transform: clip.hasTransformAnimation ? clip.transformAt(frame: frame) : clip.transform,
                    crop: clip.cropAt(frame: frame),
                    effects: animated.map { $0.mapValues { $0.resolved(at: offset, default: 0) } }
                )
            }
        }

        private static func file(_ url: URL?) -> File {
            let resolved = url?.standardizedFileURL.resolvingSymlinksInPath()
            let values = resolved.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
            return .init(url: resolved, size: (values?[.size] as? NSNumber)?.intValue, modified: values?[.modificationDate] as? Date,
                number: (values?[.systemFileNumber] as? NSNumber)?.intValue)
        }
    }
}
