import AVFoundation
import ImageIO
import NexGenEngine
import SwiftUI

/// A project image, or one frame of a project video at an exact time, for tiles. The recorded hash decides which bytes it may come from.
enum VideoStill {
    struct Request: Hashable, Sendable {
        let dataRoot: URL
        let path: String
        let sha256: String
        var startValue: Int64 = 0
        var startTimescale: Int32 = 1
        /// The end of the used range; a shorter video cannot supply it.
        var endValue: Int64? = nil

        var isImage: Bool { ProjectMediaExtensions.images.contains((path as NSString).pathExtension.lowercased()) }
        var start: CMTime { CMTime(value: startValue, timescale: startTimescale) }
        var cacheKey: String { "\(sha256)|\(startValue)/\(startTimescale)|\(VideoStill.maximumPixelSize)" }
    }

    struct Loaded: @unchecked Sendable {
        let image: CGImage
        /// Length of the whole video; zero for an image.
        let seconds: Double
        /// Checking the file against its recorded hash.
        let readSeconds: Double
        /// Opening the video and decoding the frame; zero when the frame was cached.
        let decodeSeconds: Double
    }

    /// What a view can show for a request right now.
    struct Shown {
        let picture: FilmTileView.Picture
        let loaded: Loaded?
        /// Why there is no picture although a file is assigned.
        let consequence: String?
    }

    static let maximumPixelSize = 640
    private static let gate = AsyncSemaphore(value: 3)
    private static let digests = FileDigestReadinessCache()

    private final class Entry: @unchecked Sendable {
        let image: CGImage
        let seconds: Double
        init(image: CGImage, seconds: Double) { self.image = image; self.seconds = seconds }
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
            try requireRange(request, seconds: entry.seconds)
            return Loaded(image: entry.image, seconds: entry.seconds, readSeconds: readSeconds, decodeSeconds: 0)
        }
        if request.isImage {
            let bytes = try Data(contentsOf: url)
            guard FileDigest.sha256(of: bytes) == request.sha256 else { throw ToolError("The picture changed while it was read.") }
            let decoding = clock.now
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                  ] as CFDictionary) else { throw ToolError("The picture cannot be opened.") }
            cache.entries.setObject(Entry(image: image, seconds: 0), forKey: key, cost: image.bytesPerRow * image.height)
            return Loaded(image: image, seconds: 0, readSeconds: seconds(began.duration(to: decoding)),
                decodeSeconds: seconds(decoding.duration(to: clock.now)))
        }
        let decoding = clock.now
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard request.startTimescale > 0, request.startValue >= 0, duration.isNumeric, duration.seconds > 0,
              CMTimeCompare(request.start, duration) < 0 else {
            throw ToolError("The video ends before the requested picture.")
        }
        try requireRange(request, seconds: duration.seconds)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // A video may open a moment after zero; its first picture then stands for the start.
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ToolError("This video has no readable picture.")
        }
        let first = try await track.load(.timeRange).start
        let (image, _) = try await generator.image(at: first.isNumeric ? CMTimeMaximum(request.start, first) : request.start)
        _ = try verified(request)
        cache.entries.setObject(Entry(image: image, seconds: duration.seconds), forKey: key, cost: image.bytesPerRow * image.height)
        return Loaded(image: image, seconds: duration.seconds, readSeconds: readSeconds,
            decodeSeconds: seconds(decoding.duration(to: clock.now)))
    }

    private static func requireRange(_ request: Request, seconds: Double) throws {
        guard !request.isImage, let end = request.endValue else { return }
        // Half a millisecond absorbs the rounding between the range's clock and the file's.
        guard end > request.startValue, Double(end) / Double(request.startTimescale) <= seconds + 0.0005 else {
            throw ToolError("The video is shorter than its selected range.")
        }
    }

    private static func verified(_ request: Request) throws -> URL {
        try FileDigest.$readinessCache.withValue(digests) {
            try ProjectLocalFile.requireHash(request.sha256, at: request.path, dataRoot: request.dataRoot)
        }
    }

    private static func seconds(_ duration: Duration) -> Double { duration / .seconds(1) }
}

/// Loads a still once its view is scrolled into view and again when the project changes.
struct VideoStillReader<Content: View>: View {
    typealias Shown = VideoStill.Shown

    let still: VideoStill.Request?
    /// Why the still cannot be shown, when that is known without opening the file.
    var problem: String?
    var probe: String?
    @ViewBuilder let content: (Shown) -> Content
    @Environment(EditorViewModel.self) private var editor
    @State private var visible = false
    @State private var loaded: (request: VideoStill.Request, value: VideoStill.Loaded)?
    @State private var failed: VideoStill.Request?

    private struct LoadKey: Equatable {
        let request: VideoStill.Request?
        let revision: Int
        let visible: Bool
    }

    private var current: Shown {
        if let problem { return Shown(picture: .unavailable, loaded: nil, consequence: problem) }
        guard let still else { return Shown(picture: .missing, loaded: nil, consequence: nil) }
        if failed == still {
            return Shown(picture: .unavailable, loaded: nil, consequence: still.isImage
                ? String(localized: "The picture is missing, changed or cannot be opened. Restore the original file.")
                : String(localized: "The video is missing, changed or cannot be opened. Restore the original file."))
        }
        guard let loaded, loaded.request == still else { return Shown(picture: .loading, loaded: nil, consequence: nil) }
        return Shown(picture: .image(loaded.value.image), loaded: loaded.value, consequence: nil)
    }

    var body: some View {
        let shown = current
        content(shown)
            .onScrollVisibilityChange(threshold: 0.01) { if $0 { visible = true } }
            .task(id: LoadKey(request: still, revision: editor.engineStateRevision, visible: visible)) { if visible { await load() } }
            .background {
                if let probe {
                    AppTheme.Background.clearColor.reviewAcceptanceProbe(probe, state: shown.loaded != nil, text: evidence(shown))
                }
            }
    }

    private func evidence(_ shown: Shown) -> String {
        if shown.consequence != nil { return "unavailable" }
        guard let still else { return "missing" }
        guard let value = shown.loaded else { return "loading" }
        return "\(still.sha256)|\(still.startValue)/\(still.startTimescale)|\(value.image.width)x\(value.image.height)"
            + String(format: "|read=%.4f|decode=%.4f", value.readSeconds, value.decodeSeconds)
    }

    private func load() async {
        guard problem == nil, let still else { return }
        do {
            let value = try await VideoStill.load(still)
            guard !Task.isCancelled else { return }
            loaded = (still, value); failed = nil
        } catch {
            guard !Task.isCancelled else { return }
            loaded = nil; failed = still
        }
    }
}

/// A film tile that shows a video's still.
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
    var problem: String?
    var maxHeight: CGFloat = .infinity
    var probe: String?
    var action: (() -> Void)?

    var body: some View {
        VideoStillReader(still: still, problem: problem, probe: probe) { shown in
            let time = visibleLength(shown)
            let described = shown.consequence.map { details + [$0] } ?? details
            let line: [String?] = [context, title, time]
            control(shown, time: time)
                .help(described.joined(separator: "\n"))
                .accessibilityLabel((line.compactMap { $0 } + described).joined(separator: ", "))
        }
    }

    private func visibleLength(_ shown: VideoStill.Shown) -> String? {
        if problem != nil { return nil }
        return switch length {
        case .hidden: nil
        case .wholeVideo: shown.loaded.flatMap { FilmTileView.duration($0.seconds) }
        case .seconds(let value): FilmTileView.duration(value)
        }
    }

    @ViewBuilder private func control(_ shown: VideoStill.Shown, time: String?) -> some View {
        let face = FilmTileView(title: title, time: time, picture: shown.picture, mark: mark, selected: selected, maxHeight: maxHeight)
        if let action {
            Button(action: action) { face }
                .buttonStyle(FilmTileButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            face.accessibilityElement(children: .ignore)
        }
    }
}
