import AVFoundation
import AppKit
import NexGenEngine
import SwiftUI

/// Why a file that should be ready cannot be shown.
enum MediaPictureFailure: Equatable, Sendable {
    case missing
    case unreadable(String)

    static let unsupported = Self.unreadable("The file may be corrupt or in an unsupported format.")
}

/// The item's picture, or its state in the same place.
struct MediaInspectorPicture: View {
    let asset: MediaAsset
    let state: MediaInspectorState
    let loss: MediaInspectorLoss?
    let fail: (MediaPictureFailure) -> Void

    var body: some View {
        if let line = state.line(loss: loss) {
            VStack(spacing: AppTheme.Spacing.sm) {
                switch state {
                case .working:
                    PhaseWorkingIndicator()
                default:
                    Image(systemName: state.isProblem ? StoryboardBoardPresentation.unavailableSymbol : asset.type.sfSymbolName)
                        .interfaceFont(size: AppTheme.Typography.section)
                        .foregroundStyle(state.isProblem && loss != nil ? AppTheme.Status.errorColor : AppTheme.Text.secondaryColor)
                        .accessibilityHidden(true)
                }
                Text(line)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(AppTheme.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: AppTheme.ComponentSize.mediaStateMinHeight)
            .background(AppTheme.Background.prominentColor)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .accessibilityElement(children: .combine)
            .reviewAcceptanceProbe("media.asset.state", state: state.isProblem && loss != nil, text: line)
        } else {
            switch asset.type {
            case .image: MediaInspectorImagePreview(asset: asset, fail: fail)
            case .video: MediaInspectorVideoPreview(asset: asset, fail: fail)
            case .audio: MediaInspectorAudioPreview(asset: asset, fail: fail)
            case .lottie: MediaInspectorStillFrame(still: asset.thumbnail.map { Image(nsImage: $0) }, aspect: asset.sourceAspect)
            case .text, .subtitle, .document: EmptyView()
            }
        }
    }
}

private extension MediaAsset {
    var sourceAspect: CGFloat {
        guard let sourceWidth, let sourceHeight, sourceWidth > 0, sourceHeight > 0 else { return 16.0 / 9.0 }
        return CGFloat(sourceWidth) / CGFloat(sourceHeight)
    }
}

struct MediaInspectorImagePreview: View {
    let asset: MediaAsset
    let fail: (MediaPictureFailure) -> Void
    @Environment(EditorViewModel.self) private var editor
    @State private var loaded: ProductionImage?

    var body: some View {
        Group {
            if let loaded {
                ProductionImageThumbnail(image: loaded, backLabel: editor.workspaceFocus.label, fitsColumn: true, showsLabel: false,
                    enlargeProbe: "media.image.enlarge")
                    .reviewAcceptanceProbe("media.image.preview", text: asset.id)
            } else {
                MediaInspectorStillFrame(still: nil, aspect: asset.sourceAspect, loading: true)
            }
        }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(asset.id):\(asset.url.path)") {
            loaded = nil
            let home = editor.workingRoot, url = asset.url, id = asset.id
            guard let image = editor.mediaViewerImage(asset) else {
                fail(.unreadable("Open this image in its project to see it."))
                return
            }
            let result = await Task.detached(priority: .utility) { Self.revision(image) }.value
            guard !Task.isCancelled, editor.workingRoot == home, asset.id == id, asset.url == url else { return }
            switch result {
            case .success(let sha256):
                loaded = .init(id: id, home: image.home, root: image.root, path: image.path, title: image.title, group: id,
                    sha256: sha256, object: .mediaAsset(id))
            case .failure(let failure):
                fail(failure.reason)
            }
        }
    }

    private struct Unavailable: Error { let reason: MediaPictureFailure }

    private nonisolated static func revision(_ image: ProductionImage) -> Result<String, Unavailable> {
        do {
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve(image.path, dataRoot: image.root))
            guard NSImage(data: bytes) != nil else { return .failure(.init(reason: .unsupported)) }
            return .success(FileDigest.sha256(of: bytes))
        } catch ProjectLocalFileError.missingOrNonRegularFile(_) {
            return .failure(.init(reason: .missing))
        } catch {
            return .failure(.init(reason: .unreadable(error.localizedDescription)))
        }
    }
}

/// A frame at column width with a bounded height, never cropped.
private struct MediaInspectorStillFrame: View {
    let still: Image?
    let aspect: CGFloat
    var loading = false
    @State private var width: CGFloat = AppTheme.ComponentSize.sheetTileMinWidth

    var body: some View {
        ZStack {
            AppTheme.Background.previewCanvasColor
            if let still {
                still.resizable().aspectRatio(contentMode: .fit)
            } else if loading {
                PhaseWorkingIndicator()
            } else {
                Text("No still yet")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .reviewAcceptanceProbe("media.asset.still.missing", text: "No still yet")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: min(AppTheme.Layout.inputPreviewMaxHeight, width / max(aspect, 0.01)))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private enum MediaPlayback {
    static func failure(_ url: URL) async -> MediaPictureFailure? {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let playable = (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
        return playable ? nil : .unsupported
    }
}

private struct MediaInspectorVideoPreview: View {
    let asset: MediaAsset
    let fail: (MediaPictureFailure) -> Void
    @Environment(EditorViewModel.self) private var editor
    @State private var still: CGImage?
    @State private var loading = true
    @State private var player: AVPlayer?
    @State private var width: CGFloat = AppTheme.ComponentSize.sheetTileMinWidth

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let player {
                NativeVideoPlayer(player: player)
                    .frame(maxWidth: .infinity)
                    .frame(height: min(AppTheme.Layout.inputPreviewMaxHeight, width / asset.sourceAspect))
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    .reviewAcceptanceProbe("media.video.player", text: asset.id)
            } else {
                Button(action: play) {
                    MediaInspectorStillFrame(still: still.map { Image(decorative: $0, scale: 1) }, aspect: asset.sourceAspect, loading: loading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(asset.libraryDisplayName)")
                .reviewAcceptanceProbe("media.video.still", state: still != nil, text: asset.id)
                Button("Play video", action: play)
                    .buttonStyle(InlineActionButtonStyle())
                    .reviewAcceptanceProbe("media.video.play")
            }
        }
        .task(id: asset.url) {
            stop()
            still = nil; loading = true
            let url = asset.url
            if let failure = await MediaPlayback.failure(url) {
                if !Task.isCancelled { fail(failure) }
                return
            }
            let frame = try? await ProductionSourceVideoPreview.thumbnail(source: AVURLAsset(url: url), range: nil)
            guard !Task.isCancelled, asset.url == url else { return }
            still = frame; loading = false
        }
        .onChange(of: editor.isPlaying) { _, playing in if playing { stop() } }
        .onDisappear(perform: stop)
    }

    private func play() {
        editor.pause()
        let player = AVPlayer(url: asset.url)
        self.player = player
        player.play()
    }

    private func stop() {
        player?.pause()
        player = nil
    }
}

private struct MediaInspectorAudioPreview: View {
    let asset: MediaAsset
    let fail: (MediaPictureFailure) -> Void
    @Environment(EditorViewModel.self) private var editor
    @State private var samples: [Float]?
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let samples {
                AnalysisWaveformTimeline(samples: samples, showsCaption: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Waveform of \(asset.libraryDisplayName)")
                    .reviewAcceptanceProbe("media.audio.waveform", state: !samples.isEmpty, text: asset.id)
            } else {
                PhaseWorkingIndicator()
                    .frame(maxWidth: .infinity, minHeight: AppTheme.ComponentSize.packSurfaceRowHeight)
            }
            Button(player == nil ? "Play audio" : "Stop audio") { player == nil ? play() : stop() }
                .buttonStyle(InlineActionButtonStyle())
                .reviewAcceptanceProbe("media.audio.play", text: player == nil ? "stopped" : "playing")
            if let origin = asset.origin {
                let source = "From \(origin.sourceFilename) · \(origin.audioTrackLabel)"
                Text(source)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("media.audio.source", text: source)
            }
        }
        .task(id: asset.url) {
            stop()
            samples = nil
            let url = asset.url
            if let failure = await MediaPlayback.failure(url) {
                if !Task.isCancelled { fail(failure) }
                return
            }
            let loaded = await MediaVisualCache.loadOrGenerateWaveform(url: url)
            guard !Task.isCancelled, asset.url == url else { return }
            samples = loaded ?? []
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notification in
            if let item = notification.object as? AVPlayerItem, item === player?.currentItem { stop() }
        }
        .onChange(of: editor.isPlaying) { _, playing in if playing { stop() } }
        .onDisappear(perform: stop)
    }

    private func play() {
        editor.pause()
        let player = AVPlayer(url: asset.url)
        self.player = player
        player.play()
    }

    private func stop() {
        player?.pause()
        player = nil
    }
}

extension EditorViewModel {
    func mediaViewerImage(_ asset: MediaAsset) -> ProductionImage? {
        guard let home = workingRoot, asset.type == .image else { return nil }
        let root: URL, path: String
        switch asset.toManifestEntry(projectURL: home).source {
        case .project(let relative): root = home; path = relative
        case .external(let absolute):
            let url = URL(fileURLWithPath: absolute)
            root = url.deletingLastPathComponent(); path = url.lastPathComponent
        }
        return .init(id: asset.id, home: home, root: root, path: path,
            title: asset.libraryDisplayName, group: asset.id, object: .mediaAsset(asset.id))
    }

    func openMediaImageViewer(_ asset: MediaAsset) {
        guard let image = mediaViewerImage(asset) else { return }
        showProductionImages([image], selectedID: image.id, backLabel: workspaceFocus.label)
    }
}
