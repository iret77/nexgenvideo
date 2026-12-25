import NexGenEngine
import SwiftUI

struct HistoricalTakeView: View {
    var maxTileHeight: CGFloat = .infinity
    @Environment(EditorViewModel.self) private var editor
    @State private var takes: [PipelineHistoricalTakeStore.Item] = []
    @State private var loadedHome: URL?
    @State private var failure: String?
    @State private var unavailableCount = 0
    @State private var loading = false
    @State private var selectedID: String?
    @State private var generation = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Takes from previous workflows").fontWeight(AppTheme.FontWeight.semibold)
            Text("These original videos and their recorded direction are preserved for reference. Their old selections do not approve the current production plan.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if loading { ProgressView("Reading take history…") }
            if let failure {
                Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                Button("Reload history") { Task { await load() } }.buttonStyle(InlineActionButtonStyle()).disabled(loading)
            }
            if unavailableCount > 0 {
                Text("Unavailable takes: \(unavailableCount). Their video files could not be verified. Restore the original files to view them.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Button("Reload history") { Task { await load() } }.buttonStyle(InlineActionButtonStyle()).disabled(loading)
            }
            if loadedHome == editor.workingRoot, let home = loadedHome {
                if let selected = takes.first(where: { $0.id == selectedID }) {
                    ProductionInputPreview(reference: selected.media, dataRoot: home, title: "\(selected.shotLabel) · \(selected.title)")
                    if let name = selected.shotName { Text(name).textSelection(.enabled) }
                    PromptTextBlock(text: selected.take.generationInput.prompt, subject: selected.id)
                    Text("\(ModelRegistry.displayName(for: selected.take.generationInput.model)) · \(TakeTilePresentation.date(selected.take.recordedAt))")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                ForEach(PipelineHistoricalTakeStore.groups(takes)) { group in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                        FilmTileHeading(title: group.title)
                        FilmTileGrid { ForEach(group.items) { item in tile(item, group: group.title, home: home) } }
                    }
                }
                if takes.isEmpty && !loading && failure == nil && unavailableCount == 0 {
                    Text("No takes were archived by a workflow update.").foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
        }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
        .onDisappear { generation = UUID() }
        .reviewAcceptanceProbe("take.migration-history")
    }

    private func tile(_ item: PipelineHistoricalTakeStore.Item, group: String, home: URL) -> some View {
        VideoStillTile(title: "\(item.shotLabel) · \(item.title)",
            still: TakeTilePresentation.still(of: .init(path: item.media.path, sha256: item.media.sha256), range: item.range, home: home),
            length: item.range.map { .seconds($0.durationSeconds) } ?? .wholeVideo,
            selected: selectedID == item.id,
            details: [item.previouslySelected ? String(localized: "Selected in the previous workflow") : String(localized: "Previous workflow take"),
                      ModelRegistry.displayName(for: item.take.generationInput.model), TakeTilePresentation.date(item.take.recordedAt)],
            context: group, maxHeight: maxTileHeight, probe: "take.history.still.\(item.id)", action: { selectedID = item.id })
            .reviewAcceptanceProbe("take.history.select.\(item.id)", text: item.title)
    }

    private func load() async {
        let token = UUID(); generation = token
        let home = editor.workingRoot
        loading = true; failure = nil; unavailableCount = 0
        if loadedHome != home { takes = []; selectedID = nil; loadedHome = home }
        defer { if generation == token { loading = false } }
        guard let home else { return }
        do {
            let result = try await Task.detached(priority: .userInitiated) { try PipelineHistoricalTakeStore.load(home: home) }.value
            guard !Task.isCancelled, generation == token, editor.workingRoot == home else { return }
            takes = result.items; unavailableCount = result.unavailableCount
            if !result.items.contains(where: { $0.id == selectedID }) { selectedID = nil }
        } catch {
            guard !Task.isCancelled, generation == token, editor.workingRoot == home else { return }
            takes = []; selectedID = nil; failure = error.localizedDescription
        }
    }
}
