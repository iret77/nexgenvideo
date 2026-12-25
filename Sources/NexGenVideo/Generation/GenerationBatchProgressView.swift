import SwiftUI

/// A running batch in the dock, or every batch of the project in the AI activity.
struct GenerationBatchProgressView: View {
    let editor: EditorViewModel
    var batchID: String? = nil
    @State private var expanded = false
    @State private var openRows: Set<String> = []

    var body: some View {
        let coordinator = editor.generationBatchCoordinator
        let notices = coordinator.activityNotices(projectID: editor.projectId).filter { batchID == nil || $0.batchID == batchID }
        if coordinator.pending == nil, let error = coordinator.error {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text(coordinator.activityError == nil ? "Previous generation message" : "Generation needs attention. Review the details below.")
                DisclosureSection("Diagnostic details") { Text(error).textSelection(.enabled) }
                if coordinator.activityError != nil {
                    Button("Dismiss alert for this session") { coordinator.acknowledgeActivityError() }
                        .buttonStyle(InlineActionButtonStyle())
                        .help("Hide the alert until the project is reopened or a new error occurs. No request is retried or cancelled.")
                }
            }
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .padding(.horizontal, AppTheme.Spacing.sm)
        }
        let snapshots = coordinator.snapshots.filter {
            $0.batch.payload.projectKey == editor.projectId && (batchID == nil || $0.batch.id == batchID)
        }
        if !snapshots.isEmpty {
            Group {
                if batchID != nil, let snapshot = snapshots.first {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                        DisclosureSection(isExpanded: $expanded) { EmptyView() } label: {
                            GenerationBatchHeader(editor: editor, snapshot: snapshot)
                        }
                        if expanded {
                            GenerationBatchContent(editor: editor, snapshot: snapshot, scrolls: true)
                        }
                    }
                } else {
                    history(snapshots)
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .reviewAcceptanceProbe("generation-batch.history", text: expanded ? "open" : "closed")
            .onAppear {
                if batchID != nil || !notices.isEmpty { expanded = true }
                openRows.formUnion(notices.map(\.batchID))
            }
            .onChange(of: notices) { old, value in
                if !value.isEmpty { expanded = true }
                openRows.formUnion(value.filter { !old.contains($0) }.map(\.batchID))
            }
        }
    }

    private func history(_ snapshots: [GenerationBatchStore.Snapshot]) -> some View {
        let opened = openRows
        return DisclosureSection(isExpanded: $expanded) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ForEach(snapshots.reversed(), id: \.batch.id) { snapshot in
                        let id = snapshot.batch.id
                        DisclosureSection(probe: "generation-batch.row." + id, isExpanded: Binding(
                            get: { opened.contains(id) },
                            set: { if $0 { openRows.insert(id) } else { openRows.remove(id) } })) {
                            GenerationBatchHeader(editor: editor, snapshot: snapshot)
                            GenerationBatchContent(editor: editor, snapshot: snapshot, scrolls: false)
                        } label: {
                            Text(GenerationBatchPresentation(snapshot: snapshot, facts: nil, progresses: true, library: []).title)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .modifier(GenerationBatchScrollLimit(contentHeight: nil))
        } label: {
            Text("Generation batches")
        }
    }
}

/// "4 of 11 images" and, once for the whole batch, how it is made.
private struct GenerationBatchHeader: View {
    let editor: EditorViewModel
    let snapshot: GenerationBatchStore.Snapshot

    var body: some View {
        let presentation = GenerationBatchPresentation(snapshot: snapshot, facts: nil, progresses: true, library: [])
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text(presentation.progress)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .layoutPriority(1)
                .reviewAcceptanceProbe("generation-batch.summary." + snapshot.batch.id, text: String(presentation.completed))
            Spacer(minLength: AppTheme.Spacing.sm)
            Text(presentation.route)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .lineLimit(1)
                .help(presentation.route)
                .reviewAcceptanceProbe("generation-batch.route." + snapshot.batch.id, text: presentation.route)
        }
    }
}

/// Keeps a long list inside the dock and its first line visible while a decision competes for the height.
private struct GenerationBatchScrollLimit: ViewModifier {
    @Environment(\.interfaceScale) private var interfaceScale
    let contentHeight: CGFloat?

    func body(content: Content) -> some View {
        let line = AppTheme.Typography.lineHeight(AppTheme.Typography.ui, scale: interfaceScale)
        let limit = AppTheme.ComponentSize.agentDecisionMaxHeight
        content.frame(minHeight: line, maxHeight: max(line, min(contentHeight ?? limit, limit)))
    }
}

/// Actions, picture tiles and the problem line of one batch.
struct GenerationBatchContent: View {
    let editor: EditorViewModel
    let snapshot: GenerationBatchStore.Snapshot
    /// The dock scrolls the tiles itself; in the AI activity the list around the batches scrolls.
    let scrolls: Bool
    @State private var facts: GenerationBatchFacts?
    @State private var showsDetails = false
    @State private var tilesHeight: CGFloat?
    @State private var detailsHeight: CGFloat?

    private var coordinator: GenerationBatchCoordinator { editor.generationBatchCoordinator }
    private var id: String { snapshot.batch.id }

    var body: some View {
        let library = Dictionary(editor.mediaAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let presentation = GenerationBatchPresentation(snapshot: snapshot, facts: facts, progresses: progresses, library: Set(library.keys))
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            actions(presentation)
            scrolled($tilesHeight) { tiles(presentation, library: library) }
            footer(presentation)
            if showsDetails, hasDetails(presentation) {
                scrolled($detailsHeight) { details(presentation, library: library) }
            }
        }
        .task(id: request) {
            guard let request = self.request else { facts = nil; return }
            let loaded = await Task.detached(priority: .utility) { GenerationBatchFacts.load(request) }.value
            if !Task.isCancelled { facts = loaded }
        }
    }

    /// A recorded job moves only while this Mac works on the batch.
    private var progresses: Bool {
        if coordinator.activeBatchID == id { return true }
        return snapshot.authorityAvailable && coordinator.continuation(for: snapshot, editor: editor) != .recordedJobs
    }

    private var request: GenerationBatchFacts.Request? {
        guard let home = editor.workingRoot else { return nil }
        var covered: Set<String> = [], sketches: Set<String> = []
        let assets = editor.mediaAssets.filter { !$0.isGenerating }
        let available = Set(assets.map(\.id))
        for asset in assets {
            if let shot = asset.generationInput?.promptShotId { covered.insert(GenerationBatchFacts.shotKey(modality: asset.type.rawValue, shotID: shot)) }
            if let receipt = asset.generationInput?.storyboardCompileReceipt { sketches.insert(receipt) }
        }
        for other in coordinator.snapshots where other.batch.payload.projectKey == editor.projectId {
            let active = coordinator.activeBatchID == other.batch.id
            for item in other.batch.payload.items {
                guard let execution = other.journal.executions.first(where: { $0.itemID == item.id }),
                      execution.outputAssetIDs.contains(where: available.contains)
                        || (active && [.queued, .submitting, .running].contains(execution.state)) else { continue }
                if let subject = item.sheetSubject { covered.insert(GenerationBatchFacts.subjectKey(subject)) }
                covered.insert(GenerationBatchFacts.shotKey(modality: item.package.payload.modality, shotID: item.package.payload.binding.shotId))
                if let receipt = item.package.payload.generationInput.storyboardCompileReceipt { sketches.insert(receipt) }
            }
        }
        return .init(home: home, dataRoot: DataRootResolver.dataRoot(of: home), stateRevision: editor.engineStateRevision,
            snapshot: snapshot, shotlist: editor.shotlist, bible: editor.bible, covered: covered, coveredSketches: sketches)
    }

    @ViewBuilder
    private func scrolled<Inner: View>(_ height: Binding<CGFloat?>, @ViewBuilder content: () -> Inner) -> some View {
        if scrolls {
            // The inset keeps a focus ring at the edge visible without moving the tiles off the header's edge.
            ScrollView {
                content()
                    .padding(AppTheme.Spacing.xxs)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(GenerationBatchScrollLimit(contentHeight: height.wrappedValue))
            .padding(.horizontal, -AppTheme.Spacing.xxs)
        } else {
            content()
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func actions(_ presentation: GenerationBatchPresentation) -> some View {
        let notice = coordinator.activityNotices(projectID: editor.projectId).first { $0.batchID == id }
        let continuation = coordinator.continuation(for: snapshot, editor: editor)
        let continueReason = continuation == nil ? nil : coordinator.continueBlockReason(editor: editor)
        let cancels = snapshot.authorityAvailable && coordinator.activeBatchID != id
            && snapshot.journal.executions.contains { $0.state == .queued }
        let cancelReason = cancels ? coordinator.cancelBlockReason : nil
        let pause = coordinator.pausedBatches[id]
        let active = coordinator.activeBatchID == id
        if !snapshot.authorityAvailable {
            Text("Execution authority is not available on this Mac. This batch is history only.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("generation-batch.authority-missing." + id,
                    text: "Execution authority is not available on this Mac. This batch is history only.")
        }
        if let pause {
            Text(pause.reason == .hostBusy ? "Paused for other pipeline work." : "Request not sent. Resolve the issue, then continue or cancel the remaining requests.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("generation-batch.paused." + id, text: pause.reason.rawValue)
        }
        if !active, snapshot.authorityAvailable, let waiting = presentation.waiting {
            Text(waiting)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("generation-batch.waiting." + id, text: waiting)
        }
        if notice != nil || cancels || (continuation != nil && !active) {
            WrapLayout(spacing: AppTheme.Spacing.md) {
                if let continuation, !active {
                    Button(continuation == .queuedRequests ? "Continue approved requests" : "Resume status checks") {
                        coordinator.continueBatch(batchID: id, editor: editor)
                    }
                    .disabled(continueReason != nil)
                    .accessibilityHint(continueReason ?? "")
                    .reviewAcceptanceProbe((continuation == .queuedRequests ? "generation-batch.continue." : "generation-batch.resume.") + id,
                        state: continueReason == nil)
                }
                if cancels {
                    Button("Cancel remaining requests") { coordinator.cancelRemaining(batchID: id, editor: editor) }
                        .disabled(cancelReason != nil)
                        .accessibilityHint(cancelReason ?? "")
                        .reviewAcceptanceProbe("generation-batch.cancel-remaining." + id, state: cancelReason == nil)
                }
                if let notice {
                    Button("Dismiss alert for this session") { coordinator.acknowledgeActivity(notice, projectID: editor.projectId) }
                        .help("Hide the alert until the project is reopened or the job changes. No request is retried or cancelled.")
                        .reviewAcceptanceProbe("generation-batch.dismiss." + id)
                }
            }
            .buttonStyle(InlineActionButtonStyle())
        }
        let reasons = [continueReason, cancelReason == continueReason ? nil : cancelReason].compactMap { $0 }.joined(separator: " ")
        if !active, !reasons.isEmpty {
            Text(reasons)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("generation-batch.blocked-reason." + id, text: reasons)
        }
        if let pause {
            DisclosureSection("Diagnostic details") {
                Text(pause.detail).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
            }
        }
    }

    // MARK: Tiles

    private func tiles(_ presentation: GenerationBatchPresentation, library: [String: MediaAsset]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.ComponentSize.sheetTileMinWidth), spacing: AppTheme.Spacing.smMd, alignment: .top)],
                  alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            ForEach(presentation.tiles) { tile in
                tileView(tile, assets: tile.outputs.compactMap { library[$0] })
                    .truncationMode(tile.name.contains(" · ") ? .middle : .tail)
                    .reviewAcceptanceProbe("generation-batch.state." + tile.id, text: tile.state.rawValue)
            }
        }
    }

    @ViewBuilder
    private func tileView(_ tile: GenerationBatchPresentation.Tile, assets: [MediaAsset]) -> some View {
        if tile.picture == .output, let first = assets.first {
            Group {
                if first.type != .image {
                    GenerationBatchMediaTile(tile: tile, asset: first) { editor.selectMediaAsset(first) }
                } else if facts?.checked.contains(first.id) == true {
                    let images = gallery(tile, assets: assets)
                    if let image = images.first {
                        ProductionImageThumbnail(image: image, images: images, backLabel: backLabel, probe: "generation-batch.open." + first.id,
                            tile: .init(caption: tile.caption, help: tile.help, accessibilityLabel: tile.accessibilityLabel))
                    }
                } else {
                    GenerationBatchTileFrame(caption: tile.caption) { PhaseWorkingIndicator() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tile.accessibilityLabel)
                }
            }
            .contextMenu {
                ForEach(assets) { asset in
                    Button(assets.count == 1 ? String(localized: "Show in Media Library") : String(localized: "Show \(asset.libraryDisplayName) in Media Library")) {
                        editor.selectMediaAsset(asset)
                    }
                }
            }
            .accessibilityAction(named: Text("Show in Media Library")) { editor.selectMediaAsset(first) }
        } else {
            GenerationBatchTileFrame(caption: tile.caption, muted: tile.picture == .waiting || tile.picture == .canceled) {
                symbol(tile)
            }
            .help(tile.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.accessibilityLabel)
        }
    }

    @ViewBuilder
    private func symbol(_ tile: GenerationBatchPresentation.Tile) -> some View {
        switch tile.picture {
        case .working:
            PhaseWorkingIndicator()
        case .problem(let required):
            Image(systemName: StoryboardBoardPresentation.unavailableSymbol)
                .foregroundStyle(required ? StoryboardBoardPresentation.unavailableColor : StoryboardBoardPresentation.placeholderColor)
        case .paused:
            Image(systemName: "pause.fill").foregroundStyle(StoryboardBoardPresentation.placeholderColor)
        case .canceled:
            Image(systemName: "minus").foregroundStyle(StoryboardBoardPresentation.placeholderColor)
        case .waiting, .notInLibrary, .output:
            Image(systemName: ClipType(rawValue: tile.modality)?.sfSymbolName ?? StoryboardBoardPresentation.placeholderSymbol)
                .foregroundStyle(StoryboardBoardPresentation.placeholderColor)
        }
    }

    private var backLabel: String { snapshot.batch.resultSurfacePhase.map(PhaseDisplay.label) ?? String(localized: "Media") }

    private func gallery(_ tile: GenerationBatchPresentation.Tile, assets: [MediaAsset]) -> [ProductionImage] {
        assets.enumerated().compactMap { index, asset in
            guard let image = editor.mediaViewerImage(asset) else { return nil }
            // The receipt vouches for the generated file only, not for one the user relinked since.
            let output = facts?.outputs[asset.id].flatMap { image.root == image.home && $0.path == image.path ? $0 : nil }
            return ProductionImage(id: image.id, home: image.home, root: image.root, path: image.path,
                title: assets.count > 1 ? "\(tile.name) · \(index + 1)" : tile.name, group: tile.id,
                sha256: output?.sha256, object: image.object)
        }
    }

    // MARK: Problem and details

    private func hasDetails(_ presentation: GenerationBatchPresentation) -> Bool { !detailed(presentation).isEmpty }

    private func detailed(_ presentation: GenerationBatchPresentation) -> [GenerationBatchPresentation.Tile] {
        presentation.tiles.filter { tile in
            if case .problem = tile.picture { return true }
            return presentation.routesDiffer || tile.detail != nil || tile.outputs.count > 1
        }
    }

    @ViewBuilder
    private func footer(_ presentation: GenerationBatchPresentation) -> some View {
        if hasDetails(presentation) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                if let problem = presentation.problem {
                    HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                        if problem.required {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(AppTheme.Status.errorColor)
                                .accessibilityHidden(true)
                        }
                        Text(problem.text)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .help(problem.required ? Self.fix : problem.text)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(problem.required ? Self.fix : "")
                    .reviewAcceptanceProbe("generation-batch.problem." + id, state: problem.required, text: problem.text)
                }
                Spacer(minLength: AppTheme.Spacing.sm)
                DisclosureSection(probe: "generation-batch.details." + id, isExpanded: $showsDetails) { EmptyView() } label: {
                    Text("Details").foregroundStyle(AppTheme.Text.secondaryColor)
                }
                .fixedSize()
            }
        }
    }

    private static var fix: String { String(localized: "Ask the agent to generate it again.") }

    private func details(_ presentation: GenerationBatchPresentation, library: [String: MediaAsset]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if presentation.problem?.required == true { Text(Self.fix).foregroundStyle(AppTheme.Text.primaryColor) }
            ForEach(detailed(presentation)) { tile in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text(tile.name).foregroundStyle(AppTheme.Text.primaryColor)
                    Text(tile.route + " · " + tile.stateLabel)
                        .reviewAcceptanceProbe("generation-batch.detail." + tile.id, text: tile.route + " · " + tile.stateLabel)
                    Text(tile.purpose)
                    if let detail = tile.detail {
                        DisclosureSection("Diagnostic details") { Text(detail).textSelection(.enabled) }
                    }
                    if !tile.outputs.isEmpty {
                        WrapLayout(spacing: AppTheme.Spacing.md) {
                            ForEach(tile.outputs, id: \.self) { output in
                                if let asset = library[output] {
                                    Button("Show \(asset.libraryDisplayName) in Media Library") { editor.selectMediaAsset(asset) }
                                        .buttonStyle(InlineActionButtonStyle())
                                        .reviewAcceptanceProbe("generation-batch.library." + output)
                                }
                            }
                        }
                    }
                }
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The References sheet tile for a request without a picture to show.
private struct GenerationBatchTileFrame<Picture: View>: View {
    let caption: String
    var muted = false
    var fill = AppTheme.Background.prominentColor
    @ViewBuilder let picture: Picture

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            picture
                .interfaceFont(size: AppTheme.Typography.title)
                .frame(maxWidth: .infinity)
                .frame(height: AppTheme.ComponentSize.sheetTileHeight)
                .background(fill)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            Text(caption)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(muted ? AppTheme.Text.mutedColor : AppTheme.Text.secondaryColor)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

/// A finished video or audio file; opening it selects the media item.
private struct GenerationBatchMediaTile: View {
    let tile: GenerationBatchPresentation.Tile
    let asset: MediaAsset
    let open: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: activate) {
            if asset.type == .video, let still = asset.thumbnail {
                GenerationBatchTileFrame(caption: tile.caption, fill: AppTheme.Background.previewCanvasColor) {
                    Image(nsImage: still).resizable().aspectRatio(contentMode: .fit)
                }
            } else {
                GenerationBatchTileFrame(caption: tile.caption) {
                    Image(systemName: asset.type.sfSymbolName).foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
        }
        .buttonStyle(.plain)
        .focusable().focused($focused)
        .onKeyPress(.space) { activate(); return .handled }
        .onKeyPress(.return) { activate(); return .handled }
        .accessibilityLabel(tile.accessibilityLabel)
        .accessibilityHint(Text("Selects it in the media library"))
        .help(tile.help)
        .reviewAcceptanceProbe("generation-batch.open." + asset.id)
    }

    private func activate() {
        focused = true
        open()
    }
}
