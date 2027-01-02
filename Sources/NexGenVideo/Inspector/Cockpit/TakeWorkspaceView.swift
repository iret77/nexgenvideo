import AVKit
import NexGenEngine
import SwiftUI

struct TakeWorkspaceView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var takes: [Item] = []
    @State private var selectedID = ""
    @State private var unavailableID = ""
    @State private var attempt = 0
    @State private var snapshot: TakeReview.Snapshot?
    @State private var player: AVPlayer?
    @State private var failure: String?
    @State private var loading = false
    @State private var canWrite = false
    @State private var loadedHome: URL?
    @State private var loadGeneration = UUID()
    @State private var queue: TakeReviewQueue?
    @State private var queueGeneration: UUID?
    @State private var queueRevision = 0
    @State private var viewportHeight: CGFloat = .infinity

    private var writesAvailable: Bool {
        guard canWrite, !loading, !switching, !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let home = editor.workingRoot, loadedHome == home, let root = DataRootResolver.dataRoot(of: home) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    /// The shown take stays in place until the chosen one is checked, so nothing below the player moves.
    private var switching: Bool { snapshot.map { $0.take.id != selectedID } ?? false }

    private struct Item: Identifiable, Sendable {
        let take: PipelineRenderTakeV1
        /// The film uses this take, and its render and review are still the selected ones.
        let selected: Bool
        /// It was selected before its render or review changed.
        let outdated: Bool
        let review: TakeReview?
        let title: String
        let shotNumber: Int?
        let shotLabel: String
        let shotName: String?
        /// The range chosen for the film; nil for the whole take.
        let range: ReviewedTakeRange.Range?
        let rangeProblem: String?
        let still: VideoStill.Request
        var inEdit = false
        var id: String { take.id }
        var mark: FilmTileView.Mark? {
            if selected { return .chosen }
            return switch review?.state {
            case .accepted?: .reviewed
            case .rejected?: .rejected
            case .open?, .planChanged?, nil: nil
            }
        }
        var status: String {
            if inEdit { return String(localized: "In edit") }
            if selected { return String(localized: "Selected") }
            if outdated { return String(localized: "Selection no longer current") }
            guard let review else { return String(localized: "Needs review") }
            switch review.state {
            case .accepted: return String(localized: "Reviewed")
            case .rejected: return String(localized: "Rejected")
            case .open: return String(localized: "Review not finished")
            case .planChanged: return String(localized: "Plan changed, review again")
            }
        }
    }

    var body: some View {
        SteadyWidthScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                if editor.usesProductionPlanningV2 { ProductionAssemblyView() }
                if editor.usesProductionPlanningV2 { ProductionPerformanceAlignmentView(canWrite: writesAvailable, maxTileHeight: maxTileHeight) }
                HStack(alignment: .firstTextBaseline) {
                    Text("Takes")
                        .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    if loading { ProgressView().controlSize(.small) }
                    Spacer(minLength: AppTheme.Spacing.sm)
                    TakeReviewView(initialTakeID: selectedID, onOpen: { player?.pause() }).id(selectedID)
                }
                if let failure {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload takes") { Task { await load() } }
                        .buttonStyle(InlineActionButtonStyle())
                }
                if let snapshot {
                    NativeVideoPlayer(player: player)
                        .scrollViewportFittedHeight(AppTheme.Layout.reviewPlayerMaxHeight)
                        .reviewAcceptanceProbe("take.workspace.player", text: snapshot.take.id)
                    let shown = takes.first { $0.id == snapshot.take.id }
                    Text([shown?.shotLabel ?? snapshot.take.shotID, shown?.title,
                          ModelRegistry.displayName(for: snapshot.take.generationInput.model),
                          PackSurfaceFormat.position(snapshot.durationSeconds)].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                    if let name = shown?.shotName { Text(name).textSelection(.enabled) }
                    TakeRangeReviewView(snapshot: snapshot, wholeTakePlayer: player, canWrite: writesAvailable)
                        .id(snapshot.take.id)
                    if snapshot.take.phase == "final", loadedHome == editor.workingRoot,
                       queueGeneration == editor.openWorkingCopyGeneration, queueRevision == editor.engineStateRevision,
                       let queue {
                        TakeReviewNextShotView(queue: queue, shotID: snapshot.take.shotID, enabled: !loading && !switching) { takeID in
                            player?.pause(); selectedID = takeID
                        }
                    }
                    TakeRepairView(snapshot: snapshot, canWrite: writesAvailable).id(snapshot.take.id)
                    DisclosureSection("Submitted direction and image references", probe: "take.workspace.references") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            PromptTextBlock(text: snapshot.take.generationInput.prompt, subject: snapshot.take.id)
                            let images = ProductionImage.takeReferences(snapshot)
                            ForEach(images.indices, id: \.self) { index in
                                ProductionImageThumbnail(image: images[index], images: images, backLabel: "Take review",
                                    tileHeight: AppTheme.ComponentSize.toolImagePreviewMaxHeight,
                                    probe: "take.reference.open.\(index)")
                            }
                        }
                    }
                } else if !takes.isEmpty {
                    Text("Select a take to preview its video, sources and usable range.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                } else if !loading && failure == nil {
                    CockpitStateView.empty(icon: "film", title: "No video takes yet",
                        message: "Completed renders appear here for review and selection.")
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                        FilmTileHeading(title: group.title)
                        FilmTileGrid { ForEach(group.items) { item in tile(item, group: group.title) } }
                    }
                }
            }
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
        .reviewAcceptanceProbe("take.workspace")
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(selectedID):\(attempt)") { await select() }
        .task(id: player.map { ObjectIdentifier($0) }) { await openPlayer() }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: DispatchQueue.main)) {
            if let item = $0.object as? AVPlayerItem { playerFailed(item) }
        }
        .onDisappear { player?.pause() }
    }

    private var maxTileHeight: CGFloat { max(AppTheme.Spacing.none, viewportHeight - 2 * AppTheme.Spacing.lg) }

    private var groups: [TakeTilePresentation.Group<Item>] {
        let planned = editor.usesProductionPlanningV2
        return TakeTilePresentation.shotGroups(takes, recording: { .init($0.take) }, shotNumber: \.shotNumber,
            unplannedTitle: { planned ? String(localized: "Previous plan shot") : $0 })
    }

    private func tile(_ item: Item, group: String) -> some View {
        VideoStillTile(title: item.title, still: item.still,
            length: item.range.map { .seconds($0.durationSeconds) } ?? .wholeVideo, mark: item.mark,
            selected: selectedID == item.id && unavailableID != item.id,
            details: [item.status, ModelRegistry.displayName(for: item.take.generationInput.model),
                      TakeTilePresentation.date(item.take.recordedAt)],
            context: group, problem: item.rangeProblem, maxHeight: maxTileHeight,
            probe: "take.workspace.still.\(item.id)", action: { open(item.id) })
            .reviewAcceptanceProbe("take.workspace.select.\(item.id)", text: item.status)
            .disabled(loading)
    }

    /// Another click on a take that could not be opened tries again.
    private func open(_ id: String) {
        if unavailableID == id { attempt += 1 }
        selectedID = id
    }

    private func load() async {
        let token = UUID(); loadGeneration = token
        let home = editor.workingRoot
        let generation = editor.openWorkingCopyGeneration
        let revision = editor.engineStateRevision
        queue = nil
        if loadedHome != home {
            loadedHome = home; takes = []; selectedID = ""; snapshot = nil; player?.pause(); player = nil
        }
        loading = true
        canWrite = false
        defer { if token == loadGeneration { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home) else {
            takes = []; selectedID = ""; snapshot = nil; player?.pause(); player = nil
            return
        }
        canWrite = (try? PipelinePhaseAccess.requireCurrentPhaseAndIntake("render", dataRoot: root,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract)) != nil
        do {
            let productionV2 = editor.usesProductionPlanningV2
            let values = try await Task.detached(priority: .userInitiated) {
                let project = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
                let projection = productionV2 ? try ProductionPlanningLineageV2.projection(dataRoot: root) : nil
                let shots = projection?.shots.map(\.id) ?? []
                let items = try ["preview", "final"].flatMap { phase -> [Item] in
                    let index = try PipelineRenderTakeStore.load(dataRoot: root, project: project, phase: phase)
                    let takes = try index.takeIDs.map { try PipelineRenderTakeStore.take(id: $0, dataRoot: root) }
                    let titles = TakeTilePresentation.titles(takes.map { .init($0) })
                    let selectedTakes = index.selected
                    return try takes.map { take -> Item in
                        let number = shots.firstIndex(of: take.shotID)
                        let indexed = phase == "final" && selectedTakes[take.shotID] == take.id
                        let selected = indexed
                            && (try? PipelineProductionRenderWriter.requireSelected(shotID: take.shotID, dataRoot: root)) != nil
                        var range: ReviewedTakeRange.Range?, rangeProblem: String?
                        if selected {
                            do { range = try TakeTilePresentation.selectedRange(of: take, dataRoot: root) }
                            catch { rangeProblem = String(localized: "The range selected for the film cannot be read. Review the take again and select its range.") }
                        }
                        let expected = try projection.flatMap { try TakeReview.requiredResults(shotID: take.shotID, projection: $0, dataRoot: root) }
                        return Item(take: take, selected: selected, outdated: indexed && !selected,
                            review: try TakeReview.recorded(take: take, dataRoot: root)?.checked(against: expected),
                            title: titles[take.id] ?? take.id, shotNumber: number.map { $0 + 1 },
                            shotLabel: number.map { "Shot \($0 + 1)" } ?? (productionV2 ? "Previous plan shot" : take.shotID),
                            shotName: number.flatMap { projection?.shots[$0].primaryAction },
                            range: range, rangeProblem: rangeProblem,
                            still: TakeTilePresentation.still(of: take.output, range: range, home: home))
                    }
                }
                return items
            }.value
            guard !Task.isCancelled, token == loadGeneration, editor.workingRoot == home,
                  editor.openWorkingCopyGeneration == generation, editor.engineStateRevision == revision else { return }
            takes = values; loading = false
            if !takes.contains(where: { $0.id == selectedID }) { selectedID = "" }
            failure = nil
            guard productionV2 else { return }
            let inEdit = await Self.takesInEdit(dataRoot: root)
            guard !Task.isCancelled, token == loadGeneration, editor.workingRoot == home,
                  editor.openWorkingCopyGeneration == generation, editor.engineStateRevision == revision else { return }
            for index in takes.indices { takes[index].inEdit = inEdit.contains(takes[index].id) }
            let loadedQueue = try await TakeReviewQueue.load(takes: values.map(\.take), dataRoot: root)
            guard !Task.isCancelled, token == loadGeneration, editor.workingRoot == home,
                  editor.openWorkingCopyGeneration == generation, editor.engineStateRevision == revision else { return }
            queue = loadedQueue; queueGeneration = generation; queueRevision = revision
        } catch {
            guard !Task.isCancelled, token == loadGeneration, editor.workingRoot == home,
                  editor.openWorkingCopyGeneration == generation, editor.engineStateRevision == revision else { return }
            takes = []; selectedID = ""; player?.pause(); player = nil; snapshot = nil
            failure = error.localizedDescription
        }
    }

    /// The takes the current assembly uses; none while the assembly is missing or out of date.
    private static func takesInEdit(dataRoot: URL) async -> Set<String> {
        await Task.detached(priority: .utility) { () -> Set<String> in
            guard (try? ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine) == true,
                  let proof = try? PipelineProductionAssemblyWriter.requireCurrent(dataRoot: dataRoot) else { return [] }
            return Set(proof.placements.compactMap(\.takeID))
        }.value
    }

    private func select() async {
        player?.pause(); unavailableID = ""
        let id = selectedID
        guard !id.isEmpty, let home = editor.workingRoot else { player = nil; snapshot = nil; return }
        do {
            let value = try await TakeReview.capture(takeID: id, home: home, editor: editor)
            guard !Task.isCancelled, selectedID == id, editor.workingRoot == home else { return }
            snapshot = value; player = AVPlayer(url: value.mediaURL); failure = nil
        } catch {
            guard !Task.isCancelled, selectedID == id, editor.workingRoot == home else { return }
            player = nil; snapshot = nil
            unavailableID = id; failure = error.localizedDescription
        }
    }

    /// A file can pass its check and still not open; the player reports that only after it was handed over.
    private func openPlayer() async {
        guard let item = player?.currentItem else { return }
        while item.status == .unknown {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        if item.status == .failed { playerFailed(item) }
    }

    private func playerFailed(_ item: AVPlayerItem) {
        guard let player, player.currentItem === item, let id = snapshot?.take.id, selectedID == id else { return }
        player.pause()
        self.player = nil; snapshot = nil
        unavailableID = id
        failure = item.error?.localizedDescription ?? String(localized: "This take cannot be played.")
    }
}
