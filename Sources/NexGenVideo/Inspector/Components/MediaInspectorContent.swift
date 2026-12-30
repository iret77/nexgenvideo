import AppKit
import NexGenEngine
import SwiftUI

/// Everything the inspector shows for a media item below its name; the workspace never changes it.
struct MediaInspectorContent: View {
    let asset: MediaAsset
    @Environment(EditorViewModel.self) private var editor
    @State private var record: MediaOriginRecord?
    @State private var loss: MediaInspectorLoss?
    @State private var pictureFailure: MediaPictureFailure?

    private struct PictureIdentity: Equatable {
        let url: URL
        let status: MediaAsset.GenerationStatus
        let offline: Bool
    }
    private struct LossIdentity: Equatable {
        let isProblem: Bool
        let home: URL?
        let others: Set<ShotResult>
        let revision: Int
    }

    private var identity: MediaOriginRecord.Identity { .init(asset, editor: editor) }

    /// An edit elsewhere in the project reloads the record; the same item keeps the last one meanwhile.
    private var shownRecord: MediaOriginRecord? {
        guard let record, record.identity.assetID == asset.id, record.identity.home == editor.workingRoot,
              record.identity.url == asset.url, record.identity.input == asset.generationInput else { return nil }
        return record
    }

    private var state: MediaInspectorState {
        var facts = editor.mediaInspectorFacts(asset)
        switch pictureFailure {
        case .missing?: facts.fileMissing = true
        case .unreadable(let reason)?: facts.unreadableReason = facts.unreadableReason ?? reason
        case nil: break
        }
        return .resolve(facts)
    }

    private var origin: MediaInspectorOrigin? {
        guard let shownRecord else {
            return asset.generationInput.map { MediaInspectorOrigin.generated(modelID: $0.model, verified: true) } ?? .loading
        }
        return asset.origin != nil && shownRecord.origin == .imported ? nil : shownRecord.origin
    }

    private var inputs: MediaInspectorInputs {
        guard let shownRecord else { return .none }
        let library = Dictionary(editor.mediaAssets.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        return .resolve(input: shownRecord.input, package: shownRecord.package, library: library,
            projectReferences: shownRecord.projectReferences, subjects: editor.bible?.sheetSubjects ?? [:])
    }

    var body: some View {
        let state = self.state
        let picture = PictureIdentity(url: asset.url, status: asset.generationStatus, offline: editor.isMediaOffline(asset.id))
        let lossIdentity = LossIdentity(isProblem: state.isProblem, home: editor.workingRoot,
            others: state.isProblem ? editor.availableShotResults(without: asset) : [], revision: editor.engineStateRevision)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            MediaInspectorPicture(asset: asset, state: state, loss: loss) { pictureFailure = $0 }
            chips(state)
            if !state.actions.isEmpty { actions(state) }
            inputRow(state)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if editor.usesProductionPlanningV2 {
                    ProductionObjectLinksView(target: .media(asset.id), hidesWithoutLinks: true)
                }
                if let reason = state.reason {
                    DisclosureSection("Reason", probe: "media.asset.reason") {
                        detail(reason).reviewAcceptanceProbe("media.asset.reason.text", text: reason)
                    }
                }
                if let prompt = shownRecord?.prompt ?? asset.generationInput?.prompt, !prompt.isEmpty {
                    DisclosureSection("Prompt", probe: "media.asset.prompt.expand") {
                        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                            detail(prompt).reviewAcceptanceProbe("media.asset.prompt", text: prompt)
                            PromptCopyButton(text: prompt)
                        }
                    }
                }
                DisclosureSection("Technical details", probe: "media.asset.technical") {
                    AssetProvenanceSection(asset: asset, shared: .init(record: record))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: picture) { _, _ in pictureFailure = nil }
        .task(id: identity) {
            let request = identity
            let loaded = await MediaOriginRecord.load(request)
            guard !Task.isCancelled, request == identity else { return }
            record = loaded
        }
        .task(id: lossIdentity) {
            let found = lossIdentity.isProblem ? await editor.mediaLoss(without: asset) : nil
            if !Task.isCancelled { loss = found }
        }
    }

    private func chips(_ state: MediaInspectorState) -> some View {
        MediaInspectorChips(chips: MediaInspectorChip.chips(type: asset.type, width: asset.sourceWidth, height: asset.sourceHeight,
            duration: asset.duration, state: state, origin: origin, modelName: { ModelRegistry.displayName(for: $0) }))
    }

    private func actions(_ state: MediaInspectorState) -> some View {
        WrapLayout(spacing: AppTheme.Spacing.sm) {
            ForEach(state.actions, id: \.self) { action in
                switch action {
                case .reveal:
                    Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }
                        .buttonStyle(.capsule(.secondary, size: .small))
                        .help(asset.url.path)
                        .reviewAcceptanceProbe("asset.\(asset.id).reveal", text: "Reveal in Finder")
                case .revise:
                    if let task = editor.revisionTask(for: asset) {
                        let blocked = editor.agentService.isStreaming || editor.agentService.isComposerBlocked
                        Button("Revise Selection…", systemImage: "pencil") { _ = editor.agentService.stageTask(task) }
                            .buttonStyle(.capsule(.secondary, size: .small))
                            .disabled(blocked)
                            .agentWorkOrderControl()
                            .reviewAcceptanceProbe("inspector.task.stage", state: !blocked, text: task.title)
                    }
                case .relink:
                    Button("Relink…", systemImage: "link") { editor.presentRelinkPanel(for: asset) }
                        .buttonStyle(.capsule(.secondary, size: .small))
                        .reviewAcceptanceProbe("asset.\(asset.id).relink", text: "Relink…")
                case .retryDownload:
                    Button("Retry Download", systemImage: "arrow.clockwise") {
                        editor.generationService.retryDownloads([asset], editor: editor)
                    }
                    .buttonStyle(.capsule(.secondary, size: .small))
                    .reviewAcceptanceProbe("asset.\(asset.id).retryDownload", text: "Retry Download")
                }
            }
        }
    }

    @ViewBuilder private func inputRow(_ state: MediaInspectorState) -> some View {
        switch inputs {
        case .recorded(let recorded):
            GenerationReferencesStrip(inputs: recorded)
        case .notRecorded:
            if !state.isWorking {
                Text("Inputs not recorded")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .reviewAcceptanceProbe("media.asset.inputs", text: "Inputs not recorded")
            }
        case .none:
            EmptyView()
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MediaInspectorChips: View {
    let chips: [MediaInspectorChip]

    var body: some View {
        if !chips.isEmpty {
            WrapLayout(spacing: AppTheme.Spacing.sm) {
                ForEach(chips) { chip in
                    ValueChip(chip.value, systemImage: chip.systemImage, label: chip.label, truncates: true)
                        .help(chip.value)
                }
            }
            .reviewAcceptanceProbe("media.asset.chips", text: chips.map { $0.label + ": " + $0.value }.joined(separator: "\n"))
        }
    }
}

/// A recorded project input, in the same order as a media item. It is evidence, so it cannot be revised.
struct ProjectReferenceInspectorContent: View {
    let image: ProjectReferenceImage
    let id: String
    @Environment(EditorViewModel.self) private var editor
    @State private var factsID = UUID()
    @State private var pixels: CGSize?

    private var root: URL { DataRootResolver.dataRoot(of: image.projectHome) ?? image.projectHome }
    /// The file the picture shows; it may be stored under the project root.
    private var url: URL {
        (try? ProjectLocalFile.resolve(image.path, dataRoot: image.dataRoot ?? root)) ?? root.appendingPathComponent(image.path)
    }

    var body: some View {
        let rows: [(String, String)] = [("Type", ClipType.image.trackLabel), ("File name", url.lastPathComponent), ("Project path", image.path)]
            + (image.expectedSHA256.map { [("Source SHA-256", $0)] } ?? [])
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            ProductionImageThumbnail(image: .init(id: id, home: image.projectHome, root: root, path: image.path, title: image.name,
                    group: id, sha256: image.expectedSHA256, object: .projectReference(id)),
                backLabel: editor.workspaceFocus.label, fitsColumn: true, showsLabel: false, enlargeProbe: "media.image.enlarge")
                .reviewAcceptanceProbe("media.image.preview", text: id)
            if let pixels {
                MediaInspectorChips(chips: [.init(label: "Size", value: "\(Int(pixels.width)) × \(Int(pixels.height))", systemImage: "aspectratio")])
            }
            Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(.capsule(.secondary, size: .small))
                .help(url.path)
                .reviewAcceptanceProbe("asset.\(id).reveal", text: "Reveal in Finder")
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if editor.usesProductionPlanningV2 {
                    ProductionObjectLinksView(target: .media(id), hidesWithoutLinks: true)
                }
                DisclosureSection("Technical details", probe: "media.asset.technical") {
                    AgentBlocksView(blocks: [.keyValue(title: nil, rows: rows)], messageID: factsID)
                        .reviewAcceptanceProbe("media.asset.facts", text: rows.map { $0.0 + ": " + $0.1 }.joined(separator: "\n"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: url) {
            let url = self.url
            let size = await Task.detached(priority: .utility) { () -> CGSize? in
                let metadata = ImageEncoder.metadata(url: url)
                guard let width = metadata.width, let height = metadata.height else { return nil }
                return CGSize(width: width, height: height)
            }.value
            if !Task.isCancelled { pixels = size }
        }
    }
}

extension BibleData {
    /// The subjects whose current sheet a project file is.
    var sheetSubjects: [String: [MediaInspectorInputs.Subject]] {
        let groups: [[any BiblePanelEntity]] = [characters, ensembles, props, locations]
        var subjects: [String: [MediaInspectorInputs.Subject]] = [:]
        for entity in groups.joined() {
            for sheet in entity.sheets { subjects[sheet.path, default: []].append(.init(id: entity.id, name: entity.name)) }
        }
        return subjects
    }
}
