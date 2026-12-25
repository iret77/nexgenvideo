import NexGenEngine
import SwiftUI

struct ProductionObligationView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: PipelineShotPlanningPromotionStore.Snapshot?
    @State private var names = ProductionReferenceNames()
    /// The card whose choice was changed last; only it offers its confirmation as the primary action.
    @State private var editing: String?
    @State private var loadedHome: URL?
    @State private var failure: String?
    @State private var loading = false
    @State private var generation = UUID()

    private var editable: Bool {
        guard !loading, failure == nil, snapshot?.canAssign == true, loadedHome == editor.workingRoot,
              ["bible", "shotlist"].contains(editor.projectState?.nextPhaseName ?? ""),
              !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    private var unavailableReason: String? {
        ReferenceEditingGuidance.message(editor: editor, allowedPhases: ["bible", "shotlist"], blocksDuringPhaseJob: true)
    }

    private var confirmed: String? {
        failure != nil ? nil : snapshot.flatMap { ProductionReferencePresentation.confirmed($0.draft, resolutions: $0.resolutions) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                    Text("Shot references").interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    if loading { ProgressView().controlSize(.small).accessibilityLabel("Reading production references…") }
                    if let confirmed {
                        Text(confirmed).foregroundStyle(AppTheme.Text.secondaryColor).monospacedDigit()
                            .reviewAcceptanceProbe("production.references.confirmed", text: confirmed)
                    }
                }.lineLimit(1)
                if let failure {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload references") { Task { await load() } }.buttonStyle(InlineActionButtonStyle()).disabled(loading)
                }
                // What was read before a failure may no longer be true, so it is not shown beside the reason.
                if failure == nil, let snapshot, let home = loadedHome, let root = DataRootResolver.dataRoot(of: home) {
                    if let message = snapshot.assignmentMessage {
                        Text(message).foregroundStyle(AppTheme.Text.secondaryColor)
                        Button("Open References", systemImage: "arrow.right") { editor.revealCockpit(.bible) }.buttonStyle(InlineActionButtonStyle())
                    }
                    if let reason = unavailableReason { Text(reason).foregroundStyle(AppTheme.Text.secondaryColor) }
                    if snapshot.draft.shots.allSatisfy({ $0.obligations.isEmpty }) {
                        Text("No additional references are required by this Shot Planning.").foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                    ForEach(Array(snapshot.draft.shots.enumerated()), id: \.element.shotID) { index, shot in
                        ForEach(shot.obligations, id: \.id) { obligation in
                            ProductionObligationRow(shot: shot, obligation: obligation, number: index + 1,
                                snapshot: snapshot, names: names, home: home, dataRoot: root, editable: editable,
                                lockedReason: unavailableReason ?? snapshot.assignmentMessage, editing: $editing)
                                .id(home.path + ":" + shot.shotID + ":" + obligation.id)
                        }
                    }
                } else if !loading, failure == nil {
                    Text("Prepared reference candidates appear during References. Follow the next action in the workflow dock.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }.padding(AppTheme.Spacing.lg).frame(maxWidth: .infinity, alignment: .leading)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .reviewAcceptanceProbe("production.references.workspace")
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
        .onDisappear { generation = UUID() }
    }

    private func load() async {
        let token = UUID(); generation = token
        let home = editor.workingRoot
        if loadedHome != home { snapshot = nil; names = .init(); editing = nil; loadedHome = home }
        loading = true; failure = nil
        defer { if generation == token { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home) else { return }
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            let library = editor.mediaAssets.map { ProductionReferenceNames.LibraryItem(url: $0.url, name: $0.userFacingFilename) }
            let read = try await Task.detached(priority: .userInitiated) { () -> (PipelineShotPlanningPromotionStore.Snapshot, ProductionReferenceNames)? in
                let path = root.appendingPathComponent(PipelineShotPlanningPromotionStore.preparationPath)
                if !FileManager.default.fileExists(atPath: path.path),
                   (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) == nil {
                    return nil
                }
                let value = try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root)
                return (value, try ProductionReferenceNames.read(value.assets, library: library, dataRoot: root))
            }.value
            guard generation == token, !Task.isCancelled, editor.workingRoot == home else { return }
            if read == nil, snapshot != nil { throw ToolError("The prepared references are no longer available. Restore them before assigning a shot.") }
            snapshot = read?.0; names = read?.1 ?? .init()
        } catch {
            guard generation == token, !Task.isCancelled, editor.workingRoot == home else { return }
            failure = error.localizedDescription
        }
    }
}

/// One shot's requirement: its candidates as tiles, the recorded choice and, once something differs from it, the confirmation.
private struct ProductionObligationRow: View {
    let shot: ShotPlanningDraftV1.ShotIntent
    let obligation: ShotPlanningDraftV1.Obligation
    let number: Int
    let snapshot: PipelineShotPlanningPromotionStore.Snapshot
    let names: ProductionReferenceNames
    let home: URL
    let dataRoot: URL
    let editable: Bool
    /// Why nothing can be chosen while `editable` is false.
    let lockedReason: String?
    @Binding var editing: String?
    @Environment(EditorViewModel.self) private var editor
    @State private var baseline: PipelineShotPlanningPromotionStore.Snapshot
    @State private var assetID: String
    @State private var skip: Bool
    @State private var sourceStart: String
    @State private var sourceEnd: String
    @State private var saving = false
    @State private var failure: String?
    @State private var showsDetails = false
    @State private var inspectingGeometry = false
    @State private var playing: ProductionReferenceCandidate?

    init(shot: ShotPlanningDraftV1.ShotIntent, obligation: ShotPlanningDraftV1.Obligation, number: Int,
         snapshot: PipelineShotPlanningPromotionStore.Snapshot, names: ProductionReferenceNames, home: URL, dataRoot: URL,
         editable: Bool, lockedReason: String?, editing: Binding<String?>) {
        self.shot = shot; self.obligation = obligation; self.number = number; self.snapshot = snapshot
        self.names = names; self.home = home; self.dataRoot = dataRoot; self.editable = editable
        self.lockedReason = lockedReason; _editing = editing
        _baseline = State(initialValue: snapshot)
        let resolution = snapshot.resolutions.first { $0.shotID == shot.shotID && $0.obligationID == obligation.id }
        if case .asset(let id, _) = resolution?.outcome { _assetID = State(initialValue: id) } else { _assetID = State(initialValue: "") }
        if case .skipped = resolution?.outcome { _skip = State(initialValue: true) } else { _skip = State(initialValue: false) }
        let range = snapshot.sourceRanges[shot.shotID]
        _sourceStart = State(initialValue: range.map { ProductionTimeEntry.seconds($0.startTicks, timebase: $0.timebase) } ?? "0")
        _sourceEnd = State(initialValue: Self.endText(range))
    }

    /// What the user edits; a change of any part makes this the card being edited.
    private struct Edit: Equatable {
        let choice: ProductionReferenceChoice
        let start: String
        let end: String
    }

    private var key: String { shot.shotID + "." + obligation.id }
    private var title: String { ProductionReferencePresentation.title(shot: number, obligation: obligation, names: names) }
    private var candidates: [ProductionReferenceCandidate] {
        ProductionReferencePresentation.candidates(baseline.eligibleAssets(shotID: shot.shotID, obligationID: obligation.id), names: names)
    }
    private var selected: AssetGraphNodeV1? {
        baseline.eligibleAssets(shotID: shot.shotID, obligationID: obligation.id).first { $0.id == assetID }
    }
    private var stale: Bool { baseline.fingerprint != snapshot.fingerprint }
    private var canChoose: Bool { editable && !stale }
    private var canEdit: Bool { canChoose && !saving }
    private var resolution: ShotPlanningPromotionV1.Resolution? {
        baseline.resolutions.first { $0.shotID == shot.shotID && $0.obligationID == obligation.id }
    }
    private var recorded: ProductionReferenceChoice {
        .recorded(baseline.resolutions, ranges: baseline.sourceRanges, shotID: shot.shotID, obligation: obligation)
    }
    private var recordedID: String? { if case .asset(let id, _) = recorded { id } else { nil } }
    private var choice: ProductionReferenceChoice {
        if skip { return .alternative(reason: obligation.allowedSkipReason ?? "") }
        return assetID.isEmpty ? .open : .asset(id: assetID, range: try? selection())
    }
    private var changed: Bool { choice != recorded }
    private var selectionError: String? {
        do { _ = try selection(); return nil } catch { return error.localizedDescription }
    }
    private var unavailableReason: String? {
        if stale { return "Reload this reference before choosing." }
        if !editable { return lockedReason ?? "The references are being read." }
        return nil
    }

    var body: some View {
        let candidates = candidates
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            header
            if showsDetails {
                Text(obligation.requirement).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("production.references.requirement." + key, state: true, text: obligation.requirement)
            }
            if stale {
                Text("The prepared references changed. Review the latest choices before confirming this assignment.")
                    .foregroundStyle(AppTheme.Text.secondaryColor).fixedSize(horizontal: false, vertical: true)
                Button("Reload this reference") { reload() }.buttonStyle(InlineActionButtonStyle()).disabled(saving)
                    .reviewAcceptanceProbe("production.references.reload." + key)
            }
            if candidates.isEmpty {
                if obligation.required { problem("No prepared asset satisfies this requirement yet.") }
                else { Text("No prepared asset satisfies this requirement yet.").foregroundStyle(AppTheme.Text.secondaryColor) }
            } else {
                if let recordedID, !candidates.contains(where: { $0.id == recordedID }) {
                    problem("The confirmed asset is no longer available. Choose another one.")
                }
                tiles(candidates)
            }
            if !skip, let current = candidates.first(where: { $0.id == assetID }) { controls(for: current) }
            if let alternative = obligation.allowedSkipReason, !obligation.required { planned(alternative) }
            if changed, let selectionError {
                Text(selectionError).foregroundStyle(AppTheme.Text.secondaryColor).fixedSize(horizontal: false, vertical: true)
            }
            if let failure {
                Text(failure).foregroundStyle(AppTheme.Status.errorColor).fixedSize(horizontal: false, vertical: true)
            }
            if changed || saving { confirmation }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Background.raisedColor, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .background { AppTheme.Background.clearColor.reviewAcceptanceProbe("production.references.asset." + key, text: skip ? "" : assetID) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onChange(of: snapshot) { _, value in
            let next = value.resolutions.first { $0.shotID == shot.shotID && $0.obligationID == obligation.id }
            if value.preparation == baseline.preparation, value.draft == baseline.draft, value.timing == baseline.timing,
               value.assets == baseline.assets, next == resolution, value.sourceRanges[shot.shotID] == baseline.sourceRanges[shot.shotID] {
                baseline = value
            }
        }
        .onChange(of: Edit(choice: choice, start: sourceStart, end: sourceEnd)) { _, _ in
            if changed { editing = key } else if editing == key { editing = nil }
        }
        .onChange(of: assetID) { _, value in startRange(for: value) }
        .sheet(item: $playing) { item in
            ProductionVideoInspectionView(reference: item.reference, dataRoot: dataRoot, title: title + " · " + item.name, sourceRange: shownRange(item))
        }
        .sheet(isPresented: $inspectingGeometry) {
            VStack(spacing: AppTheme.Spacing.md) {
                HStack { Spacer(); Button("Done") { inspectingGeometry = false }.keyboardShortcut(.cancelAction) }
                    .padding(.horizontal, AppTheme.Spacing.lg)
                SpatialSceneWorkspaceView()
            }.padding(.vertical, AppTheme.Spacing.lg)
                .frame(width: AppTheme.Layout.productionDecisionReviewWidth, height: AppTheme.Layout.productionDecisionReviewHeight)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text(title).fontWeight(AppTheme.FontWeight.semibold).lineLimit(1).truncationMode(.tail).help(title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: AppTheme.Spacing.sm)
            DisclosureSection(probe: "production.references.details." + key, isExpanded: $showsDetails,
                accessibilityTitle: Text("Details for \(title)"), content: { EmptyView() }) {
                Text("Details").foregroundStyle(AppTheme.Text.secondaryColor)
            }.fixedSize()
        }
    }

    private func tiles(_ candidates: [ProductionReferenceCandidate]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.ComponentSize.sheetTileMinWidth), spacing: AppTheme.Spacing.sm)],
                  alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ForEach(candidates) { candidate in
                ProductionReferenceTile(candidate: candidate, content: candidate.picture(root: dataRoot, range: shownRange(candidate)),
                    recorded: candidate.id == recordedID, selected: !skip && candidate.id == assetID, unavailableReason: canChoose ? nil : unavailableReason,
                    image: image(candidate), probe: key + "." + candidate.id,
                    select: { if canEdit { skip = false; assetID = candidate.id } },
                    open: { open(candidate) })
            }
        }
    }

    @ViewBuilder private func controls(for candidate: ProductionReferenceCandidate) -> some View {
        if obligation.kind == .sourceFootage {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.md) { rangeFields; play(candidate) }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) { rangeFields; play(candidate) }
            }
        } else if candidate.asset.modality == .geometry {
            Button("Inspect location geometry…") { inspectingGeometry = true }.buttonStyle(InlineActionButtonStyle())
        }
    }

    @ViewBuilder private var rangeFields: some View {
        LabeledContent("Source start (seconds)") {
            TextField("Source start (seconds)", text: $sourceStart).labelsHidden().frame(minWidth: AppTheme.ComponentSize.sheetTileMinWidth)
        }.lineLimit(1).disabled(!canEdit)
        LabeledContent("Source end (seconds)") {
            TextField("Source end (seconds)", text: $sourceEnd).labelsHidden().frame(minWidth: AppTheme.ComponentSize.sheetTileMinWidth)
        }.lineLimit(1).disabled(!canEdit)
    }

    private func play(_ candidate: ProductionReferenceCandidate) -> some View {
        Button("Play source video") { open(candidate) }.buttonStyle(InlineActionButtonStyle()).fixedSize()
            .disabled(selectionError != nil).help(selectionError ?? "Play exactly the selected range.")
            .accessibilityHint(selectionError ?? "")
            .reviewAcceptanceProbe("production.input.video.open." + candidate.id, state: selectionError == nil)
    }

    private func planned(_ alternative: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Toggle("Use the planned alternative", isOn: $skip).disabled(!canEdit)
                if case .alternative = recorded {
                    Image(systemName: FilmTileView.Mark.chosen.symbol).foregroundStyle(FilmTileView.Mark.chosen.color)
                        .accessibilityLabel("Confirmed alternative").help("Confirmed alternative")
                }
            }
            Text(alternative).foregroundStyle(AppTheme.Text.secondaryColor).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var confirmation: some View {
        let reason = selectionError ?? unavailableReason
        return HStack {
            Spacer(minLength: AppTheme.Spacing.none)
            Button(saving ? "Confirming…" : "Confirm reference choice") { Task { await save() } }
                .buttonStyle(.capsule(editing == key ? .prominent : .secondary, size: .regular))
                .disabled(saving || reason != nil).help(reason ?? "").accessibilityHint(reason ?? "")
                .reviewAcceptanceProbe("production.references.confirm." + key, state: canEdit && selectionError == nil && changed)
        }
    }

    private func problem(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: FilmTileView.Mark.problem.symbol).foregroundStyle(FilmTileView.Mark.problem.color)
        }.reviewAcceptanceProbe("production.references.problem." + key, text: text)
    }

    private func image(_ candidate: ProductionReferenceCandidate) -> ProductionImage? {
        guard candidate.asset.modality == .image else { return nil }
        return .init(id: "production.reference." + key + "." + candidate.id, home: home, root: dataRoot, path: candidate.asset.path,
            title: title + " · " + candidate.name, group: key, sha256: candidate.asset.sha256)
    }

    /// Plays a video or opens the geometry; the tile itself shows an image large.
    private func open(_ candidate: ProductionReferenceCandidate) {
        switch candidate.asset.modality {
        case .video: if obligation.kind != .sourceFootage || candidate.id != assetID || selectionError == nil { playing = candidate }
        case .geometry: inspectingGeometry = true
        case .image, .audio: break
        }
    }

    /// The selected footage shows the range being edited, the recorded footage its recorded range.
    private func shownRange(_ candidate: ProductionReferenceCandidate) -> ProductionInputRange? {
        guard obligation.kind == .sourceFootage else { return nil }
        let edited = !skip && candidate.id == assetID ? try? selection() : nil
        let saved = baseline.sourceRanges[shot.shotID].flatMap { $0.source.path == candidate.asset.path && $0.source.sha256 == candidate.asset.sha256 ? $0 : nil }
        return (edited ?? saved).map { .init(timebase: $0.timebase, startTicks: $0.startTicks, durationTicks: $0.durationTicks) }
    }

    private func startRange(for value: String) {
        guard obligation.kind == .sourceFootage, let asset = selected, asset.id == value else { return }
        if let range = baseline.sourceRanges[shot.shotID], range.source.path == asset.path, range.source.sha256 == asset.sha256 {
            sourceStart = ProductionTimeEntry.seconds(range.startTicks, timebase: range.timebase); sourceEnd = Self.endText(range)
        } else {
            sourceStart = "0"
            if shot.sourceMode == .imported, let timing = baseline.timing.shots.first(where: { $0.id == shot.shotID }) {
                sourceEnd = ProductionTimeEntry.seconds(timing.durationTicks, timebase: baseline.timing.timebase)
            } else if let duration = asset.durationSeconds,
                      let end = try? ProductionTimeEntry.containedEndTicks(duration, timebase: baseline.timing.timebase) {
                sourceEnd = ProductionTimeEntry.seconds(end, timebase: baseline.timing.timebase)
            } else { sourceEnd = "" }
        }
    }

    private func selection() throws -> SourceFootageRangeV1? {
        if skip {
            guard !obligation.required, obligation.allowedSkipReason != nil else { throw ToolError("This reference is required.") }
            return nil
        }
        guard let asset = selected else { throw ToolError("Choose a prepared asset.") }
        guard obligation.kind == .sourceFootage else { return nil }
        let timebase = baseline.timing.timebase
        let start = try ProductionTimeEntry.ticks(sourceStart, timebase: timebase)
        let end = try ProductionTimeEntry.ticks(sourceEnd, timebase: timebase)
        guard end > start, let duration = asset.durationSeconds, timebase.seconds(for: end) <= duration else {
            throw ToolError("Choose a start and end inside this source video.")
        }
        if shot.sourceMode == .imported, let timing = baseline.timing.shots.first(where: { $0.id == shot.shotID }), end - start != timing.durationTicks {
            throw ToolError("Choose exactly \(ProductionTimeEntry.seconds(timing.durationTicks, timebase: timebase)) seconds to match this shot.")
        }
        let value = SourceFootageRangeV1(source: .init(id: asset.id, role: "core.production-asset", path: asset.path, sha256: asset.sha256),
            timebase: timebase, startTicks: start, durationTicks: end - start)
        try value.validate()
        return value
    }

    private func save() async {
        guard canEdit else { return }
        let home = editor.workingRoot
        saving = true; failure = nil
        defer { saving = false }
        do {
            let range = try selection()
            try await PipelineShotPlanningPromotionStore.recordResolution(shotID: shot.shotID, obligationID: obligation.id,
                assetID: skip ? nil : assetID, skipReason: skip ? obligation.allowedSkipReason : nil, sourceInputRange: range,
                expectedDraftFingerprint: baseline.preparation.draft.sha256, expectedPreparationFingerprint: baseline.fingerprint, editor: editor)
            guard editor.workingRoot == home else { return }
            let root = dataRoot
            let fresh = try await Task.detached(priority: .userInitiated) {
                try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root)
            }.value
            guard editor.workingRoot == home, !Task.isCancelled else { return }
            baseline = fresh
            if editing == key { editing = nil }
        } catch { if editor.workingRoot == home { failure = error.localizedDescription } }
    }

    private func reload() {
        baseline = snapshot; failure = nil
        switch resolution?.outcome {
        case .asset(let id, _): assetID = id; skip = false
        case .skipped: assetID = ""; skip = true
        case nil: assetID = ""; skip = false
        }
        let range = baseline.sourceRanges[shot.shotID]
        sourceStart = range.map { ProductionTimeEntry.seconds($0.startTicks, timebase: $0.timebase) } ?? "0"
        sourceEnd = Self.endText(range)
    }

    private static func endText(_ range: SourceFootageRangeV1?) -> String {
        guard let range else { return "" }
        let end = range.startTicks.addingReportingOverflow(range.durationTicks)
        return end.overflow ? "" : ProductionTimeEntry.seconds(end.partialValue, timebase: range.timebase)
    }
}

/// A candidate as a sheet tile. A click selects it; Space and its own control show it large.
private struct ProductionReferenceTile: View {
    let candidate: ProductionReferenceCandidate
    let content: ProductionPictureContent
    let recorded: Bool
    let selected: Bool
    /// Why it cannot be selected now; it stays visible and can still be shown large.
    let unavailableReason: String?
    /// Nil for a video or geometry, which `open` shows.
    let image: ProductionImage?
    let probe: String
    let select: () -> Void
    let open: () -> Void
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.productionImagePresenter) private var present
    @Environment(\.projectPalette) private var palette
    @FocusState private var focused: Bool
    @State private var focusIdentity = UUID()

    private var spoken: String {
        ([candidate.name] + candidate.details + (recorded ? ["Confirmed"] : [])).joined(separator: ", ")
    }

    var body: some View {
        Button { focused = true; select() } label: { face }
            .buttonStyle(FilmTileButtonStyle())
            .focusable().focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.return) { select(); return .handled }
            .onKeyPress(.space) { select(); enlarge(); return .handled }
            .modifier(ImageViewerFocusReturn(focused: focused, identity: focusIdentity) { focused = true })
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(unavailableReason ?? "")
            .help(([candidate.name] + candidate.details + [unavailableReason].compactMap { $0 }).joined(separator: "\n"))
            .reviewAcceptanceProbe("production.references.choice." + probe, state: unavailableReason == nil,
                text: [selected ? "selected" : nil, recorded ? "confirmed" : nil].compactMap { $0 }.joined(separator: "|"))
            .overlay(alignment: .topTrailing) {
                if selected, candidate.asset.modality != .geometry {
                    enlargeControl.frame(height: AppTheme.ComponentSize.sheetTileHeight, alignment: .bottomTrailing)
                }
            }
    }

    private var face: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ZStack {
                AppTheme.Background.previewCanvasColor
                if candidate.asset.modality == .geometry {
                    Image(systemName: "cube.transparent").interfaceFont(size: AppTheme.Typography.title)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                } else {
                    ProductionPictureView(content: content, probe: "production.references.picture." + probe) { FilmTileImage(picture: $0) }
                }
            }
            .frame(height: AppTheme.ComponentSize.sheetTileHeight)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(selected ? palette.accent : AppTheme.Background.clearColor, lineWidth: AppTheme.BorderWidth.thick))
            .overlay(alignment: .topTrailing) {
                if recorded {
                    Image(systemName: FilmTileView.Mark.chosen.symbol)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(FilmTileView.Mark.chosen.color)
                        .shadow(AppTheme.Shadow.control)
                        .padding(AppTheme.Spacing.xs)
                }
            }
            Text(candidate.name)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
                .lineLimit(1).truncationMode(.tail)
        }
    }

    @ViewBuilder private var enlargeControl: some View {
        if let image {
            ProductionPictureOpenButton(image: image, backLabel: "Shot references", probe: "production.references.enlarge." + probe) { glyph(.enlarge) }
        } else {
            Button(action: open) { glyph(.enlarge) }.buttonStyle(FilmTileButtonStyle())
                .help("Play \(candidate.name)").accessibilityLabel("Play \(candidate.name)")
                .reviewAcceptanceProbe("production.references.enlarge." + probe)
        }
    }

    private func glyph(_ control: ImageViewerControl) -> some View {
        Image(systemName: control.systemImage)
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .shadow(AppTheme.Shadow.control)
            .padding(AppTheme.Spacing.xs)
            .contentShape(Rectangle())
    }

    private func enlarge() {
        if let image { editor.openPicture(image, backLabel: "Shot references", returningFocusTo: focusIdentity, presenter: present) }
        else { open() }
    }
}
