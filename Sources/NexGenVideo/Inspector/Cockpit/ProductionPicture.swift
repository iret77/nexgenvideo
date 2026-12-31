import ImageIO
import NexGenEngine
import SwiftUI

/// A picture bound to exact project bytes: an image, or the still at the exact start of a video range.
struct ProductionPicture: Equatable, Sendable {
    let root: URL
    let path: String
    let sha256: String
    /// The selected range of a video; its still is the first frame of this range.
    var range: ProductionInputRange? = nil

    var isImage: Bool { ProjectMediaExtensions.images.contains((path as NSString).pathExtension.lowercased()) }
}

/// Reads and decodes pictures off the main thread. Every load checks the file's current bytes before a decoded picture is reused.
enum ProductionPictureLoader {
    static let tilePixels = 640
    static let previewPixels = 1280

    struct Loaded: @unchecked Sendable {
        let image: CGImage
        /// Checking and reading the file.
        let readSeconds: Double
        /// Decoding the picture; zero when the decoded picture was reused.
        let decodeSeconds: Double
    }

    private final class Cache: @unchecked Sendable {
        let images = NSCache<NSString, CGImage>()
        init() { images.totalCostLimit = 64 * 1024 * 1024 }
    }

    private static let cache = Cache()
    private static let gate = AsyncSemaphore(value: 3)
    /// File digests by file identity, size and change time, so an unchanged file is hashed once.
    private static let digests = FileDigestReadinessCache()

    static func withCachedDigests<T>(_ body: () throws -> T) rethrows -> T {
        try FileDigest.$readinessCache.withValue(digests, operation: body)
    }

    static func load(_ picture: ProductionPicture, maxPixels: Int) async throws -> Loaded {
        guard picture.isImage else {
            let still = try await VideoStill.load(.init(dataRoot: picture.root, path: picture.path, sha256: picture.sha256,
                startValue: picture.range?.startTicks ?? 0, startTimescale: picture.range.map { Int32(exactly: $0.timebase.ticksPerSecond) ?? 0 } ?? 1,
                endValue: picture.range.map { $0.startTicks + $0.durationTicks }))
            return Loaded(image: still.image, readSeconds: still.readSeconds, decodeSeconds: still.decodeSeconds)
        }
        try await gate.wait()
        defer { Task { await gate.signal() } }
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) { try read(picture, maxPixels: maxPixels) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func read(_ picture: ProductionPicture, maxPixels: Int) throws -> Loaded {
        let clock = ContinuousClock(), began = clock.now
        let url = try withCachedDigests { try ProjectLocalFile.requireHash(picture.sha256, at: picture.path, dataRoot: picture.root) }
        let key = "\(picture.sha256)|\(maxPixels)" as NSString
        if let image = cache.images.object(forKey: key) {
            return Loaded(image: image, readSeconds: (clock.now - began) / .seconds(1), decodeSeconds: 0)
        }
        let bytes = try Data(contentsOf: url)
        guard FileDigest.sha256(of: bytes) == picture.sha256 else { throw ToolError("The picture changed while it was read.") }
        let decoding = clock.now
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { throw ToolError("The picture cannot be opened.") }
        cache.images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return Loaded(image: image, readSeconds: (decoding - began) / .seconds(1), decodeSeconds: (clock.now - decoding) / .seconds(1))
    }
}

/// What an item has to show for a picture.
enum ProductionPictureContent: Equatable, Sendable {
    case picture(ProductionPicture)
    /// Nothing is assigned yet: a calm placeholder.
    case missing
    /// Something is assigned but cannot be shown.
    case unavailable
}

/// Loads an item's picture for the face it is shown in, once that face is scrolled into view and again when the project changes.
/// The face never gets an earlier picture than the one it was given.
struct ProductionPictureView<Face: View>: View {
    let content: ProductionPictureContent
    var maxPixels = ProductionPictureLoader.tilePixels
    /// Reports what is really on screen: the hash and size of the decoded picture.
    var probe: String?
    @ViewBuilder let face: (FilmTileView.Picture) -> Face
    @Environment(EditorViewModel.self) private var editor
    @State private var visible = false
    @State private var loaded: (picture: ProductionPicture, value: ProductionPictureLoader.Loaded)?
    @State private var failed: ProductionPicture?

    private struct LoadKey: Equatable {
        let content: ProductionPictureContent
        let revision: Int
        let visible: Bool
    }

    private var current: ProductionPictureLoader.Loaded? {
        guard case .picture(let picture) = content, let loaded, loaded.picture == picture else { return nil }
        return loaded.value
    }

    private var picture: FilmTileView.Picture {
        switch content {
        case .missing: return .missing
        case .unavailable: return .unavailable
        case .picture(let value):
            if failed == value { return .unavailable }
            return current.map { .image($0.image) } ?? .loading
        }
    }

    private var evidence: String {
        switch picture {
        case .missing: return "missing"
        case .unavailable: return "unavailable"
        case .loading: return "loading"
        case .image(let image):
            guard case .picture(let value) = content, let current else { return "loading" }
            return "\(value.sha256)|\(value.range?.startTicks ?? 0)/\(value.range?.timebase.ticksPerSecond ?? 1)|\(image.width)x\(image.height)"
                + String(format: "|read=%.4f|decode=%.4f", current.readSeconds, current.decodeSeconds)
        }
    }

    var body: some View {
        face(picture)
            .onScrollVisibilityChange(threshold: 0.01) { if $0 { visible = true } }
            .task(id: LoadKey(content: content, revision: editor.engineStateRevision, visible: visible)) { if visible { await load() } }
            .background {
                if let probe { AppTheme.Background.clearColor.reviewAcceptanceProbe(probe, state: current != nil && failed == nil, text: evidence) }
            }
    }

    private func load() async {
        guard case .picture(let picture) = content else { return }
        do {
            let value = try await ProductionPictureLoader.load(picture, maxPixels: maxPixels)
            guard !Task.isCancelled else { return }
            loaded = (picture, value); failed = nil
        } catch {
            guard !Task.isCancelled else { return }
            loaded = nil; failed = picture
        }
    }
}

/// Opens a picture in the image viewer by click, Return or Space and takes the keyboard focus back when the viewer closes.
struct ProductionPictureOpenButton<Label: View>: View {
    let image: ProductionImage
    let backLabel: String
    let probe: String
    /// The images the viewer can step through; only this one when empty.
    var images: [ProductionImage] = []
    /// What help and VoiceOver say; by default the action and the image's title.
    var description: String?
    @ViewBuilder let label: () -> Label
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.productionImagePresenter) private var present
    @FocusState private var focused: Bool
    @State private var focusIdentity = UUID()

    var body: some View {
        Button(action: open) {
            label().contentShape(Rectangle()).modifier(ControlKeyboardFocusRing(radius: AppTheme.Radius.sm))
        }
        .buttonStyle(.plain)
        // One Tab stop: with keyboard navigation the button would be a second one.
        .focusable(false)
        .focusable().focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.space, .return]) { _ in open(); return .handled }
        .modifier(ImageViewerFocusReturn(focused: focused, identity: focusIdentity) { focused = true })
        .accessibilityLabel(description ?? "Show \(image.title) large")
        .help(description ?? "Show \(image.title) large")
        .reviewAcceptanceProbe(probe, text: image.path)
    }

    private func open() {
        focused = true
        editor.openPicture(image, among: images, backLabel: backLabel, returningFocusTo: focusIdentity, presenter: present)
    }
}

/// Registers a focused control with the image viewer and gives it the focus back when the viewer closes.
struct ImageViewerFocusReturn: ViewModifier {
    let focused: Bool
    let identity: UUID
    let focus: () -> Void
    @Environment(EditorViewModel.self) private var editor

    func body(content: Content) -> some View {
        content
            .onChange(of: focused) { _, value in
                if value { editor.focusedImageThumbnail = identity }
                else if editor.focusedImageThumbnail == identity { editor.focusedImageThumbnail = nil }
            }
            .onDisappear { if editor.focusedImageThumbnail == identity { editor.focusedImageThumbnail = nil } }
            .onChange(of: editor.requestedImageThumbnailFocus) { _, value in
                if value == identity { focus(); editor.requestedImageThumbnailFocus = nil }
            }
    }
}

extension EditorViewModel {
    /// Shows a picture large, with the images to step through if there are any: in the sheet it belongs to, otherwise in the workspace.
    func openPicture(_ image: ProductionImage, among images: [ProductionImage] = [], backLabel: String, returningFocusTo identity: UUID,
                     presenter: (@MainActor ([ProductionImage], String, String) -> Void)?) {
        focusedImageThumbnail = identity
        let shown = images.isEmpty ? [image] : images
        if let presenter { presenter(shown, image.id, backLabel) }
        else { showProductionImages(shown, selectedID: image.id, backLabel: backLabel) }
    }
}
