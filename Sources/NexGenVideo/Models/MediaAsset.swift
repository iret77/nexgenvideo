import AppKit
import AVFoundation

enum MediaFilename {
    nonisolated static func normalized(_ candidate: String?) -> String? {
        guard let candidate else { return nil }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filename = URL(fileURLWithPath: trimmed).lastPathComponent
        guard !filename.isEmpty, filename != ".", filename != ".." else { return nil }
        return filename
    }

    nonisolated static func storageFilename(
        _ candidate: String?,
        matchingExtension extensionValue: String
    ) -> String? {
        guard let filename = normalized(candidate) else { return nil }
        guard !extensionValue.isEmpty else { return filename }
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        guard !stem.isEmpty else { return nil }
        return "\(stem).\(extensionValue)"
    }

    nonisolated static func display(
        originalFilename: String?,
        name: String,
        storageURL: URL
    ) -> String {
        if let original = normalized(originalFilename),
           !isContentAddressed(original) {
            return original
        }
        if let fallback = storageFilename(
            name,
            matchingExtension: storageURL.pathExtension
        ), !isContentAddressed(fallback) {
            return fallback
        }
        if isContentAddressed(storageURL.lastPathComponent) {
            return storageFilename(
                "Media file",
                matchingExtension: storageURL.pathExtension
            ) ?? "Media file"
        }
        return storageURL.lastPathComponent
    }

    nonisolated static func isContentAddressed(_ filename: String) -> Bool {
        let stem = URL(fileURLWithPath: filename)
            .deletingPathExtension().lastPathComponent.lowercased()
        return stem.count == 64 && stem.allSatisfy(\.isHexDigit)
    }
}

@Observable
@MainActor
final class MediaAsset: Identifiable {
    let id: String
    var url: URL
    let type: ClipType
    var name: String
    var duration: Double
    var thumbnail: NSImage?
    var sourceWidth: Int?
    var sourceHeight: Int?
    var sourceFPS: Double?
    var hasAudio: Bool = false
    var generationInput: GenerationInput?
    var generationStatus: GenerationStatus = .none
    var folderId: String?
    var pendingDownloadURL: URL?
    /// The provider finished the job with fewer results than ordered; this one does not exist.
    var isUndelivered = false
    var cachedRemoteURL: String?
    var cachedRemoteURLExpiresAt: Date?
    var originalFilename: String?
    var origin: MediaAssetOrigin?

    /// Returns the cached URL if it's set AND not expired; else nil.
    var freshRemoteURL: String? {
        guard let url = cachedRemoteURL,
              let expiresAt = cachedRemoteURLExpiresAt,
              expiresAt > Date()
        else { return nil }
        return url
    }

    enum GenerationStatus: Equatable {
        case none
        case generating
        case downloading
        case rendering
        case failed(String)
    }

    var isGenerated: Bool { generationInput != nil }
    var isGenerating: Bool {
        generationStatus == .generating || generationStatus == .downloading || generationStatus == .rendering
    }
    /// The provider delivered a result; only fetching it failed.
    var hasFailedDownload: Bool { pendingDownloadURL != nil && generationStatus.isFailed }
    var isRetryingDownload: Bool { pendingDownloadURL != nil && generationStatus == .downloading }
    var generatingLabel: String {
        switch generationStatus {
        case .downloading: "Downloading..."
        case .rendering: "Rendering..."
        default: "Generating..."
        }
    }

    var libraryDisplayName: String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || MediaFilename.isContentAddressed(title) ? userFacingFilename : title
    }

    var userFacingFilename: String {
        MediaFilename.display(
            originalFilename: originalFilename,
            name: name,
            storageURL: url
        )
    }
    /// Agent-facing token for get_media. The persisted manifest carries no status, so the
    /// library (this object) is the only source that knows an asset is mid-flight or failed.
    var generationStatusToken: String {
        switch generationStatus {
        case .none: "none"
        case .generating: "generating"
        case .downloading: "downloading"
        case .rendering: "rendering"
        case .failed: "failed"
        }
    }

    init(
        id: String = UUID().uuidString,
        url: URL,
        type: ClipType,
        name: String,
        duration: Double = 0,
        thumbnail: NSImage? = nil,
        generationInput: GenerationInput? = nil,
        originalFilename: String? = nil
    ) {
        self.id = id
        self.url = url
        self.type = type
        self.name = name
        self.duration = duration
        self.thumbnail = thumbnail
        self.generationInput = generationInput
        self.hasAudio = (type == .video)
        self.originalFilename = MediaFilename.normalized(originalFilename)
        self.origin = nil
    }

    /// Reconstruct from a manifest entry + resolved URL.
    convenience init(entry: MediaManifestEntry, resolvedURL: URL) {
        self.init(
            id: entry.id,
            url: resolvedURL,
            type: entry.type,
            name: entry.name,
            duration: entry.duration,
            generationInput: entry.generationInput,
            originalFilename: entry.originalFilename
        )
        self.sourceWidth = entry.sourceWidth
        self.sourceHeight = entry.sourceHeight
        self.sourceFPS = entry.sourceFPS
        self.hasAudio = entry.hasAudio ?? false
        self.folderId = entry.folderId
        self.cachedRemoteURL = entry.cachedRemoteURL
        self.cachedRemoteURLExpiresAt = entry.cachedRemoteURLExpiresAt
        self.origin = entry.origin
    }

    /// Produce a serializable manifest entry from this asset.
    func toManifestEntry(projectURL: URL?) -> MediaManifestEntry {
        let source: MediaSource
        let assetURL = url.standardizedFileURL.resolvingSymlinksInPath()
        if let projectURL {
            let projectURL = projectURL.standardizedFileURL.resolvingSymlinksInPath()
            if assetURL.path.hasPrefix(projectURL.path + "/") {
                let relative = String(assetURL.path.dropFirst(projectURL.path.count + 1))
                source = .project(relativePath: relative)
            } else {
                source = .external(absolutePath: assetURL.path)
            }
        } else {
            source = .external(absolutePath: assetURL.path)
        }
        let fresh: String? = freshRemoteURL
        return MediaManifestEntry(
            id: id, name: name, type: type, source: source, duration: duration,
            generationInput: generationInput,
            sourceWidth: sourceWidth, sourceHeight: sourceHeight, sourceFPS: sourceFPS,
            hasAudio: hasAudio, folderId: folderId,
            cachedRemoteURL: fresh,
            cachedRemoteURLExpiresAt: fresh == nil ? nil : cachedRemoteURLExpiresAt,
            originalFilename: originalFilename,
            origin: origin,
        )
    }

    func loadMetadata() async {
        if type == .image {
            duration = Defaults.imageDurationSeconds
            let imageURL = url
            let metadata = await Task.detached(priority: .utility) {
                ImageEncoder.metadata(url: imageURL, thumbnailMaxPixelSize: 1568)
            }.value
            if let width = metadata.width { sourceWidth = width }
            if let height = metadata.height { sourceHeight = height }
            if let image = metadata.thumbnail {
                thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }
            return
        }

        if type == .lottie {
            guard let info = try? await LottieVideoGenerator.inspect(fileAt: url) else { return }
            duration = info.meta.duration
            sourceWidth = Int(info.meta.size.width)
            sourceHeight = Int(info.meta.size.height)
            sourceFPS = info.meta.framerate
            if let cg = info.thumbnail {
                thumbnail = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return
        }

        if type == .subtitle {
            return
        }

        let avAsset = AVURLAsset(url: url)
        if type != .video, let d = try? await avAsset.load(.duration) {
            duration = d.seconds
        }
        if type == .video {
            var videoDuration: Double?
            var hasVideoTrack = false
            if let videoTrack = try? await avAsset.loadTracks(withMediaType: .video).first {
                hasVideoTrack = true
                if let size = try? await videoTrack.load(.naturalSize),
                   let transform = try? await videoTrack.load(.preferredTransform) {
                    let corrected = size.applying(transform)
                    sourceWidth = Int(abs(corrected.width))
                    sourceHeight = Int(abs(corrected.height))
                }
                if let rate = try? await videoTrack.load(.nominalFrameRate), rate > 0 {
                    sourceFPS = Double(rate)
                }
                videoDuration = (try? await videoTrack.load(.timeRange))?.duration.seconds
            }
            if let videoDuration {
                duration = videoDuration
            } else if let d = try? await avAsset.load(.duration) {
                duration = d.seconds
            }
            if let audioTracks = try? await avAsset.loadTracks(withMediaType: .audio) {
                hasAudio = !audioTracks.isEmpty
            }
            if hasVideoTrack {
                let gen = AVAssetImageGenerator(asset: avAsset)
                gen.maximumSize = CGSize(width: 320, height: 320)   // square budget — portrait gets full res too
                gen.appliesPreferredTrackTransform = true
                if let cgImage = try? await gen.image(at: .zero).image {
                    // Use the generated frame's true pixel size — a hardcoded 16:9 size makes
                    // SwiftUI's aspectRatio squeeze non-16:9 (e.g. vertical) thumbnails.
                    thumbnail = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                }
            }
        }
    }
}
