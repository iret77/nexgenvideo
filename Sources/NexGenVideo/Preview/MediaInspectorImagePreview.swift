import AppKit
import NexGenEngine
import SwiftUI

struct MediaInspectorImagePreview: View {
    let asset: MediaAsset
    @Environment(EditorViewModel.self) private var editor
    @State private var loaded: ProductionImage?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                let source = asset.isGenerated ? "Generated image" : "Imported image"
                Text(source)
                    .interfaceFont(size: AppTheme.Typography.metadata).foregroundStyle(AppTheme.Text.secondaryColor)
                    .reviewAcceptanceProbe("media.image.source", text: source)
                Spacer(minLength: AppTheme.Spacing.sm)
                Button("Enlarge") { open() }.buttonStyle(.capsule(.secondary, size: .small))
                    .disabled(loaded == nil)
                    .reviewAcceptanceProbe("media.image.enlarge", state: loaded != nil)
            }
            if let loaded {
                ProductionImageThumbnail(image: loaded, backLabel: "Media", fitsColumn: true, showsLabel: false)
                    .reviewAcceptanceProbe("media.image.preview", text: asset.id)
            } else if let error {
                Text(error).foregroundStyle(AppTheme.Status.errorColor)
            } else { ProgressView("Opening image…") }
        }
        .padding(.vertical, AppTheme.Spacing.sm)
        .task(id: "\(editor.workingRoot?.path ?? ""):\(asset.id):\(asset.url.path)") {
            loaded = nil; error = nil
            let home = editor.workingRoot, url = asset.url, id = asset.id, title = asset.libraryDisplayName
            do {
                guard let image = editor.mediaViewerImage(asset), let home else {
                    throw ToolError("Open this image in its project before enlarging it.")
                }
                let hash = try await Task.detached(priority: .utility) {
                    try FileDigest.sha256(of: ProjectLocalFile.resolve(image.path, dataRoot: image.root))
                }.value
                guard !Task.isCancelled, editor.workingRoot == home, asset.id == id, asset.url == url else { return }
                loaded = .init(id: id, home: home, root: image.root, path: image.path, title: title, group: id,
                    sha256: hash, object: .mediaAsset(id))
            } catch {
                guard !Task.isCancelled, editor.workingRoot == home, asset.id == id, asset.url == url else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func open() {
        guard let loaded else { return }
        editor.showProductionImages([loaded], selectedID: loaded.id, backLabel: "Media")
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
        showProductionImages([image], selectedID: image.id, backLabel: "Media")
    }
}
