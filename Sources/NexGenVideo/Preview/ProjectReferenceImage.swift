import AppKit
import NexGenEngine
import SwiftUI

struct ProjectReferenceImage: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        case entity(BibleEntityRef)
        case generationInput(assetID: String, sha256: String)
    }

    let projectHome: URL
    let path: String
    let name: String
    let subject: Subject

    init(projectHome: URL, path: String, name: String, subject: Subject) {
        self.projectHome = projectHome
        self.path = path
        self.name = name
        self.subject = subject
    }

    init(projectHome: URL, path: String, name: String, entity: BibleEntityRef) {
        self.init(projectHome: projectHome, path: path, name: name, subject: .entity(entity))
    }

    var id: String {
        switch subject {
        case .entity(let entity): "reference:\(projectHome.path):\(entity.compositeID):\(path)"
        case .generationInput(let assetID, _): "reference:\(projectHome.path):\(assetID):\(path)"
        }
    }

    var inspectedObject: InspectedObject {
        switch subject {
        case .entity(let entity): .entity(entity)
        case .generationInput(let assetID, _): .projectReference(assetID)
        }
    }

    var expectedSHA256: String? {
        if case .generationInput(_, let sha256) = subject { sha256 } else { nil }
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
}

struct ProjectReferenceImageView: View {
    let projectHome: URL?
    let path: String
    var compact = false
    var expectedSHA256: String? = nil
    var dataRoot: URL? = nil
    var onImageLoaded: ((CGSize) -> Void)? = nil
    @Environment(EditorViewModel.self) private var editor
    @State private var image: NSImage?
    @State private var failed = false
    @State private var retry = 0
    @State private var loadedIdentity: Identity?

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
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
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
        .task(id: identity) { await load(identity) }
    }

    private func load(_ request: Identity) async {
        image = nil
        failed = false
        let data = await Task.detached(priority: .utility) { () -> Data? in
            guard let home = request.home else { return nil }
            do {
                let bytes: Data
                if let root = request.root { bytes = try Data(contentsOf: ProjectLocalFile.resolve(request.path, dataRoot: root)) }
                else { bytes = try ProjectReferenceImageLoader.bytes(projectHome: home, path: request.path) }
                guard request.sha256 == nil || FileDigest.sha256(of: bytes) == request.sha256 else { return nil }
                return bytes
            } catch { return nil }
        }.value
        guard !Task.isCancelled, request == identity else { return }
        image = data.flatMap { NSImage(data: $0) }
        failed = image == nil
        loadedIdentity = request
        if let representation = image?.representations.max(by: { $0.pixelsWide < $1.pixelsWide }) {
            onImageLoaded?(CGSize(width: representation.pixelsWide, height: representation.pixelsHigh))
        }
    }
}
