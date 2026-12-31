import AVFoundation
import NexGenEngine
import SwiftUI

/// One frame of a project video at an exact time, for tiles. The recorded hash decides which bytes it may come from.
enum VideoStill {
    struct Request: Hashable, Sendable {
        let dataRoot: URL
        let path: String
        let sha256: String
        var startValue: Int64 = 0
        var startTimescale: Int32 = 1
        /// The end of the used range; a shorter video cannot supply it.
        var endValue: Int64? = nil

        var start: CMTime { CMTime(value: startValue, timescale: startTimescale) }
        var cacheKey: String { "\(sha256)|\(startValue)/\(startTimescale)|\(VideoStill.maximumPixelSize)" }
    }

    struct Loaded: @unchecked Sendable {
        let image: CGImage
        /// Length of the whole video.
        let seconds: Double
        /// Checking the file against its recorded hash.
        let readSeconds: Double
        /// Opening the video and decoding the frame; zero when the frame was cached.
        let decodeSeconds: Double
    }

    static let maximumPixelSize = 640
    private static let gate = AsyncSemaphore(value: 3)
    private static let digests = FileDigestReadinessCache()

    private final class Entry: @unchecked Sendable {
        let image: CGImage
        let duration: CMTime
        /// The time of the first picture in the video.
        let opening: CMTime
        /// Where the picture track ends; the sound may run longer.
        let pictureEnd: CMTime
        init(image: CGImage, duration: CMTime, opening: CMTime, pictureEnd: CMTime) {
            self.image = image; self.duration = duration; self.opening = opening; self.pictureEnd = pictureEnd
        }
    }

    private final class Cache: @unchecked Sendable {
        let entries = NSCache<NSString, Entry>()
        init() { entries.totalCostLimit = 64 * 1024 * 1024 }
    }
    private static let cache = Cache()

    static func load(_ request: Request) async throws -> Loaded {
        try await gate.wait()
        defer { Task { await gate.signal() } }
        try Task.checkCancellation()
        let work = Task.detached(priority: .utility) { try await read(request) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func read(_ request: Request) async throws -> Loaded {
        let clock = ContinuousClock(), began = clock.now
        let url = try verified(request)
        let readSeconds = seconds(began.duration(to: clock.now))
        let key = request.cacheKey as NSString
        if let entry = cache.entries.object(forKey: key) {
            try requireRange(request, pictureEnd: entry.pictureEnd, opening: entry.opening)
            return Loaded(image: entry.image, seconds: entry.duration.seconds, readSeconds: readSeconds, decodeSeconds: 0)
        }
        let decoding = clock.now
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard request.startTimescale > 0, request.startValue >= 0, duration.isNumeric, duration.seconds > 0,
              CMTimeCompare(request.start, duration) < 0 else {
            throw ToolError("The video ends before the requested picture.")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // A video may open a moment after zero; its first picture then stands for the start.
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ToolError("This video has no readable picture.")
        }
        let pictures = try await track.load(.timeRange)
        let opening = pictures.start.isNumeric ? pictures.start : .zero
        let pictureEnd = pictures.end.isNumeric ? CMTimeMinimum(pictures.end, duration) : duration
        try requireRange(request, pictureEnd: pictureEnd, opening: opening)
        let (image, _) = try await generator.image(at: CMTimeMaximum(request.start, opening))
        _ = try verified(request)
        cache.entries.setObject(Entry(image: image, duration: duration, opening: opening, pictureEnd: pictureEnd), forKey: key, cost: image.bytesPerRow * image.height)
        return Loaded(image: image, seconds: duration.seconds, readSeconds: readSeconds,
            decodeSeconds: seconds(decoding.duration(to: clock.now)))
    }

    private static func requireRange(_ request: Request, pictureEnd: CMTime, opening: CMTime) throws {
        guard let endValue = request.endValue else { return }
        let end = CMTime(value: endValue, timescale: request.startTimescale)
        guard CMTimeCompare(end, request.start) > 0, CMTimeCompare(end, pictureEnd) <= 0, CMTimeCompare(opening, end) < 0 else {
            throw ToolError("The video does not contain its whole selected range.")
        }
    }

    private static func verified(_ request: Request) throws -> URL {
        try FileDigest.$readinessCache.withValue(digests) {
            try ProjectLocalFile.requireHash(request.sha256, at: request.path, dataRoot: request.dataRoot)
        }
    }

    private static func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }
}

/// A film tile that shows a video's still. It holds its picture only while it is in view; the bounded cache serves it when it returns.
struct VideoStillTile: View {
    enum Length {
        case hidden
        case wholeVideo
        case seconds(Double)
    }

    let title: String
    let still: VideoStill.Request?
    var length = Length.wholeVideo
    var mark: FilmTileView.Mark?
    var selected = false
    /// What help and VoiceOver add to the visible line, e.g. status, model and date.
    var details: [String] = []
    /// What VoiceOver reads before the title, e.g. the shot of the tile's group.
    var context: String?
    /// Why the video cannot be shown, when that is known without opening it.
    var problem: String?
    var maxHeight: CGFloat = .infinity
    var probe: String?
    var action: (() -> Void)?
    @Environment(EditorViewModel.self) private var editor
    @State private var held = Held()

    /// What the tile keeps between draws.
    struct Held {
        private(set) var visible = false
        private(set) var loaded: (request: VideoStill.Request, value: VideoStill.Loaded)?
        private(set) var failed: VideoStill.Request?

        mutating func show(_ inView: Bool) {
            visible = inView
            if !inView { release() }
        }

        mutating func release() { loaded = nil }

        /// A picture that arrives after the tile left the view is not kept.
        mutating func finish(_ request: VideoStill.Request, _ value: VideoStill.Loaded?) {
            guard visible else { return }
            loaded = value.map { (request, $0) }
            failed = value == nil ? request : nil
        }
    }

    private struct LoadKey: Equatable {
        let request: VideoStill.Request?
        let revision: Int
        let visible: Bool
    }

    private var current: VideoStill.Loaded? {
        guard problem == nil, let loaded = held.loaded, loaded.request == still else { return nil }
        return loaded.value
    }

    private var consequence: String? {
        if let problem { return problem }
        guard let still, held.failed == still else { return nil }
        return String(localized: "The video is missing, changed or cannot be opened. Restore the original file.")
    }

    private var picture: FilmTileView.Picture {
        if consequence != nil { return .unavailable }
        guard still != nil else { return .missing }
        return current.map { .image($0.image) } ?? .loading
    }

    private var time: String? {
        if problem != nil { return nil }
        return switch length {
        case .hidden: nil
        case .wholeVideo: current.flatMap { FilmTileView.duration($0.seconds) }
        case .seconds(let value): FilmTileView.duration(value)
        }
    }

    var body: some View {
        control
            .help(described.joined(separator: "\n"))
            .accessibilityLabel(spoken.joined(separator: ", "))
            .onScrollVisibilityChange(threshold: 0.01) { held.show($0) }
            // The task starts again when the tile reappears.
            .onDisappear { held.release() }
            .task(id: LoadKey(request: still, revision: editor.engineStateRevision, visible: held.visible)) { if held.visible { await load() } }
            .background {
                if let probe { AppTheme.Background.clearColor.reviewAcceptanceProbe(probe, state: current != nil, text: evidence) }
            }
    }

    private var described: [String] { consequence.map { details + [$0] } ?? details }

    private var spoken: [String] {
        let line: [String?] = [context, title, time]
        return line.compactMap { $0 } + described
    }

    @ViewBuilder private var control: some View {
        let face = FilmTileView(title: title, time: time, picture: picture, mark: mark, selected: selected, maxHeight: maxHeight)
        if let action {
            Button(action: action) { face }
                .buttonStyle(FilmTileButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            face.accessibilityElement(children: .ignore)
        }
    }

    private var evidence: String {
        if consequence != nil { return "unavailable" }
        guard let still else { return "missing" }
        guard let current else { return "loading" }
        return "\(still.sha256)|\(still.startValue)/\(still.startTimescale)|\(current.image.width)x\(current.image.height)"
            + String(format: "|read=%.4f|decode=%.4f", current.readSeconds, current.decodeSeconds)
    }

    private func load() async {
        guard problem == nil, let still else { return }
        do {
            let value = try await VideoStill.load(still)
            guard !Task.isCancelled else { return }
            held.finish(still, value)
        } catch {
            guard !Task.isCancelled else { return }
            held.finish(still, nil)
        }
    }
}
