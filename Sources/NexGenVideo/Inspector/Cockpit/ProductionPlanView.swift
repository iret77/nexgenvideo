import NexGenEngine
import SwiftUI

struct ProductionPlanView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: ProductionPlanPresentation.Snapshot?
    @State private var pictures: [String: ProductionShotPicture] = [:]
    @State private var song: StoryboardBoardSong?
    @State private var loadedHome: URL?
    @State private var failure: String?
    @State private var loading = false
    @State private var generation = 0
    @State private var filter: ExecutionSourceModeV1?
    @State private var viewportHeight: CGFloat = .infinity
    @State private var assigningReferences = false
    /// A reference shown large inside its sheet instead of behind it.
    @State private var referenceImage: ProductionImagePresentation?
    @State private var technicalEdit: TechnicalEdit?

    private struct TechnicalEdit: Identifiable {
        let id: String
        let number: Int
        let home: URL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            // The actions keep their one-line labels; a column too narrow for one row puts them below the filter.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.md) {
                    sourceFilter
                    Spacer(minLength: AppTheme.Spacing.sm)
                    actions
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    sourceFilter
                    HStack(spacing: AppTheme.Spacing.none) {
                        Spacer(minLength: AppTheme.Spacing.none)
                        actions
                    }
                }
            }.padding(.horizontal, AppTheme.Spacing.lg)
            if let failure {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload Shot List") { Task { await load() } }.buttonStyle(InlineActionButtonStyle())
                }.padding(.horizontal, AppTheme.Spacing.lg)
            }
            if let snapshot {
                shots(snapshot)
            } else if failure == nil, let work = editor.phaseWork(for: "shotlist") {
                PhaseWorkingView(work: work)
            } else if !loading, failure == nil {
                CockpitStateView.empty(icon: "list.bullet.rectangle", title: "No Shot List yet",
                    message: "Complete Shot Planning and References to resolve each shot's sources, references and production model.")
            }
        }
        .padding(.top, AppTheme.Spacing.md)
        .interfaceFont(size: AppTheme.Typography.ui)
        .reviewAcceptanceProbe("production.plan.workspace")
        .preference(key: ProductionShotCountKey.self, value: snapshot?.projection.shots.count)
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
        .onChange(of: editor.productionPlanSelection) { old, new in
            resolvePicture(new)
            if let request = new?.editRequest, request != old?.editRequest { edit(new) }
        }
        .sheet(item: $technicalEdit, onDismiss: { Task { await load() } }) { item in
            ProductionPlanTechnicalEditor(shotID: item.id, number: item.number, home: item.home).environment(editor)
        }
        .sheet(isPresented: $assigningReferences, onDismiss: { referenceImage = nil }) {
            VStack(spacing: AppTheme.Spacing.sm) {
                HStack { Spacer(); Button("Done") { assigningReferences = false }
                    .keyboardShortcut(referenceImage == nil ? KeyboardShortcut.cancelAction : nil) }
                    .padding(.horizontal, AppTheme.Spacing.lg).padding(.top, AppTheme.Spacing.md)
                ProductionObligationView().environment(editor)
                    .modifier(ProductionImageViewerHost(presentation: $referenceImage))
            }.frame(width: AppTheme.Layout.productionDecisionReviewWidth, height: AppTheme.Layout.productionDecisionReviewHeight)
        }
    }

    private var sourceFilter: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Picker("Source", selection: $filter) {
                Text("All sources").tag(ExecutionSourceModeV1?.none)
                ForEach(ExecutionSourceModeV1.allCases, id: \.self) { mode in
                    Text(ProductionPlanPresentation.sourceLabel(mode)).tag(Optional(mode))
                }
            }.pickerStyle(.menu).labelsHidden()
            if loading { ProgressView().controlSize(.small) }
        }.fixedSize()
    }

    private var actions: some View {
        HStack(spacing: AppTheme.Spacing.lg) {
            Button("Open Shot Planning", systemImage: "arrow.right") { editor.revealCockpit(.shotPlanning) }
            Button("Inspect references…") { assigningReferences = true }
        }.buttonStyle(InlineActionButtonStyle()).fixedSize()
    }

    private func shots(_ snapshot: ProductionPlanPresentation.Snapshot) -> some View {
        let tiles = ProductionPlanPresentation.tiles(snapshot.projection, board: snapshot.storyboard.timing,
            problems: Set(snapshot.inventory.shots.filter { !$0.problems.isEmpty }.map(\.shotID)), pictures: pictures, source: filter)
        return SteadyWidthScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                if editor.declaredPluginName == "musicvideo", let home = loadedHome, let root = DataRootResolver.dataRoot(of: home) {
                    MusicvideoProductionReviewView(snapshot: snapshot, pictures: pictures, home: home, dataRoot: root)
                }
                ForEach(snapshot.continuity.exceptions(snapshot.projection.shots.map(\.id))) { exception in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text(exception.title).fontWeight(AppTheme.FontWeight.medium)
                        Text(exception.detail).foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("production.plan.exception." + exception.id, text: exception.detail)
                }
                ForEach(ProductionPlanPresentation.groups(tiles, song: song)) { group in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                        if let section = group.section { FilmTileHeading(title: section.label ?? "Section \(section.index + 1)") }
                        FilmTileGrid {
                            ForEach(group.tiles) { tile in
                                ProductionShotTileButton(tile: tile, selected: isSelected(tile),
                                    maxHeight: viewportHeight - 2 * AppTheme.Spacing.lg) { select(tile, in: snapshot) }
                            }
                        }
                    }
                }
                if tiles.isEmpty { Text("No shots use this source.").foregroundStyle(AppTheme.Text.secondaryColor) }
            }
            .padding(.horizontal, AppTheme.Spacing.lg).padding(.bottom, AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
    }

    private func isSelected(_ tile: ProductionShotTile) -> Bool {
        editor.productionPlanSelection?.home == editor.workingRoot && editor.productionPlanSelection?.shotID == tile.id
    }

    private func select(_ tile: ProductionShotTile, in snapshot: ProductionPlanPresentation.Snapshot) {
        guard let home = editor.workingRoot, home == loadedHome else { return }
        editor.productionPlanSelection = .init(home: home, snapshot: snapshot, shotID: tile.id, picture: tile.picture, reloading: loading)
        editor.inspectProductionShot()
        editor.revealInspector()
    }

    /// A shot opened from another object arrives without its picture.
    private func resolvePicture(_ selection: ProductionPlanSelection?) {
        guard let selection, selection.picture == nil, !loading, selection.home == loadedHome, selection.snapshot == snapshot else { return }
        editor.productionPlanSelection?.picture = pictures[selection.shotID] ?? .missing
    }

    private func edit(_ selection: ProductionPlanSelection?) {
        guard let selection, selection.shot.map({ $0.sourceMode != .imported }) == true,
              ProductionPlanEditing.unavailableReason(editor, home: loadedHome, loading: loading, failed: failure != nil,
                  marked: selection.snapshot.needsRepair) == nil else { return }
        technicalEdit = .init(id: selection.shotID, number: selection.snapshot.number(selection.shotID) ?? 0, home: selection.home)
    }

    private func load() async {
        generation += 1
        let token = generation
        let home = editor.workingRoot
        let selected = editor.productionPlanSelection?.home == home ? editor.productionPlanSelection?.shotID : nil
        if loadedHome != home {
            snapshot = nil; pictures = [:]; song = nil; loadedHome = home; editor.productionPlanSelection = nil
            failure = nil
        }
        let hadPlan = snapshot != nil || failure != nil
        loading = true; failure = nil
        if editor.productionPlanSelection != nil { editor.productionPlanSelection?.reloading = true }
        defer { if token == generation { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home) else {
            // A plan that was shown before is not silently replaced by an empty list.
            if hadPlan { failure = String(localized: "The project's data folder can no longer be found. Restore it, then reload the Shot List.") }
            snapshot = nil; pictures = [:]; song = nil
            editor.productionPlanSelection = nil
            return
        }
        let framesApproved = editor.projectState?.phases.contains { $0.phase == "frames" && $0.approved && $0.approvalCurrent } == true
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            let value = try await Task.detached(priority: .userInitiated) {
                try ProductionPlanPresentation.load(dataRoot: root).map { snapshot in
                    (snapshot, ProductionPlanPresentation.pictures(snapshot, framesApproved: framesApproved, dataRoot: root),
                     ProductionPlanPresentation.song(snapshot, dataRoot: root))
                }
            }.value
            guard token == generation, editor.workingRoot == home, !Task.isCancelled else { return }
            snapshot = value?.0; pictures = value?.1 ?? [:]; song = value?.2
            // The user may have chosen another shot while this read ran.
            let shotID = editor.productionPlanSelection?.home == home ? editor.productionPlanSelection?.shotID ?? selected : selected
            if let value, let shotID, value.0.projection.shots.contains(where: { $0.id == shotID }) {
                editor.productionPlanSelection = .init(home: home, snapshot: value.0, shotID: shotID, picture: value.1[shotID] ?? .missing)
            } else {
                editor.productionPlanSelection = nil
            }
        } catch {
            guard token == generation, editor.workingRoot == home, !Task.isCancelled else { return }
            failure = error.localizedDescription
            // The former plan may no longer be true, so nothing of it stays visible beside the reason.
            snapshot = nil; pictures = [:]; song = nil
            editor.productionPlanSelection = nil
        }
    }
}

/// A shot tile as one control that opens the shot in the inspector.
private struct ProductionShotTileButton: View {
    let tile: ProductionShotTile
    let selected: Bool
    let maxHeight: CGFloat
    let action: () -> Void
    @FocusState private var focused: Bool
    @State private var focusIdentity = UUID()

    var body: some View {
        ProductionPictureView(content: tile.picture.content, probe: "production.plan.picture." + tile.id) { picture in
            Button(action: action) {
                FilmTileView(title: tile.title, time: tile.time, picture: picture, mark: tile.hasProblem ? .problem : nil,
                             selected: selected, maxHeight: maxHeight)
            }
            .buttonStyle(FilmTileButtonStyle())
            // Space on the focused tile opens the shot instead of starting playback.
            .focused($focused)
            .onKeyPress(keys: [.space, .return]) { _ in action(); return .handled }
            .modifier(ImageViewerFocusReturn(focused: focused, identity: focusIdentity) { focused = true })
            .help(tile.description(picture).joined(separator: "\n"))
            .accessibilityLabel(([tile.title, tile.time] + tile.description(picture)).joined(separator: ", "))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .reviewAcceptanceProbe("production.plan.select." + tile.id)
    }
}

struct ProductionPlanInspector: View {
    let selection: ProductionPlanSelection
    @Environment(EditorViewModel.self) private var editor

    private var snapshot: ProductionPlanPresentation.Snapshot { selection.snapshot }
    private var projection: ProductionPlanProjectionV1 { snapshot.projection }

    var body: some View {
        SteadyWidthScrollView {
            if let shot = selection.shot, let timing = selection.timing {
                let number = snapshot.number(shot.id) ?? 0
                let routing = snapshot.inventory.shots.first { $0.shotID == shot.id }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    picture(title: "Shot \(number)")
                    Text("Shot \(number)")
                        .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        row("Time", ProductionPlanPresentation.time(timing, timebase: projection.timebase))
                        row("Camera", ProductionPlanPresentation.camera(shot.camera))
                        row("Source", ProductionPlanPresentation.sourceLabel(shot.sourceMode))
                        if let route = routing?.route,
                           let model = ProductionPlanPresentation.modelName(route.offering.catalogModelID,
                               displayName: ModelRegistry.displayName(for: route.offering.catalogModelID),
                               catalogLoaded: ModelCatalog.shared.isLoaded) { row("Model", model) }
                    }
                    if routing?.problems.isEmpty == false {
                        Label {
                            Text(ProductionPlanPresentation.problemConsequence).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppTheme.Status.errorColor)
                        }.reviewAcceptanceProbe("production.plan.problem." + shot.id, text: routing?.problems.joined(separator: "\n"))
                    }
                    DisclosureSection("Action", probe: "production.plan.action." + shot.id) { action(shot) }
                    DisclosureSection("Inputs", probe: "production.plan.inputs." + shot.id) { inputs(shot, timing: timing, routing: routing) }
                    DisclosureSection("Continuity", probe: "production.plan.continuity." + shot.id) { continuity(shot) }
                    DisclosureSection("Notes", probe: "production.plan.notes." + shot.id) { notes(shot) }
                    ProductionObjectLinksView(target: .shot(shot.id))
                    if shot.sourceMode != .imported { settings(shot) }
                }
                .padding(AppTheme.Spacing.md).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        // Another shot starts at its picture with every section closed.
        .id(selection.shotID)
    }

    @ViewBuilder
    private func picture(title: String) -> some View {
        let shown = selection.picture
        switch shown {
        case .frame(let value), .sketch(let value):
            ProductionPictureOpenButton(image: .init(id: "production.shot." + selection.shotID, home: selection.home, root: value.root,
                    path: value.path, title: title + " · " + (shown?.name ?? ""), group: selection.shotID, sha256: value.sha256),
                backLabel: "Shot List", probe: "production.plan.enlarge." + selection.shotID) { face }
        default:
            face.help(shown?.name ?? "")
                .accessibilityElement(children: .ignore).accessibilityLabel(shown?.name ?? "")
        }
        if case .unavailable(let reason)? = shown {
            Text(reason).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var face: some View {
        ProductionPictureView(content: selection.picture?.content ?? .missing, maxPixels: ProductionPictureLoader.previewPixels,
            probe: "production.plan.inspector.picture." + selection.shotID) { FilmTilePicture(picture: $0) }
    }

    private func action(_ shot: ExecutionShotV1) -> some View {
        Group {
            Text(shot.primaryAction).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("production.plan.action.text." + shot.id, state: true, text: shot.primaryAction)
            if !shot.timedActionBeats.isEmpty {
                field("Beats", shot.timedActionBeats.map { PackSurfaceFormat.position($0.timeSeconds) + " · " + $0.action }.joined(separator: "\n"))
            }
            field("Start state", shot.startState.summary)
            field("End state", shot.endState.summary)
            if !shot.blocking.isEmpty {
                field("Blocking", ProductionPlanPresentation.blocking(shot, names: snapshot.names))
            }
            if let placement = shot.camera.placement { field("Camera placement", placement) }
            if let endpoint = shot.camera.endpoint { field("Camera end", endpoint) }
        }
    }

    @ViewBuilder
    private func inputs(_ shot: ExecutionShotV1, timing: ProductionPlanProjectionV1.ShotTiming,
                        routing: PipelineProductionPlanReadStore.Shot?) -> some View {
        ForEach(routing?.problems ?? [], id: \.self) { problem in
            Text(problem).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(routing?.plannedInputs ?? []) { input in
            if input.materializationDeferred {
                field(input.label, input.id == "predecessor-frame" || input.id == "source-video"
                    ? "Uses the selected predecessor Take." : "Uses the approved image from Frames.")
            } else {
                Text(input.label)
            }
        }
        if let chain = projection.chains.first(where: { $0.shotID == shot.id }) {
            field("Predecessor", "\(chain.kind == .frameContinuation ? "Continues the last frame of" : "Extends the video from") Shot \(snapshot.number(chain.predecessorShotID) ?? 0)")
        }
        if let footage = ProductionPlanPresentation.footageName(shot, projection: projection) { field("Footage", footage) }
        if let range = ProductionPlanPresentation.footageRange(shot, projection: projection) {
            field("Source range", span(range.startTicks, range.durationTicks, range.timebase))
        }
        if let native = timing.nativeDurationTicks, native != timing.durationTicks {
            field(ProductionPlanPresentation.nativeLengthLabel(shot.sourceMode),
                  ProductionPlanPresentation.duration(projection.timebase.seconds(for: native)))
            // Imported footage already shows this range as its source range.
            if shot.sourceMode != .imported { field("Used range", span(timing.sourceInTicks, timing.durationTicks, projection.timebase)) }
        }
        ForEach(snapshot.draft.shots.first { $0.shotID == shot.id }?.obligations ?? [], id: \.id) { obligation in
            field(snapshot.names.subject(obligation.subject), obligation.requirement)
        }
        if let route = routing?.route {
            field("Provider", ProductionPlanPresentation.provider(route.offering.providerID))
            Text(ProductionPlanPresentation.costNote)
                .foregroundStyle(AppTheme.Text.secondaryColor).fixedSize(horizontal: false, vertical: true)
                .reviewAcceptanceProbe("production.plan.cost." + shot.id, state: true, text: ProductionPlanPresentation.costNote)
        }
    }

    @ViewBuilder
    private func continuity(_ shot: ExecutionShotV1) -> some View {
        let plan = snapshot.continuity
        let scene = plan.scene(of: shot.id), cut = plan.cuts[shot.id], line = plan.lines[shot.id]
        if shot.continuityLocks.isEmpty, shot.transitionIntent == nil, scene == nil, cut == nil, line == nil { note("No continuity requirements are planned.") }
        ForEach(Array(shot.continuityLocks.enumerated()), id: \.offset) { _, lock in
            Text(lock).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        if let transition = shot.transitionIntent { field("Transition", transition) }
        if let cut {
            field("Before this shot", [cut.title, cut.change, cut.handover].compactMap { $0 }.joined(separator: "\n"))
                .reviewAcceptanceProbe("production.plan.cut." + shot.id, text: cut.directed ?? cut.change)
            if let directed = cut.directed {
                Text(directed).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let line {
            field("Camera on the ground plan", line.view)
            field("Background", line.background)
            if !line.extras.isEmpty { field("Extras", line.extras.joined(separator: "\n")) }
            if !line.fixedSides.isEmpty { field("Fixed sides", line.fixedSides.joined(separator: "\n")) }
        }
        if let scene {
            field("Scene", scene.title)
                .reviewAcceptanceProbe("production.plan.scene." + scene.id, text: scene.groundPlan ?? scene.waiver)
            if let groundPlan = scene.groundPlan { field("Ground plan", groundPlan) }
            if let timeAndLight = scene.timeAndLight { field("Time and light", timeAndLight) }
            if let waiver = scene.waiver { field("Scene plan skipped by the director", waiver) }
        }
    }

    @ViewBuilder
    private func notes(_ shot: ExecutionShotV1) -> some View {
        if shot.risks.isEmpty, shot.rescue == nil, shot.acceptance.isEmpty { note("No notes for this shot.") }
        if !shot.risks.isEmpty { field("Risks", shot.risks.joined(separator: "\n")) }
        if let rescue = shot.rescue { field("Rescue", rescue) }
        if !shot.acceptance.isEmpty { field("Acceptance", shot.acceptance.map(\.requirement).joined(separator: "\n")) }
    }

    @ViewBuilder
    private func settings(_ shot: ExecutionShotV1) -> some View {
        let reason = ProductionPlanEditing.unavailableReason(editor, home: selection.home, loading: selection.reloading, failed: false,
            marked: snapshot.needsRepair)
        Button("Edit production settings…") { editor.productionPlanSelection?.editRequest = UUID() }
            .buttonStyle(.capsule(.secondary)).disabled(reason != nil)
            .help(reason ?? "Choose the model, conditioning and output range.")
            .accessibilityHint(reason ?? "")
            .reviewAcceptanceProbe("production.plan.edit.\(shot.id)", state: reason == nil)
        if let reason { note(reason) }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(AppTheme.Text.secondaryColor).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Text(title).foregroundStyle(AppTheme.Text.secondaryColor)
                .frame(width: AppTheme.ComponentSize.cockpitLabelWidth, alignment: .leading)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.accessibilityElement(children: .combine)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title).foregroundStyle(AppTheme.Text.secondaryColor)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func span(_ start: Int64, _ duration: Int64, _ timebase: RationalTimebaseV1) -> String {
        "\(PackSurfaceFormat.position(timebase.seconds(for: start))) – \(PackSurfaceFormat.position(timebase.seconds(for: start) + timebase.seconds(for: duration)))"
    }
}
