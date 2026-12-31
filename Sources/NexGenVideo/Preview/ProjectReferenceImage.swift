import AppKit
import ImageIO
import NexGenEngine
import SwiftUI

struct ProjectReferenceImage: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        case entity(BibleEntityRef)
        case generationInput(assetID: String, sha256: String)
        /// An image that belongs to another object, such as a shot.
        case image(id: String, object: InspectedObject)
    }

    let projectHome: URL
    let path: String
    let name: String
    let subject: Subject
    /// Where `path` starts; nil for the project's data root.
    var dataRoot: URL? = nil
    private var recordedSHA256: String?

    init(projectHome: URL, path: String, name: String, subject: Subject) {
        self.projectHome = projectHome
        self.path = path
        self.name = name
        self.subject = subject
    }

    init(projectHome: URL, path: String, name: String, entity: BibleEntityRef) {
        self.init(projectHome: projectHome, path: path, name: name, subject: .entity(entity))
    }

    /// Keeps the image's own folder, recorded bytes if there are any, and the object it belongs to.
    init(_ image: ProductionImage) {
        let subject: Subject = switch image.object {
        case .entity(let entity)?: .entity(entity)
        case let object: .image(id: image.id, object: object ?? .projectReference(image.id))
        }
        self.init(projectHome: image.home, path: image.path, name: image.title, subject: subject)
        dataRoot = image.root
        recordedSHA256 = image.sha256
    }

    var id: String {
        switch subject {
        case .entity(let entity): "reference:\(projectHome.path):\(entity.compositeID):\(path)"
        case .generationInput(let id, _), .image(let id, _): "reference:\(projectHome.path):\(id):\(path)"
        }
    }

    var inspectedObject: InspectedObject {
        switch subject {
        case .entity(let entity): .entity(entity)
        case .generationInput(let assetID, _): .projectReference(assetID)
        case .image(_, let object): object
        }
    }

    var expectedSHA256: String? {
        if case .generationInput(_, let sha256) = subject { sha256 } else { recordedSHA256 }
    }

    var kindLabel: String {
        if case .entity = subject { "Bible Sheet" } else { inspectedObject.kindLabel }
    }
}

enum ProjectReferenceImageLoader {
    static func bytes(projectHome: URL, path: String) throws -> Data {
        guard let root = DataRootResolver.dataRoot(of: projectHome) else {
            throw ProjectLocalFileError.invalidPath(path)
        }
        return try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: root), options: .mappedIfSafe)
    }

    struct Decoded: @unchecked Sendable { let image: CGImage }

    /// The whole picture, upright and with its pixels ready to draw.
    static func decode(_ bytes: Data) -> Decoded? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let cached = [kCGImageSourceShouldCacheImmediately: true] as [CFString: Any]
        guard let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation != 1,
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return CGImageSourceCreateImageAtIndex(source, 0, cached as CFDictionary).map(Decoded.init)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, cached.merging([
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]) { $1 } as CFDictionary).map(Decoded.init)
    }
}

struct ProjectReferenceImageView: View {
    let projectHome: URL?
    let path: String
    var compact = false
    var expectedSHA256: String? = nil
    var dataRoot: URL? = nil
    var onImageLoaded: ((CGSize) -> Void)? = nil
    /// Reads the file once the view is scrolled into view, for grids that build every tile.
    var loadsInView = false
    @Environment(EditorViewModel.self) private var editor
    @State private var image: CGImage?
    @State private var failed = false
    @State private var retry = 0
    @State private var loadedIdentity: Identity?
    @State private var wasInView = false

    private struct LoadKey: Equatable {
        let identity: Identity
        let isDue: Bool
    }

    private struct Identity: Equatable {
        let home: URL?
        let root: URL?
        let path: String
        let sha256: String?
        let revision: Int
        let retry: Int
    }

    private var identity: Identity {
        Identity(home: projectHome, root: dataRoot, path: path, sha256: expectedSHA256, revision: editor.engineStateRevision, retry: retry)
    }

    var body: some View {
        Group {
            if loadedIdentity == identity, let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else if loadedIdentity == identity, failed {
                VStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: "exclamationmark.triangle")
                    Text("Image unavailable")
                        .multilineTextAlignment(.center)
                    if !compact {
                        Text(expectedSHA256 == nil
                            ? "The reference image could not be read. Retry after restoring it, or revise the reference in Bible."
                            : "The recorded input revision is missing or changed. Restore it, then retry.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Retry") { retry += 1 }
                            .buttonStyle(.capsule(.secondary, size: .regular))
                    }
                }
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .padding(AppTheme.Spacing.sm)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.Background.previewCanvasColor)
        .reviewAcceptanceProbe("preview.reference.image", state: loadedIdentity == identity && image != nil, text: path)
        .onScrollVisibilityChange(threshold: 0.01) { if $0, loadsInView { wasInView = true } }
        .task(id: LoadKey(identity: identity, isDue: !loadsInView || wasInView)) {
            if !loadsInView || wasInView { await load(identity) }
        }
    }

    private func load(_ request: Identity) async {
        image = nil
        failed = false
        let decoded = await Task.detached(priority: .utility) { () -> ProjectReferenceImageLoader.Decoded? in
            guard let home = request.home else { return nil }
            do {
                let bytes: Data
                if let root = request.root { bytes = try Data(contentsOf: ProjectLocalFile.resolve(request.path, dataRoot: root)) }
                else { bytes = try ProjectReferenceImageLoader.bytes(projectHome: home, path: request.path) }
                guard request.sha256 == nil || FileDigest.sha256(of: bytes) == request.sha256 else { return nil }
                return ProjectReferenceImageLoader.decode(bytes)
            } catch { return nil }
        }.value
        guard !Task.isCancelled, request == identity else { return }
        image = decoded?.image
        failed = image == nil
        loadedIdentity = request
        if let image { onImageLoaded?(CGSize(width: image.width, height: image.height)) }
    }
}
