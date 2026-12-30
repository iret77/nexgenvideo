import AVFoundation
import NexGenEngine
import SwiftUI

/// One recorded input of a generation, in the order it was sent.
struct MediaInspectorInput: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// A nil URL left the library.
        case library(url: URL?, sha256: String)
        case project(path: String?, sha256: String)
    }

    let id: Int
    let label: String
    let type: ClipType?
    let assetID: String
    let source: Source
}

enum MediaInspectorInputs: Equatable, Sendable {
    case none
    case notRecorded
    case recorded([MediaInspectorInput])

    /// A Bible subject whose current sheet is a project file.
    struct Subject: Equatable, Sendable {
        let id: String
        let name: String
    }

    static func resolve(input: GenerationInput?, package: GenerationPackageV1?, library: [String: URL],
                        projectReferences: [GenerationPackageInputs.ProjectReferenceStatus?] = [],
                        subjects: [String: [Subject]]) -> Self {
        guard let input else { return .none }
        guard let references = package?.payload.references ?? input.referenceReceipts else { return .notRecorded }
        guard !references.isEmpty else { return .none }
        let roles = package?.payload.referenceRoles ?? recordedRoles(references.map(\.assetID), input: input)
        let paths = references.map { reference in
            package.flatMap { try? GenerationPackageInputs.projectReferencePath(reference, package: $0) }
        }
        let names = references.indices.map { index -> String? in
            guard let path = paths[index], projectReferences.indices.contains(index) else { return nil }
            return subject(of: subjects[path] ?? [], status: projectReferences[index],
                recordedID: package.flatMap { GenerationPackageInputs.recordedSubjectID(references[index], package: $0) })
        }
        let labels = Self.labels(subjects: names, roles: roles)
        return .recorded(references.indices.map { index in
            let reference = references[index]
            return .init(id: index, label: labels[index], type: ClipType(rawValue: reference.type), assetID: reference.assetID,
                source: GenerationPackageInputs.isProjectReference(reference)
                    ? .project(path: paths[index], sha256: reference.sourceSHA256)
                    : .library(url: library[reference.assetID], sha256: reference.sourceSHA256))
        })
    }

    /// Named only while the subject's sheet still has the bytes that were used, and only for the subject the request recorded.
    static func subject(of current: [Subject], status: GenerationPackageInputs.ProjectReferenceStatus?, recordedID: String?) -> String? {
        guard case .verified? = status else { return nil }
        guard let recordedID else { return current.first?.name }
        return current.first { $0.id == recordedID }?.name
    }

    /// The verified subject, else what the input was used as, else its number.
    static func labels(subjects: [String?], roles: [String]) -> [String] {
        var number = 0
        return subjects.indices.map { index in
            if let subject = subjects[index], !subject.isEmpty { return subject }
            switch roles.indices.contains(index) ? roles[index] : "" {
            case "image_mask": return "Mask"
            case "start_frame": return "First frame"
            case "end_frame": return "Last frame"
            case "source_video": return "Source video"
            case "source": return "Source"
            default:
                number += 1
                return "Reference \(number)"
            }
        }
    }

    /// Each recorded role is given once, so an item used as first and last frame keeps both.
    private static func recordedRoles(_ ids: [String], input: GenerationInput) -> [String] {
        var remaining: [(id: String?, role: String)] = [(input.sourceVideoAssetId, "source_video"), (input.startFrameAssetId, "start_frame"),
            (input.endFrameAssetId, "end_frame"), (input.imageMaskAssetId, "image_mask")]
        return ids.map { id in
            guard let index = remaining.firstIndex(where: { $0.id == id }) else { return "" }
            return remaining.remove(at: index).role
        }
    }
}

/// The recorded revision of an input, checked against the file it names.
enum MediaInspectorInputRevision: Sendable {
    case image(ProductionImage)
    case media(still: CGImage?)
    case missing
    case changed
    case unverifiable

    static func verify(_ input: MediaInspectorInput, home: URL?) async -> Self {
        await Task.detached(priority: .utility) { await read(input, home: home) }.value
    }

    private static func read(_ input: MediaInspectorInput, home: URL?) async -> Self {
        guard let home else { return .unverifiable }
        let root: URL, path: String, recorded: String
        switch input.source {
        case .library(let file, let sha256):
            guard let file = file?.standardizedFileURL.resolvingSymlinksInPath() else { return .missing }
            root = file.deletingLastPathComponent(); path = file.lastPathComponent; recorded = sha256
        case .project(let file, let sha256):
            guard let file, let dataRoot = DataRootResolver.dataRoot(of: home) else { return .unverifiable }
            root = dataRoot; path = file; recorded = sha256
        }
        let url: URL
        do { url = try ProjectLocalFile.resolve(path, dataRoot: root) }
        catch ProjectLocalFileError.missingOrNonRegularFile(_) { return .missing }
        catch { return .unverifiable }
        guard let digest = try? FileDigest.sha256(of: url) else { return .unverifiable }
        guard digest == recorded else { return .changed }
        switch input.type {
        case .image:
            return .image(.init(id: "input-\(input.id):\(input.assetID)", home: home, root: root, path: path, title: input.label,
                group: input.assetID, sha256: recorded))
        case .video:
            return .media(still: try? await ProductionSourceVideoPreview.thumbnail(source: AVURLAsset(url: url), range: nil))
        default:
            return .media(still: nil)
        }
    }

    var isAvailable: Bool {
        switch self {
        case .image, .media: true
        case .missing, .changed, .unverifiable: false
        }
    }

    var statusText: String {
        switch self {
        case .image, .media: "Verified"
        case .missing: "Missing"
        case .changed: "Changed"
        case .unverifiable: "Not verified"
        }
    }

    var explanation: String {
        switch self {
        case .image, .media: ""
        case .missing: "The original file is missing."
        case .changed: "The original file changed since this generation."
        case .unverifiable: "The original cannot be checked against this generation."
        }
    }
}

struct GenerationReferencesStrip: View {
    let inputs: [MediaInspectorInput]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.ComponentSize.sheetTileMinWidth), spacing: AppTheme.Spacing.sm, alignment: .topLeading)],
                  alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ForEach(inputs) { MediaInspectorInputTile(input: $0) }
        }
    }
}

private struct MediaInspectorInputTile: View {
    let input: MediaInspectorInput
    @Environment(EditorViewModel.self) private var editor
    @State private var revision: MediaInspectorInputRevision?
    @State private var opening: Task<Void, Never>?

    private var original: MediaAsset? { editor.mediaAssets.first { $0.id == input.assetID } }
    private struct CheckIdentity: Equatable {
        let input: MediaInspectorInput
        let home: URL?
        let offline: Bool
    }
    private var identity: CheckIdentity {
        .init(input: input, home: editor.workingRoot, offline: editor.isMediaOffline(input.assetID))
    }

    var body: some View {
        Group {
            switch revision {
            case .image(let image)?:
                ProductionImageThumbnail(image: image, backLabel: editor.workspaceFocus.label)
            case .media(let still)?:
                if original != nil {
                    Button(action: openMedia) { tile { mediaFace(still) } }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show \(input.label)")
                } else {
                    tile { mediaFace(still) }.accessibilityElement(children: .combine)
                }
            case .some(let problem):
                tile { problemFace(problem) }
            case nil:
                tile { PhaseWorkingIndicator() }
            }
        }
        .frame(width: AppTheme.ComponentSize.sheetTileMinWidth)
        .reviewAcceptanceProbe("media.asset.input.\(input.id)", state: revision?.isAvailable ?? false,
            text: input.label + " · " + (revision?.statusText ?? "Checking"))
        .task(id: identity) {
            let request = identity
            opening?.cancel()
            revision = nil
            let checked = await MediaInspectorInputRevision.verify(input, home: request.home)
            guard !Task.isCancelled, request == identity else { return }
            revision = checked
        }
        .onDisappear { opening?.cancel() }
    }

    private func tile<Face: View>(@ViewBuilder _ face: () -> Face) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            face()
                .frame(maxWidth: .infinity, minHeight: AppTheme.ComponentSize.sheetTileHeight)
                .background(AppTheme.Background.prominentColor)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            Text(input.label)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .lineLimit(1)
        }
        .help(input.label)
    }

    @ViewBuilder private func mediaFace(_ still: CGImage?) -> some View {
        if let still {
            Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fit)
                .frame(height: AppTheme.ComponentSize.sheetTileHeight)
        } else {
            Image(systemName: input.type?.sfSymbolName ?? ClipType.document.sfSymbolName)
                .interfaceFont(size: AppTheme.Typography.reading)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .accessibilityHidden(true)
        }
    }

    private func problemFace(_ problem: MediaInspectorInputRevision) -> some View {
        VStack(spacing: AppTheme.Spacing.xxs) {
            Text(problem.statusText)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .multilineTextAlignment(.center)
            if let original {
                Button("Relink…", systemImage: "link") { editor.presentRelinkPanel(for: original) }
                    .buttonStyle(InlineActionButtonStyle())
                    .accessibilityLabel("Relink \(input.label)")
                    .reviewAcceptanceProbe("media.asset.input.\(input.id).relink")
            }
        }
        .padding(AppTheme.Spacing.xs)
        .help(problem.explanation + (original == nil ? " Restore it to see it here." : ""))
    }

    private func openMedia() {
        let request = identity, shown = editor.inspectedObject, file = original?.url
        opening?.cancel()
        opening = Task { @MainActor in
            let checked = await MediaInspectorInputRevision.verify(input, home: request.home)
            guard !Task.isCancelled, request == identity, editor.inspectedObject == shown else { return }
            revision = checked
            guard checked.isAvailable, let original, original.url == file else { return }
            editor.selectMediaAsset(original)
            editor.mediaPanelRevealAssetId = original.id
        }
    }
}
