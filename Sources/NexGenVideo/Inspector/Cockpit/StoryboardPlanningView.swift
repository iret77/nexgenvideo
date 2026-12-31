import NexGenEngine
import SwiftUI
import UniformTypeIdentifiers

struct StoryboardPlanningView: View {
    let session: UUID?
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.projectPalette) private var palette
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var snapshot: StoryboardBundleSnapshot?
    @State private var song: StoryboardBoardSong?
    @State private var selectedSection: Int?
    @State private var showsDetails = false
    @State private var boardViewportHeight: CGFloat = .infinity
    @State private var boardColumnHeight: CGFloat = .infinity
    @State private var sketches: [String: CGImage] = [:]
    /// Moments that show the Storyboard's own image; one assigned in the sketch pass is not part of its revision.
    @State private var storyboardImages: Set<String> = []
    @State private var failure: String?
    @State private var loading = false
    @State private var animatic = false
    @State private var playback = StoryboardAnimaticController()
    @State private var sketchImport: SketchImport?
    @State private var showingImport = false
    @State private var importing = false
    @State private var importFailure: String?
    @State private var loadGeneration = 0
    @State private var restoringShotID: String?
    @State private var restoringMomentID: String?
    @State private var restoringPlayback: (timing: StoryboardTimingV1, tick: Int64, cameraID: String?)?
    @State private var editRequest: StoryboardNativeEditRequest?
    @State private var imageInspection: SketchInspection?
    @State private var deletingShot: StoryboardTimingV1.PlannedShot?
    @State private var spatialSketch: SpatialSketch?
    @State private var nativeSketch: NativeSketch?

    private struct NativeSketch: Identifiable {
        let id = UUID()
        let target: SpatialSketch
        let mode: StoryboardNativeSketchSheet.Mode
    }

    private struct SpatialSketch: Identifiable {
        let id = UUID()
        let home: URL
        let shotID: String
        let momentID: String
        let intent: String
        let fingerprint: String
    }

    private struct SketchInspection: Identifiable {
        let id = UUID()
        let url: URL
        let sha256: String
        let title: String
    }

    private struct SketchImport {
        let shotID: String
        let momentID: String
        let fingerprint: String
        let home: URL
    }

    private var canAttachSketch: Bool { canChange(during: "storyboard") }

    /// The sketch pass after References keeps the approved Storyboard; only the image of a moment changes.
    private var inSketchPass: Bool { canChange(during: "shotlist") }

    private var canChooseSketch: Bool { canAttachSketch || inSketchPass }

    private var sketchesDue: Bool {
        editor.projectState?.phases.first(where: { $0.phase == "bible" })?.approved == true
    }

    private func canChange(during phase: String) -> Bool {
        guard !loading, !importing, !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              editor.projectState?.nextPhaseName == phase,
              let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    private var editingGuidance: String {
        if loading { return "Loading Storyboard…" }
        if importing { return "Wait for the sketch import to finish." }
        if editor.agentService.isComposerBlocked {
            let owner = AgentSurfaceState.resolve(.init(
                hasSpendApproval: editor.agentService.pendingSpendApproval != nil || editor.generationBatchCoordinator.pending != nil,
                hasGateApproval: editor.agentService.pendingGateApproval != nil,
                hasDialog: editor.agentService.pendingDialog != nil,
                hasRepairPause: editor.agentService.currentPipelineRepairFailure != nil)).dockOwner
            if owner == .gateApproval, let approval = editor.agentService.pendingGateApproval,
               approval.phase == "storyboard", !approval.isRewind,
               !editor.agentService.gateApprovalIsWriting,
               let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
               approval.dataRoot?.standardizedFileURL == root.standardizedFileURL {
                _ = editor.pipelinePhaseExecution.snapshot
                if editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil {
                    return editor.workspaceFocus == .production
                        ? "Choose ‘Later’ on the Storyboard approval card to defer approval before editing sketches."
                        : "Open Production, then choose ‘Later’ on the Storyboard approval card before editing sketches."
                }
            }
            if owner == .composer { return "Wait for the current decision to finish before editing sketches." }
            return "Respond to the pending decision card before editing sketches."
        }
        if editor.agentService.isStreaming { return "Wait for the current AI task to finish before editing sketches." }
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            return "Open a project to edit its Storyboard."
        }
        if let phase = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) {
            return "Wait for \(PhaseDisplay.label(phase)) to finish before editing sketches."
        }
        if inSketchPass {
            return "Choose or replace sketches here. Other Storyboard changes need ‘Revise Storyboard…’ below, which reopens the later phases."
        }
        if editor.projectState?.phases.first(where: { $0.phase == "storyboard" })?.approved == true {
            if editor.agentService.currentSpendRun != nil || editor.generationBatchCoordinator.activeBatchID != nil {
                return "The Storyboard is approved. Wait for the current task to finish, then choose ‘Revise Storyboard…’ below."
            }
            return "Choose ‘Revise Storyboard…’ below to edit approved sketches."
        }
        if let next = editor.projectState?.nextPhaseName, next != "storyboard" {
            return "Complete \(PhaseDisplay.label(next)) before editing the Storyboard."
        }
        return "The workflow state is unavailable. Reopen this project to check whether Storyboard editing is available."
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            // The history actions keep their one-line labels; a column too narrow for one row puts them below the view picker.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.md) {
                    viewPicker
                    Spacer(minLength: AppTheme.Spacing.sm)
                    historyActions
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    viewPicker
                    HStack(spacing: AppTheme.Spacing.md) {
                        Spacer(minLength: AppTheme.Spacing.none)
                        historyActions
                    }
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            if let importFailure { Text(importFailure).foregroundStyle(AppTheme.Status.errorColor).padding(.horizontal, AppTheme.Spacing.lg) }
            if let failure {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload Storyboard") { Task { await load() } }.buttonStyle(InlineActionButtonStyle())
                }.padding(AppTheme.Spacing.lg)
            } else if let snapshot {
                Group {
                    if animatic { animaticView(snapshot) } else { board(snapshot) }
                }
                .disabled(loading)
            } else if let work = editor.phaseWork(for: "storyboard") {
                PhaseWorkingView(work: work)
            } else if !loading {
                CockpitStateView.empty(icon: "rectangle.split.3x1", title: "No Storyboard yet",
                    message: "The Storyboard combines the Script, planned cuts and sketches for visual review.")
            }
        }
        .padding(.top, AppTheme.Spacing.md)
        .interfaceFont(size: AppTheme.Typography.ui)
        .reviewAcceptanceProbe("storyboard.v2.workspace", state: snapshot != nil && !loading, text: loading ? nil : snapshot?.fingerprint)
        .reviewAcceptanceProbe("storyboard.board.read", state: snapshot != nil && !loading, text: String(loadGeneration))
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
        .onChange(of: animatic) { _, active in
            playback.pause()
            editor.storyboardAnimaticPlayback = active && !loading && snapshot != nil ? playback : nil
        }
        .onAppear { if animatic && !loading && snapshot != nil { editor.storyboardAnimaticPlayback = playback } }
        .onDisappear {
            loadGeneration += 1
            playback.pause()
            if editor.storyboardAnimaticPlayback === playback { editor.storyboardAnimaticPlayback = nil }
        }
        .sheet(item: $editRequest, onDismiss: refreshAfterDismissal) { request in
            StoryboardNativeEditSheet(request: request).environment(editor)
        }
        .sheet(item: $imageInspection) { image in
            ProductionImageInspectionView(url: image.url, sha256: image.sha256, title: image.title)
        }
        .sheet(item: $spatialSketch, onDismiss: refreshAfterDismissal) { target in
            StoryboardSpatialSketchSheet(home: target.home, shotID: target.shotID, momentID: target.momentID,
                intent: target.intent, fingerprint: target.fingerprint).environment(editor)
        }
        .sheet(item: $nativeSketch, onDismiss: refreshAfterDismissal) { request in
            StoryboardNativeSketchSheet(home: request.target.home, shotID: request.target.shotID,
                momentID: request.target.momentID, intent: request.target.intent, fingerprint: request.target.fingerprint,
                mode: request.mode).environment(editor)
        }
        .confirmationDialog("Delete this planned shot?", isPresented: Binding(
            get: { deletingShot != nil }, set: { if !$0 { deletingShot = nil } }), titleVisibility: .visible) {
            if let shot = deletingShot, let snapshot {
                Button("Delete shot", role: .destructive) { apply(.delete(shotID: shot.id), snapshot: snapshot); deletingShot = nil }
            }
            Button("Cancel", role: .cancel) { deletingShot = nil }
        } message: {
            Text("Other cuts keep their positions. Story steps must remain assigned to another shot. You can undo this change.")
        }
        .fileImporter(isPresented: $showingImport, allowedContentTypes: [.image]) { result in
            guard let target = sketchImport else { return }
            sketchImport = nil
            switch result {
            case .failure(let error): importFailure = error.localizedDescription
            case .success(let url):
                importing = true; importFailure = nil
                Task {
                    defer { importing = false }
                    guard editor.workingRoot == target.home else { importFailure = "The project changed. Choose the sketch again."; return }
                    do {
                        _ = try await PipelineStoryboardEditor.attachImage(from: url, shotID: target.shotID,
                            momentID: target.momentID, expectedFingerprint: target.fingerprint, editor: editor)
                        await load()
                    } catch { importFailure = error.localizedDescription }
                }
            }
        }
    }

    private func nativeSource(_ mode: StoryboardNativeSketchSheet.Mode, shot: StoryboardTimingV1.PlannedShot,
                              moment: StoryboardTimingV1.Moment, snapshot: StoryboardBundleSnapshot) {
        guard canAttachSketch, let home = editor.workingRoot else { return }
        nativeSketch = .init(target: .init(home: home, shotID: shot.id, momentID: moment.id,
            intent: moment.intent, fingerprint: snapshot.fingerprint), mode: mode)
    }

    private var viewPicker: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            Picker("Storyboard view", selection: $animatic) {
                Text("Board").tag(false)
                Text("Animatic").tag(true)
            }.pickerStyle(.segmented).fixedSize().reviewAcceptanceProbe("storyboard.view", text: animatic ? "animatic" : "board")
            if loading { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder
    private var historyActions: some View {
        if snapshot != nil || loading {
            HStack(spacing: AppTheme.Spacing.md) {
                if !animatic {
                    Group {
                        Button("Undo") { history(redo: false) }
                            .disabled(!canAttachSketch || !PipelineStoryboardEditor.canUndo(editor: editor))
                            .reviewAcceptanceProbe("storyboard.undo", state: canAttachSketch && PipelineStoryboardEditor.canUndo(editor: editor))
                        Button("Redo") { history(redo: true) }
                            .disabled(!canAttachSketch || !PipelineStoryboardEditor.canRedo(editor: editor))
                            .reviewAcceptanceProbe("storyboard.redo", state: canAttachSketch && PipelineStoryboardEditor.canRedo(editor: editor))
                    }
                    .buttonStyle(InlineActionButtonStyle())
                    .help(canAttachSketch ? "" : editingGuidance)
                }
                DecisionInfoButton { showsDetails = true }
                    .popover(isPresented: $showsDetails) { details }
            }
            .fixedSize()
        }
    }

    /// The Storyboard summary and why editing is unavailable, behind the Details button.
    private var details: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Storyboard").interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
            if let summary = snapshot?.storyboard.summary, !summary.isEmpty {
                Text(summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if snapshot != nil && !loading && !canAttachSketch {
                Text(editingGuidance).foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .padding(AppTheme.Spacing.md)
        .frame(width: AppTheme.ComponentSize.inspectorPopoverWidth, alignment: .leading)
    }

    private func board(_ snapshot: StoryboardBundleSnapshot) -> some View {
        let groups = StoryboardBoardPresentation.groups(snapshot, song: song, images: Set(sketches.keys))
        let lanesScroll = song.map {
            StoryboardBoardPresentation.lanesScroll(columnHeight: boardColumnHeight, lanesHeight: songLanesHeight($0),
                                                    interfaceScale: interfaceScale)
        } ?? false
        return VStack(spacing: AppTheme.Spacing.none) {
            if let song, !lanesScroll { songLanes(song) }
            ScrollViewReader { proxy in
                SteadyWidthScrollView {
                    VStack(spacing: AppTheme.Spacing.none) {
                        if let song, lanesScroll { songLanes(song) }
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                            ForEach(groups) { group in
                                boardSection(group, snapshot: snapshot).id(group.id)
                            }
                        }
                        .padding(AppTheme.Spacing.lg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .reviewAcceptanceProbe("storyboard.board.content", state: !loading, text: loading ? nil : snapshot.fingerprint)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { boardViewportHeight = $0 }
                .onChange(of: selectedSection) { _, index in
                    guard let index, let target = StoryboardBoardPresentation.scrollTarget(section: index, song: song, groups: groups)
                    else { return }
                    withAnimation(.easeOut(duration: AppTheme.Anim.quick)) { proxy.scrollTo(target, anchor: .top) }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { boardColumnHeight = $0 }
    }

    private func songLanesHeight(_ song: StoryboardBoardSong) -> CGFloat {
        AppTheme.Layout.rulerHeight * interfaceScale + AppTheme.Spacing.xs + AppTheme.ComponentSize.beatTimelineBandHeight
            + (song.waveform == nil ? AppTheme.Spacing.none : AppTheme.Spacing.md + AppTheme.ComponentSize.packSurfaceRowHeight)
    }

    /// The song as the Board's spine: time ruler, section bands and waveform on one scale. A click selects its section.
    private func songLanes(_ song: StoryboardBoardSong) -> some View {
        let rulerHeight = AppTheme.Layout.rulerHeight * interfaceScale
        let position = selectedSection.flatMap { index in song.sections.first { $0.index == index }?.start } ?? 0
        return GeometryReader { geometry in
            let scale = AnalysisTimelineScale(duration: song.duration, viewportWidth: geometry.size.width, zoom: 1)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                AnalysisTimeRuler(scale: scale, height: rulerHeight, position: position, onStep: { forward in
                    selectedSection = StoryboardBoardPresentation.neighbour(of: selectedSection, forward: forward, song: song)
                })
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    BeatTimeline(duration: song.duration, beats: [], downbeats: [], sections: song.sections,
                        selectedSectionIndex: selectedSection, showsBeats: false)
                        .reviewAcceptanceProbe("storyboard.song.sections", text: selectedSection.map(String.init) ?? "none")
                    if let waveform = song.waveform { AnalysisWaveformTimeline(samples: waveform, showsCaption: false) }
                }
            }
            .frame(width: scale.contentWidth, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                if let time = scale.time(atContentX: value.location.x) { selectBand(at: time) }
            })
            .help(song.sections.isEmpty ? "" : "Click a section to show its sketches")
        }
        .frame(height: songLanesHeight(song))
        .padding(.horizontal, AppTheme.Spacing.lg)
    }

    private func selectBand(at time: Double) {
        selectedSection = StoryboardBoardPresentation.selectBand(at: time, song: song, current: selectedSection)
    }

    private func boardSection(_ group: StoryboardBoardGroup, snapshot: StoryboardBundleSnapshot) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let section = group.section {
                Button { selectedSection = section.index } label: {
                    StructureSectionLabel(section: section).padding(.vertical, AppTheme.Spacing.xs).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(section.index == selectedSection ? .isSelected : [])
                .reviewAcceptanceProbe("storyboard.section.\(section.index)", state: section.index == selectedSection)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.MediaPanel.thumbnailXlarge), spacing: AppTheme.Spacing.xl)],
                      alignment: .leading, spacing: AppTheme.Spacing.xl) {
                ForEach(group.tiles) { tile in
                    if snapshot.timing.shots.indices.contains(tile.shotNumber - 1) {
                        sketchTile(tile, shot: snapshot.timing.shots[tile.shotNumber - 1], snapshot: snapshot)
                    }
                }
            }
        }
    }

    private func isSelected(_ tile: StoryboardBoardTile) -> Bool {
        guard let selection = editor.storyboardPlanningSelection, selection.home == editor.workingRoot,
              selection.shot.id == tile.shotID else { return false }
        return selection.momentID == tile.momentID
    }

    private func sketchTile(_ tile: StoryboardBoardTile, shot: StoryboardTimingV1.PlannedShot,
                            snapshot: StoryboardBundleSnapshot) -> some View {
        let moment = tile.momentID.flatMap { id in shot.moments.first { $0.id == id } }
        let image = tile.sketch == .image ? tile.momentID.flatMap { sketches[$0] } : nil
        let selected = isSelected(tile)
        return StoryboardSketchTileView(tile: tile, image: image, selected: selected, accent: palette.accent,
                                        maxHeight: boardViewportHeight - 2 * AppTheme.Spacing.lg)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            select(tile, snapshot: snapshot)
            if let moment { inspect(moment) }
        }
        .onTapGesture { select(tile, snapshot: snapshot) }
        .background { ContextClickActivation { select(tile, snapshot: snapshot, revealsInspector: false) } }
        .contextMenu { tileMenu(shot: shot, number: tile.shotNumber, moment: moment, snapshot: snapshot) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.lines.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(tile, snapshot: snapshot) }
        .background { tileProbes(tile, shot: shot, moment: moment, snapshot: snapshot) }
    }

    @ViewBuilder
    private func tileProbes(_ tile: StoryboardBoardTile, shot: StoryboardTimingV1.PlannedShot,
                            moment: StoryboardTimingV1.Moment?, snapshot: StoryboardBundleSnapshot) -> some View {
        if tile.isFirstOfShot {
            probe("storyboard.plan.\(shot.id)", text: shot.primaryStepID)
            probe("storyboard.shot.\(shot.id)")
        }
        if let moment {
            probe("storyboard.moment.\(moment.id)", text: snapshot.sketchProblems[moment.id] == nil
                ? moment.asset?.image.sha256 ?? "missing" : "unavailable")
            probe("storyboard.sketch.import.\(moment.id)", state: canChooseSketch)
            probe("storyboard.sketch.sources.\(moment.id)", state: canAttachSketch)
        }
    }

    private func probe(_ identifier: String, state: Bool? = nil, text: String? = nil) -> some View {
        AppTheme.Background.clearColor.reviewAcceptanceProbe(identifier, state: state, text: text)
    }

    /// Sketch, moment and shot actions of a tile; the inspector shows the details they change.
    @ViewBuilder
    private func tileMenu(shot: StoryboardTimingV1.PlannedShot, number: Int, moment: StoryboardTimingV1.Moment?,
                          snapshot: StoryboardBundleSnapshot) -> some View {
        let index = number - 1
        if let moment {
            Button(moment.asset == nil ? "Choose sketch…" : "Replace sketch…") {
                guard canChooseSketch, let home = editor.workingRoot else { return }
                sketchImport = SketchImport(shotID: shot.id, momentID: moment.id, fingerprint: snapshot.fingerprint, home: home)
                showingImport = true
            }.disabled(!canChooseSketch)
            Button("Capture source video frame…") { nativeSource(.sourceFrame, shot: shot, moment: moment, snapshot: snapshot) }
                .disabled(!canAttachSketch)
            Button("Import external sketch…") { nativeSource(.external, shot: shot, moment: moment, snapshot: snapshot) }
                .disabled(!canAttachSketch)
            Button("Create from location…") {
                guard canAttachSketch, let home = editor.workingRoot else { return }
                spatialSketch = .init(home: home, shotID: shot.id, momentID: moment.id,
                    intent: moment.intent, fingerprint: snapshot.fingerprint)
            }.disabled(!canAttachSketch)
            if moment.asset != nil, sketches[moment.id] != nil {
                Button("Inspect sketch") { inspect(moment) }
            }
            if storyboardImages.contains(moment.id) {
                Button("Remove image") { apply(.removeSketch(shotID: shot.id, momentID: moment.id), snapshot: snapshot) }
                    .disabled(!canAttachSketch)
            }
            Divider() // app-theme: native-menu-divider
            let momentIndex = shot.moments.firstIndex { $0.id == moment.id } ?? 0
            Button("Timing and action…") { edit(.moment(moment), shot: shot, snapshot: snapshot) }.disabled(!canAttachSketch)
            Button("Move moment earlier") { moveMoment(momentIndex, offset: -1, shot: shot, snapshot: snapshot) }
                .disabled(!canAttachSketch || momentIndex == 0)
            Button("Move moment later") { moveMoment(momentIndex, offset: 1, shot: shot, snapshot: snapshot) }
                .disabled(!canAttachSketch || momentIndex + 1 == shot.moments.count)
            Button("Delete moment", role: .destructive) {
                apply(.deleteMoment(shotID: shot.id, momentID: moment.id), snapshot: snapshot)
            }.disabled(!canAttachSketch || shot.moments.count <= 1)
        }
        Button("Add sketch moment…") { edit(.addMoment, shot: shot, snapshot: snapshot) }.disabled(!canAttachSketch)
        Divider() // app-theme: native-menu-divider
        Menu("Shot \(number)") {
            Button("Timing…") { edit(.timing, shot: shot, snapshot: snapshot) }
            Button("Framing…") { edit(.framing, shot: shot, snapshot: snapshot) }
            Button("Story steps…") { edit(.steps, shot: shot, snapshot: snapshot) }
            let steps = snapshot.storyboard.steps.filter { shot.stepIDs.contains($0.id) }
            ForEach(Array(steps.enumerated()), id: \.element.id) { offset, step in
                if let binding = snapshot.causality.bindings.first(where: { $0.stepID == step.id }) {
                    Button(steps.count > 1 ? "Edit action \(offset + 1)…" : "Edit action…") {
                        edit(.action(step, binding), shot: shot, snapshot: snapshot)
                    }
                }
            }
            Divider() // app-theme: native-menu-divider
            Button("Move earlier") { moveShot(index, offset: -1, snapshot: snapshot) }.disabled(index == 0)
            Button("Move later") { moveShot(index, offset: 1, snapshot: snapshot) }.disabled(index + 1 == snapshot.timing.shots.count)
            Button("Split…") { edit(.split, shot: shot, snapshot: snapshot) }.disabled(snapshot.timing.mode == .multicam)
            Button("Duplicate…") { edit(.duplicate, shot: shot, snapshot: snapshot) }.disabled(snapshot.timing.mode == .multicam)
            Button("Delete shot…", role: .destructive) { deletingShot = shot }
        }.disabled(!canAttachSketch)
        Button("Open in Animatic") {
            playback.seek(to: shot.startTicks + (moment?.offsetTicks ?? 0)); playback.cameraID = shot.cameraID; animatic = true
        }
    }

    private func inspect(_ moment: StoryboardTimingV1.Moment) {
        guard let asset = moment.asset, sketches[moment.id] != nil, let home = editor.workingRoot,
              let root = DataRootResolver.dataRoot(of: home) else { return }
        imageInspection = .init(url: root.appendingPathComponent(asset.image.path), sha256: asset.image.sha256, title: moment.intent)
    }

    private func animaticView(_ snapshot: StoryboardBundleSnapshot) -> some View {
        @Bindable var playback = playback
        return VStack(spacing: AppTheme.Spacing.md) {
            if snapshot.timing.mode == .multicam {
                Picker("Camera", selection: $playback.cameraID) {
                    ForEach(snapshot.timing.shots, id: \.id) { shot in
                        Text(shot.cameraID ?? shot.id).tag(shot.cameraID)
                    }
                }.pickerStyle(.menu)
            }
            Group {
                if let moment = playback.activeMoment, let asset = moment.asset, let image = sketches[moment.id] {
                    Image(image, scale: 1, label: Text(moment.intent)).resizable().aspectRatio(contentMode: .fit)
                        .reviewAcceptanceProbe("animatic.image", text: "\(moment.id):\(asset.image.sha256)")
                } else {
                    CockpitStateView.empty(icon: "rectangle.slash", title: playback.tick >= playback.endTick ? "End of Animatic" : "No sketch at this time",
                        message: playback.tick >= playback.endTick ? "Play to start again."
                            : sketchesDue ? "This interval has no image. Add its sketch before Shot List approval."
                            : "Sketches follow in Shot List, after References are approved.")
                }
            }
            .frame(maxWidth: .infinity, minHeight: AppTheme.Spacing.none, maxHeight: .infinity)
            .clipped()
            if let failure = playback.failure { Text(failure).foregroundStyle(AppTheme.Status.errorColor) }
            if let moment = playback.activeMoment { ArtifactDocumentView(text: moment.intent) }
            HStack {
                Button(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill") {
                    if playback.isPlaying { playback.pause() } else { Task { await playback.play() } }
                }
                .buttonStyle(InlineActionButtonStyle())
                .disabled(playback.isPreparing || playback.timing == nil)
                .reviewAcceptanceProbe("animatic.play", state: !playback.isPreparing && playback.timing != nil)
                Slider(value: Binding(get: { Double(playback.tick) }, set: { value in
                    let start = snapshot.timing.rangeStartTicks, end = playback.endTick
                    playback.seek(to: value >= Double(end) ? end : value <= Double(start) ? start : Int64(value))
                }), in: Double(snapshot.timing.rangeStartTicks)...Double(snapshot.timing.rangeStartTicks + snapshot.timing.rangeDurationTicks))
                .disabled(playback.timing == nil || playback.isPreparing)
                .accessibilityLabel("Animatic position")
                Text("\(clock(playback.tick)) / \(clock(playback.endTick))").monospacedDigit()
            }
            Text(snapshot.timing.audio == nil ? "No audio assigned" : "Storyboard audio")
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.bottom, AppTheme.Spacing.lg)
        .reviewAcceptanceProbe("animatic.workspace", text: String(playback.tick))
    }

    private func clock(_ tick: Int64) -> String {
        guard let timing = snapshot?.timing else { return "–" }
        return PackSurfaceFormat.measuredTimecode(timing.timebase.seconds(for: tick))
    }

    private func duration(_ tick: Int64) -> String {
        guard let timing = snapshot?.timing else { return "–" }
        return String(format: "%.2f s", timing.timebase.seconds(for: tick))
    }

    private func edit(_ kind: StoryboardNativeEditRequest.Kind, shot: StoryboardTimingV1.PlannedShot, snapshot: StoryboardBundleSnapshot) {
        guard canAttachSketch, let home = editor.workingRoot else { return }
        playback.pause()
        editRequest = .init(kind: kind, shot: shot, snapshot: snapshot, home: home)
    }

    private func moveShot(_ index: Int, offset: Int, snapshot: StoryboardBundleSnapshot) {
        var ids = snapshot.timing.shots.map(\.id)
        guard ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset)
        apply(.reorder(shotIDs: ids), snapshot: snapshot)
    }

    private func moveMoment(_ index: Int, offset: Int, shot: StoryboardTimingV1.PlannedShot, snapshot: StoryboardBundleSnapshot) {
        var ids = shot.moments.map(\.id)
        guard ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset)
        apply(.reorderMoments(shotID: shot.id, momentIDs: ids), snapshot: snapshot)
    }

    private func apply(_ command: PipelineStoryboardEditor.Command, snapshot: StoryboardBundleSnapshot) {
        guard canAttachSketch else { return }
        playback.pause()
        importing = true
        Task {
            defer { importing = false }
            do {
                _ = try await PipelineStoryboardEditor.apply(command, expectedFingerprint: snapshot.fingerprint, editor: editor)
                importFailure = nil
                await load()
            } catch { importFailure = error.localizedDescription }
        }
    }

    private func history(redo: Bool) {
        guard let snapshot, canAttachSketch else { return }
        playback.pause()
        importing = true
        Task {
            defer { importing = false }
            do {
                if redo { _ = try await PipelineStoryboardEditor.redo(expectedFingerprint: snapshot.fingerprint, editor: editor) }
                else { _ = try await PipelineStoryboardEditor.undo(expectedFingerprint: snapshot.fingerprint, editor: editor) }
                importFailure = nil
                await load()
            } catch { importFailure = error.localizedDescription }
        }
    }

    private func beginRead() -> Int? {
        guard let session, editor.openWorkingCopyGeneration == session else { return nil }
        if !loading {
            let selection = editor.storyboardPlanningSelection
            restoringShotID = selection?.home == editor.workingRoot ? selection?.shot.id : nil
            restoringMomentID = selection?.home == editor.workingRoot ? selection?.momentID : nil
            restoringPlayback = playback.failure == nil ? playback.timing.map { ($0, playback.tick, playback.cameraID) } : nil
        }
        editor.storyboardPlanningSelection = nil
        if editor.storyboardAnimaticPlayback === playback { editor.storyboardAnimaticPlayback = nil }
        playback.pause()
        loading = true
        failure = nil
        loadGeneration += 1
        return loadGeneration
    }

    private func refreshAfterDismissal() {
        guard let request = beginRead() else { return }
        Task { await read(request) }
    }

    private func load() async {
        guard let request = beginRead() else { return }
        await read(request)
    }

    private func read(_ request: Int) async {
        guard request == loadGeneration else { return }
        defer {
            if request == loadGeneration {
                loading = false
                restoringShotID = nil
                restoringMomentID = nil
                restoringPlayback = nil
            }
        }
        guard let home = editor.workingRoot, let session, editor.openWorkingCopyGeneration == session,
              let root = DataRootResolver.dataRoot(of: home) else {
            snapshot = nil; sketches = [:]; song = nil
            return
        }
        func current() -> Bool {
            request == loadGeneration && !Task.isCancelled && editor.workingRoot == home && editor.openWorkingCopyGeneration == session
        }
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent(StoryboardV2.currentPath).path) else {
                snapshot = nil; sketches = [:]; song = nil
                return
            }
            let value = try await Task.detached(priority: .userInitiated) {
                let base = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false)
                let snapshot = try PipelineStoryboardSketchAssignments.apply(to: base, dataRoot: root)
                let own = zip(base.timing.shots.flatMap(\.moments), snapshot.timing.shots.flatMap(\.moments))
                    .filter { $0.0.asset != nil && $0.0.asset == $0.1.asset }.map { $0.0.id }
                let analysis = AnalysisSurfaceData.load(dataRoot: root)
                var waveform: [Float]?
                if let analysis, let source = analysis.verifiedSourceURL(dataRoot: root) {
                    waveform = await MediaVisualCache.loadOrGenerateWaveform(url: source, expectedSourceSHA256: analysis.songSHA256)
                }
                return (snapshot, ProductionPlanningPresentation.sketchImages(snapshot, dataRoot: root), Set(own),
                    StoryboardBoardSong.resolve(analysis, timing: snapshot.timing, waveform: waveform))
            }.value
            guard current() else { return }
            await playback.configure(value.0.timing, dataRoot: root)
            guard current() else { return }
            if let restoringPlayback, playback.timing == restoringPlayback.timing {
                if let camera = restoringPlayback.cameraID, value.0.timing.shots.contains(where: { $0.cameraID == camera }) {
                    playback.cameraID = camera
                }
                playback.seek(to: restoringPlayback.tick)
            }
            // A sketch file can break or recover while the Storyboard stays the same.
            if snapshot != value.0 || Set(sketches.keys) != Set(value.1.keys) {
                sketches = value.1
                storyboardImages = value.2
                snapshot = value.0
            }
            if song != value.3 {
                song = value.3
                if let selectedSection, value.3?.sections.contains(where: { $0.index == selectedSection }) != true {
                    self.selectedSection = nil
                }
            }
            if animatic { editor.storyboardAnimaticPlayback = playback }
            if let restoringShotID, let index = value.0.timing.shots.firstIndex(where: { $0.id == restoringShotID }) {
                let shot = value.0.timing.shots[index]
                let moment = restoringMomentID.flatMap { id in shot.moments.contains { $0.id == id } ? id : nil }
                select(shot: shot, number: index + 1, momentID: moment ?? shot.moments.first?.id, snapshot: value.0)
            }
        } catch {
            guard current() else { return }
            snapshot = nil; sketches = [:]; song = nil; failure = error.localizedDescription
        }
    }

    private func select(_ tile: StoryboardBoardTile, snapshot: StoryboardBundleSnapshot, revealsInspector: Bool = true) {
        guard snapshot.timing.shots.indices.contains(tile.shotNumber - 1) else { return }
        select(shot: snapshot.timing.shots[tile.shotNumber - 1], number: tile.shotNumber, momentID: tile.momentID, snapshot: snapshot)
        editor.inspectProductionShot()
        if revealsInspector { editor.revealInspector() }
    }

    private func select(shot: StoryboardTimingV1.PlannedShot, number: Int, momentID: String?, snapshot: StoryboardBundleSnapshot) {
        guard let home = editor.workingRoot else { return }
        let unavailable = Set(shot.moments.filter { $0.asset != nil && sketches[$0.id] == nil }.map(\.id))
        editor.storyboardPlanningSelection = .init(home: home, fingerprint: snapshot.fingerprint, shot: shot, number: number,
            steps: snapshot.storyboard.steps.filter { shot.stepIDs.contains($0.id) }, timebase: snapshot.timing.timebase,
            sketchProblems: snapshot.sketchProblems, sketchesDue: sketchesDue, momentID: momentID,
            unavailableMoments: unavailable)
    }
}
