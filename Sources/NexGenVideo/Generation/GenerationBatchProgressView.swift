import SwiftUI

/// A running batch in the dock.
struct GenerationBatchProgressView: View {
    let editor: EditorViewModel
    let batchID: String
    @State private var expanded = true

    var body: some View {
        let coordinator = editor.generationBatchCoordinator
        let notices = coordinator.activityNotices(projectID: editor.projectId).filter { $0.batchID == batchID }
        if coordinator.pending == nil, let error = coordinator.error {
            GenerationBatchMessage(coordinator: coordinator, error: error)
                .padding(.horizontal, AppTheme.Spacing.sm)
        }
        if let snapshot = coordinator.snapshots.first(where: { $0.batch.payload.projectKey == editor.projectId && $0.batch.id == batchID }) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                DisclosureSection(isExpanded: $expanded) { EmptyView() } label: {
                    GenerationBatchHeader(id: batchID,
                        presentation: GenerationBatchPresentation(snapshot: snapshot, facts: nil, progresses: true, library: []))
                }
                if expanded {
                    GenerationBatchContent(editor: editor, snapshot: snapshot, scrolls: true)
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .onChange(of: notices) { old, value in
                if value.first?.isNew(after: old.first) == true { expanded = true }
            }
        }
    }
}

/// The approved requests that were not sent, as the phase's open decision in the dock.
struct GenerationBatchPausedDecision: View {
    let editor: EditorViewModel
    let paused: GenerationBatchCoordinator.PausedBatch

    var body: some View {
        let coordinator = editor.generationBatchCoordinator
        let id = paused.snapshot.batch.id
        let blocked = paused.pause.needsNewRequests ? coordinator.prepareAgainBlockReason(batchID: id, editor: editor)
            : coordinator.continueBlockReason(editor: editor)
        let cancelBlocked = coordinator.cancelBlockReason
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            DecisionBar(systemImage: "pause.circle", tint: AppTheme.Status.warningColor,
                        title: String(localized: "\(GenerationBatchPresentation.title(of: paused.snapshot)): generation paused")) {
                Text(paused.pause.explanation)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("generation-batch.dock.paused." + id, text: paused.pause.explanation)
                if let reason = blocked ?? cancelBlocked {
                    Text(reason).fixedSize(horizontal: false, vertical: true)
                        .reviewAcceptanceProbe("generation-batch.dock.blocked-reason." + id, text: reason)
                }
            } details: {
                EmptyView()
            } secondary: {
                if !paused.pause.needsNewRequests {
                    Button("Cancel remaining requests") { coordinator.cancelRemaining(batchID: id, editor: editor) }
                        .disabled(cancelBlocked != nil)
                        .reviewAcceptanceProbe("generation-batch.dock.cancel-remaining." + id, state: cancelBlocked == nil)
                }
            } primary: {
                Button(paused.pause.needsNewRequests ? "Prepare again" : "Continue approved requests") {
                    if paused.pause.needsNewRequests { coordinator.prepareAgain(batchID: id, editor: editor) }
                    else { coordinator.continueBatch(batchID: id, editor: editor) }
                }
                .disabled(blocked != nil)
                .reviewAcceptanceProbe("generation-batch.dock.continue." + id, state: blocked == nil)
            }
            GenerationBatchHeader(id: id,
                presentation: GenerationBatchPresentation(snapshot: paused.snapshot, facts: nil, progresses: false, library: []))
                .interfaceFont(size: AppTheme.Typography.ui)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the batch list has already shown; the panel keeps it while another tab replaces the list.
struct GenerationBatchListState {
    struct Target: Equatable {
        let id: String
        let turn = UUID()
    }

    static let messageID = "generation-batch.message"

    var openRows: Set<String> = []
    /// Where the scroll still has to move, once.
    var target: Target?
    /// By batch ID, so another project's batches keep theirs.
    private(set) var presented: [String: GenerationBatchCoordinator.ActivityNotice] = [:]
    private(set) var presentedError: String?

    /// Opens the rows with a new problem and aims at the newest; `batchIDs` are all batches the list shows.
    mutating func attend(to notices: [GenerationBatchCoordinator.ActivityNotice], error: String?, batchIDs: [String]) {
        let fresh = notices.filter { $0.isNew(after: presented[$0.batchID]) }.map(\.batchID)
        for id in batchIDs { presented[id] = nil }
        for notice in notices { presented[notice.batchID] = notice }
        openRows.formUnion(fresh)
        if let newest = fresh.last {
            target = Target(id: newest)
        } else if error != nil, error != presentedError {
            target = Target(id: Self.messageID)
        }
        presentedError = error
    }
}

/// Every batch of the project, newest first, as a section of the scroll around it; `reveal` moves that scroll to a view's ID.
struct GenerationBatchList: View {
    let editor: EditorViewModel
    @Binding var state: GenerationBatchListState
    let reveal: (String, UnitPoint?) -> Void

    private struct Attention: Equatable {
        let notices: [GenerationBatchCoordinator.ActivityNotice]
        let error: String?
    }

    static func hasContent(_ editor: EditorViewModel) -> Bool {
        message(editor) != nil || !snapshots(editor).isEmpty
    }

    private static func snapshots(_ editor: EditorViewModel) -> [GenerationBatchStore.Snapshot] {
        editor.generationBatchCoordinator.snapshots.filter { $0.batch.payload.projectKey == editor.projectId }
    }

    private static func message(_ editor: EditorViewModel) -> String? {
        let coordinator = editor.generationBatchCoordinator
        return coordinator.pending == nil ? coordinator.errorWithoutBatch : nil
    }

    var body: some View {
        if Self.hasContent(editor) {
            let coordinator = editor.generationBatchCoordinator
            let message = Self.message(editor)
            let attention = Attention(notices: coordinator.activityNotices(projectID: editor.projectId),
                error: coordinator.activityError == nil ? nil : message)
            let noticed = Set(attention.notices.map(\.batchID))
            let opened = state.openRows
            // Not lazy: an open row holds a lazy grid, and SwiftUI never settles the two lazy layouts in a very low, scrolled list.
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                InspectorSectionLabel(title: String(localized: "Generation batches"))
                if let message {
                    GenerationBatchMessage(coordinator: coordinator, error: message)
                        .reviewAcceptanceProbe(GenerationBatchListState.messageID, text: attention.error == nil ? "previous" : "new")
                        .id(GenerationBatchListState.messageID)
                }
                ForEach(Self.snapshots(editor).reversed(), id: \.batch.id) { snapshot in
                    let id = snapshot.batch.id
                    GenerationBatchRow(editor: editor, snapshot: snapshot,
                        state: .init(snapshot.journal, hasNotice: noticed.contains(id), isActive: coordinator.activeBatchID == id),
                        isExpanded: Binding(get: { opened.contains(id) }, set: { setOpen(id, $0) }), reveal: reveal)
                        .id(id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .interfaceFont(size: AppTheme.Typography.ui)
            .onAppear { attend(to: attention) }
            .onChange(of: attention) { _, value in attend(to: value) }
            // Runs after the update that opened the row, so the scroll meets its final height.
            .task(id: state.target) {
                guard let target = state.target else { return }
                reveal(target.id, .top)
                state.target = nil
            }
        }
    }

    private func setOpen(_ id: String, _ open: Bool) {
        if open { state.openRows.insert(id) } else { state.openRows.remove(id) }
    }

    private func attend(to value: Attention) {
        state.attend(to: value.notices, error: value.error, batchIDs: Self.snapshots(editor).map(\.batch.id))
    }
}

/// The batches in a panel without a common scroll, in a bounded one of their own.
struct GenerationBatchScrolledList: View {
    let editor: EditorViewModel
    @State private var state = GenerationBatchListState()
    @State private var contentHeight: CGFloat?

    var body: some View {
        if GenerationBatchList.hasContent(editor) {
            ScrollViewReader { scroll in
                SteadyWidthScrollView {
                    GenerationBatchList(editor: editor, state: $state) { scroll.scrollTo($0, anchor: $1) }
                        .padding(.horizontal, AppTheme.Spacing.sm)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .modifier(GenerationBatchScrollLimit(contentHeight: contentHeight))
            }
        }
    }
}

/// One batch of the list; closed, it reads only its title and state.
private struct GenerationBatchRow: View {
    let editor: EditorViewModel
    let snapshot: GenerationBatchStore.Snapshot
    let state: GenerationBatchRowState
    @Binding var isExpanded: Bool
    let reveal: (String, UnitPoint?) -> Void

    var body: some View {
        let id = snapshot.batch.id, title = GenerationBatchPresentation.title(of: snapshot)
        AgentActivityRow(probe: "generation-batch.row." + id, titleProbe: "generation-batch.title." + id, title: title,
            glyph: state.glyph, accessibilityTitle: state.label + ", " + title, isExpanded: $isExpanded) {
            GenerationBatchContent(editor: editor, snapshot: snapshot, scrolls: false, reveal: reveal)
                .padding(.top, AppTheme.Spacing.sm)
        }
        .reviewAcceptanceProbe("generation-batch.row-state." + id, text: state.label)
    }
}

/// The last message about generations, with its details closed.
private struct GenerationBatchMessage: View {
    let coordinator: GenerationBatchCoordinator
    let error: String

    var body: some View {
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
    }
}

/// "4 of 11 images" and, once for the whole batch, how it is made.
private struct GenerationBatchHeader: View {
    let id: String
    let presentation: GenerationBatchPresentation
    var showsProgress = true

    var body: some View {
        // A narrow panel moves the route to its own lines, so model, provider and price stay readable.
        WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: showsProgress) {
            if showsProgress {
                Text(presentation.progress)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .lineLimit(1)
                    .reviewAcceptanceProbe("generation-batch.summary." + id, text: String(presentation.completed))
            }
            Text(presentation.route)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .reviewAcceptanceProbe("generation-batch.route." + id, text: presentation.route)
        }
    }
}

/// Keeps a long list inside its panel and its first line visible while a decision competes for the height.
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
    /// The dock scrolls the tiles itself below its own header; in the AI activity the list around the batches scrolls.
    let scrolls: Bool
    /// Moves the scroll around the batch to a tile; the dock's own scroll needs none.
    var reveal: (String, UnitPoint?) -> Void = { _, _ in }
    /// The tile that takes the focus once the scroll has built it.
    @State private var focusRequest: String?
    @State private var facts: GenerationBatchFacts?
    @State private var loadedRequest: GenerationBatchFacts.Request?
    /// In the list only a row in view reads the project; the dock always shows its batch.
    @State private var isInView = false
    @State private var showsDetails = false
    @State private var tilesHeight: CGFloat?
    @State private var detailsHeight: CGFloat?

    private var coordinator: GenerationBatchCoordinator { editor.generationBatchCoordinator }
    private var id: String { snapshot.batch.id }

    var body: some View {
        let project = coordinator.projectState.state(of: editor)
        let library = project?.library ?? [:]
        let presentation = GenerationBatchPresentation(snapshot: snapshot, facts: facts, progresses: progresses,
            library: project?.libraryIDs ?? [], downloads: project?.downloads ?? [:])
        let isShown = scrolls || isInView
        let request = isShown ? GenerationBatchFacts.Request(snapshot, editor: editor) : nil
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            actions(presentation, library: library)
            if scrolls {
                ScrollViewReader { scroll in
                    scrolled($tilesHeight) { tiles(presentation, library: library) { scroll.scrollTo($0, anchor: $1) } }
                }
            } else {
                tiles(presentation, library: library, reveal: reveal)
            }
            if !scrolls {
                GenerationBatchHeader(id: id, presentation: presentation,
                    showsProgress: GenerationBatchRowState(snapshot.journal, hasNotice: false, isActive: false) != .done)
            }
            footer(presentation)
            if showsDetails, hasDetails(presentation) {
                scrolled($detailsHeight) { details(presentation, library: library) }
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { isInView = $0 }
        .task(id: FactsKey(request: request, isShown: isShown)) {
            guard isShown else { return }
            guard let request else { facts = nil; loadedRequest = nil; return }
            // Scrolling back to an unchanged batch reads nothing again.
            guard request != loadedRequest else { return }
            let loaded = await Task.detached(priority: .utility) { GenerationBatchFacts.load(request) }.value
            if !Task.isCancelled { facts = loaded; loadedRequest = request }
        }
    }

    private struct FactsKey: Equatable {
        let request: GenerationBatchFacts.Request?
        let isShown: Bool
    }

    /// A recorded job moves only while this Mac works on the batch.
    private var progresses: Bool {
        coordinator.attends(to: .running, in: snapshot)
    }

    @ViewBuilder
    private func scrolled<Inner: View>(_ height: Binding<CGFloat?>, @ViewBuilder content: () -> Inner) -> some View {
        if scrolls {
            // The inset keeps a focus ring at the edge visible without moving the tiles off the header's edge.
            SteadyWidthScrollView {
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
    private func actions(_ presentation: GenerationBatchPresentation, library: [String: MediaAsset]) -> some View {
        let notice = coordinator.activityNotices(projectID: editor.projectId).first { $0.batchID == id }
        let continuation = coordinator.continuation(for: snapshot, editor: editor)
        let cancels = snapshot.authorityAvailable && snapshot.journal.executions.contains { $0.state == .queued }
        let cancelReason = cancels ? coordinator.cancelBlockReason : nil
        let pause = coordinator.pausedBatches[id]
        let active = coordinator.activeBatchID == id
        // A failed download has its own action; asking the provider again would only repeat it.
        let preparesAgain = !active && pause?.needsNewRequests == true && cancels
        let continues = !active && !preparesAgain && (continuation == .queuedRequests || (continuation == .recordedJobs && presentation.waiting != nil))
        let continueReason = preparesAgain ? coordinator.prepareAgainBlockReason(batchID: id, editor: editor)
            : continues ? coordinator.continueBlockReason(editor: editor) : nil
        let downloads = presentation.failedDownloads.compactMap { library[$0] }
        if !snapshot.authorityAvailable {
            Text("Execution authority is not available on this Mac. This batch is history only.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("generation-batch.authority-missing." + id,
                    text: "Execution authority is not available on this Mac. This batch is history only.")
        }
        if let pause {
            Text(pause.explanation)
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
        if notice != nil || cancels || continues || preparesAgain || !downloads.isEmpty {
            WrapLayout(spacing: AppTheme.Spacing.md) {
                if !downloads.isEmpty {
                    Button("Retry Download") { editor.generationService.retryDownloads(downloads, editor: editor) }
                        .reviewAcceptanceProbe("generation-batch.retry-download." + id)
                }
                if continues {
                    Button(continuation == .queuedRequests ? "Continue approved requests" : "Resume status checks") {
                        coordinator.continueBatch(batchID: id, editor: editor)
                    }
                    .disabled(continueReason != nil)
                    .accessibilityHint(continueReason ?? "")
                    .reviewAcceptanceProbe((continuation == .queuedRequests ? "generation-batch.continue." : "generation-batch.resume.") + id,
                        state: continueReason == nil)
                }
                if preparesAgain {
                    Button("Prepare again") { coordinator.prepareAgain(batchID: id, editor: editor) }
                        .disabled(continueReason != nil)
                        .accessibilityHint(continueReason ?? "")
                        .reviewAcceptanceProbe("generation-batch.prepare-again." + id, state: continueReason == nil)
                } else if cancels {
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
        if !reasons.isEmpty {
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

    private func tiles(_ presentation: GenerationBatchPresentation, library: [String: MediaAsset],
                       reveal: @escaping (String, UnitPoint?) -> Void) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.ComponentSize.sheetTileMinWidth), spacing: AppTheme.Spacing.smMd, alignment: .top)],
                  alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            ForEach(presentation.tiles) { tile in
                tileView(tile, assets: tile.outputs.compactMap { library[$0] }, order: PictureTabOrder(id: tile.id, request: $focusRequest) { delta in
                    guard let next = PictureTabOrder.neighbor(of: tile.id, by: delta, in: opening(presentation, library: library)) else { return false }
                    reveal(next, nil)
                    focusRequest = next
                    return true
                })
                    .truncationMode(tile.name.contains(" · ") ? .middle : .tail)
                    .reviewAcceptanceProbe("generation-batch.state." + tile.id, text: tile.state.rawValue)
            }
        }
    }

    /// The tiles that open something, in request order.
    private func opening(_ presentation: GenerationBatchPresentation, library: [String: MediaAsset]) -> [String] {
        presentation.tiles.filter { tile in
            guard tile.picture == .output, let first = tile.outputs.lazy.compactMap({ library[$0] }).first else { return false }
            return first.type != .image || (facts?.checked.contains(first.id) == true && editor.mediaViewerImage(first) != nil)
        }.map(\.id)
    }

    @ViewBuilder
    private func tileView(_ tile: GenerationBatchPresentation.Tile, assets: [MediaAsset], order: PictureTabOrder) -> some View {
        if tile.picture == .output, let first = assets.first {
            Group {
                if first.type != .image {
                    GenerationBatchMediaTile(tile: tile, asset: first, order: order) { editor.revealAssetInMedia(first) }
                } else if facts?.checked.contains(first.id) == true {
                    let images = gallery(tile, assets: assets)
                    if let image = images.first {
                        ProductionImageThumbnail(image: image, images: images, backLabel: backLabel, probe: "generation-batch.open." + first.id,
                            tile: .init(caption: tile.caption, help: tile.help, accessibilityLabel: tile.accessibilityLabel), tabOrder: order)
                    }
                } else {
                    GenerationBatchTileFrame(caption: tile.caption) { PhaseWorkingIndicator() }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tile.accessibilityLabel)
                }
            }
            .contextMenu {
                libraryActions(tile, assets: assets)
            }
            .accessibilityActions { libraryActions(tile, assets: assets) }
        } else {
            GenerationBatchTileFrame(caption: tile.caption, muted: tile.picture == .waiting || tile.picture == .canceled) {
                symbol(tile)
            }
            .help(tile.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tile.accessibilityLabel)
        }
    }

    private func libraryActions(_ tile: GenerationBatchPresentation.Tile, assets: [MediaAsset]) -> some View {
        ForEach(Array(assets.enumerated()), id: \.offset) { index, asset in
            Button(assets.count == 1 ? String(localized: "Show in Media Library")
                : String(localized: "Show \(tile.outputName(index)) in Media Library")) { editor.revealAssetInMedia(asset) }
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
            // In the AI activity an inspected object would open the inspector in its place and lose the tile.
            return ProductionImage(id: image.id, home: image.home, root: image.root, path: image.path,
                title: tile.outputName(index), group: tile.id,
                sha256: output?.sha256, object: scrolls ? image.object : nil)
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
                    .help(problem.fix ?? problem.text)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint(problem.fix ?? "")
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

    private func details(_ presentation: GenerationBatchPresentation, library: [String: MediaAsset]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let fix = presentation.problem?.fix { Text(fix).foregroundStyle(AppTheme.Text.primaryColor) }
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
                            ForEach(Array(tile.outputs.enumerated()), id: \.element) { index, output in
                                if let asset = library[output] {
                                    Button("Show \(tile.outputName(index)) in Media Library") { editor.revealAssetInMedia(asset) }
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
    let order: PictureTabOrder
    let open: () -> Void
    @Environment(EditorViewModel.self) private var editor
    @FocusState private var focused: Bool
    @State private var focusIdentity = UUID()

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
        // One Tab stop: with keyboard navigation the button would be a second one.
        .focusable(false)
        .focusable().focused($focused)
        .onKeyPress(.space) { activate(); return .handled }
        .onKeyPress(.return) { activate(); return .handled }
        .modifier(PictureTabStop(order: order, focused: $focused))
        // Keeps Space here instead of starting playback.
        .onChange(of: focused) { _, value in
            if value { editor.focusedImageThumbnail = focusIdentity }
            else if editor.focusedImageThumbnail == focusIdentity { editor.focusedImageThumbnail = nil }
        }
        .onDisappear { if editor.focusedImageThumbnail == focusIdentity { editor.focusedImageThumbnail = nil } }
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
