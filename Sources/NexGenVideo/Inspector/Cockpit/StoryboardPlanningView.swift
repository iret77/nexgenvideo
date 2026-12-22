import NexGenEngine
import SwiftUI
import UniformTypeIdentifiers

struct StoryboardPlanningView: View {
    let session: UUID?
    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: StoryboardBundleSnapshot?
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
    private var inSketchPass: Bool { hasSketchPass && canChange(during: "shotlist") }

    private var canChooseSketch: Bool { canAttachSketch || inSketchPass }

    private var hasSketchPass: Bool {
        editor.declaredPluginBinding?.version != HostWorkflowKey.supersededMusicvideoV2Version
    }

    private var sketchesDue: Bool {
        !hasSketchPass || editor.projectState?.phases.first(where: { $0.phase == "bible" })?.approved == true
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
            if editor.projectState?.confirmedIdentityRecovery != nil {
                return "The Storyboard is approved. Resolve the project recovery below before requesting a revision."
            }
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
            HStack {
                Picker("Storyboard view", selection: $animatic) {
                    Text("Board").tag(false)
                    Text("Animatic").tag(true)
                }.pickerStyle(.segmented).reviewAcceptanceProbe("storyboard.view", text: animatic ? "animatic" : "board")
                if loading { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            if snapshot != nil || loading {
                HStack(spacing: AppTheme.Spacing.md) {
                    Button("Undo") { history(redo: false) }
                        .disabled(!canAttachSketch || !PipelineStoryboardEditor.canUndo(editor: editor))
                        .reviewAcceptanceProbe("storyboard.undo", state: canAttachSketch && PipelineStoryboardEditor.canUndo(editor: editor))
                    Button("Redo") { history(redo: true) }
                        .disabled(!canAttachSketch || !PipelineStoryboardEditor.canRedo(editor: editor))
                        .reviewAcceptanceProbe("storyboard.redo", state: canAttachSketch && PipelineStoryboardEditor.canRedo(editor: editor))
                    Spacer(minLength: AppTheme.Spacing.sm)
                }.buttonStyle(InlineActionButtonStyle()).padding(.horizontal, AppTheme.Spacing.lg)
                if snapshot != nil && !loading && !canAttachSketch {
                    Text(editingGuidance).foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AppTheme.Spacing.lg)
                }
            }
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

    private func board(_ snapshot: StoryboardBundleSnapshot) -> some View {
        ScrollView {
            // Measure the summary even offscreen so a scale change cannot shift the lazy shots on refresh.
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                Text(snapshot.storyboard.summary).textSelection(.enabled)
                boardShots(snapshot)
            }.padding(AppTheme.Spacing.lg)
                .reviewAcceptanceProbe("storyboard.board.content", state: !loading, text: loading ? nil : snapshot.fingerprint)
        }
    }

    private func boardShots(_ snapshot: StoryboardBundleSnapshot) -> some View {
        LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            ForEach(Array(snapshot.timing.shots.enumerated()), id: \.element.id) { index, shot in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    HStack {
                        Button("Shot \(index + 1)") {
                            select(shot: shot, number: index + 1, snapshot: snapshot)
                            editor.revealInspector()
                        }
                        .buttonStyle(InlineActionButtonStyle())
                        .accessibilityLabel("Inspect Shot \(index + 1)")
                        .accessibilityAddTraits(editor.storyboardPlanningSelection?.shot.id == shot.id ? .isSelected : [])
                        .reviewAcceptanceProbe("storyboard.shot.\(shot.id)")
                        Spacer(minLength: AppTheme.Spacing.sm)
                        Text(duration(shot.durationTicks)).foregroundStyle(AppTheme.Text.secondaryColor)
                        Menu("Edit shot") {
                            Button("Timing…") { edit(.timing, shot: shot, snapshot: snapshot) }
                            Button("Framing…") { edit(.framing, shot: shot, snapshot: snapshot) }
                            Button("Story steps…") { edit(.steps, shot: shot, snapshot: snapshot) }
                            Divider() // app-theme: native-menu-divider
                            Button("Move earlier") { moveShot(index, offset: -1, snapshot: snapshot) }.disabled(index == 0)
                            Button("Move later") { moveShot(index, offset: 1, snapshot: snapshot) }.disabled(index + 1 == snapshot.timing.shots.count)
                            Button("Split…") { edit(.split, shot: shot, snapshot: snapshot) }.disabled(snapshot.timing.mode == .multicam)
                            Button("Duplicate…") { edit(.duplicate, shot: shot, snapshot: snapshot) }.disabled(snapshot.timing.mode == .multicam)
                            Button("Delete shot…", role: .destructive) { deletingShot = shot }
                        }.reviewAcceptanceProbe("storyboard.shot.edit.\(shot.id)").disabled(!canAttachSketch)
                        Button("Open in Animatic", systemImage: "arrow.right") { playback.seek(to: shot.startTicks); playback.cameraID = shot.cameraID; animatic = true }
                            .buttonStyle(InlineActionButtonStyle())
                            .reviewAcceptanceProbe("storyboard.animatic.\(shot.id)")
                    }
                    ForEach(snapshot.storyboard.steps.filter { shot.stepIDs.contains($0.id) }, id: \.id) { step in
                        ArtifactDocumentView(text: step.action)
                        if let binding = snapshot.causality.bindings.first(where: { $0.stepID == step.id }) {
                            Button("Edit action…") { edit(.action(step, binding), shot: shot, snapshot: snapshot) }
                                .buttonStyle(InlineActionButtonStyle()).disabled(!canAttachSketch)
                        }
                    }
                    Text("Shot scale: \(FramingDisplay.value(shot.framing.scale)) · Camera view: \(FramingDisplay.value(shot.framing.cameraView))")
                        .foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                    Text(shot.framing.composition)
                        .foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                    if shot.moments.isEmpty {
                        Label("Add a sketch moment before Storyboard approval.", systemImage: "photo.badge.exclamationmark")
                            .foregroundStyle(AppTheme.Status.warningColor)
                    }
                    ForEach(Array(shot.moments.enumerated()), id: \.element.id) { momentIndex, moment in
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            Text("Moment \(momentIndex + 1) · \(duration(moment.offsetTicks))").fontWeight(AppTheme.FontWeight.medium)
                            if let image = sketches[moment.id] {
                                StoryboardSketchThumbnail(image: image, intent: moment.intent) {
                                    guard let asset = moment.asset, let home = editor.workingRoot,
                                          let root = DataRootResolver.dataRoot(of: home) else { return }
                                    imageInspection = .init(url: root.appendingPathComponent(asset.image.path),
                                        sha256: asset.image.sha256, title: moment.intent)
                                }
                                .reviewAcceptanceProbe("storyboard.sketch.inspect.\(moment.id)")
                            } else {
                                if moment.asset == nil && !sketchesDue {
                                    Label("Sketch follows after References", systemImage: "photo")
                                        .foregroundStyle(AppTheme.Text.secondaryColor)
                                } else {
                                    Label(moment.asset == nil ? "Sketch missing" : "Sketch unavailable", systemImage: "photo.badge.exclamationmark")
                                        .foregroundStyle(AppTheme.Status.warningColor)
                                }
                            }
                            if let problem = snapshot.sketchProblems[moment.id] {
                                Text(problem).foregroundStyle(AppTheme.Status.warningColor).textSelection(.enabled)
                            }
                            ArtifactDocumentView(text: moment.intent)
                            Button(moment.asset == nil ? "Choose sketch…" : "Replace sketch…") {
                                guard let home = editor.workingRoot else { return }
                                sketchImport = SketchImport(shotID: shot.id, momentID: moment.id,
                                    fingerprint: snapshot.fingerprint, home: home)
                                showingImport = true
                            }
                            .buttonStyle(InlineActionButtonStyle())
                            .disabled(!canChooseSketch)
                            .help(canChooseSketch ? "Attach an image to this planned moment." : editingGuidance)
                            .reviewAcceptanceProbe("storyboard.sketch.import.\(moment.id)", state: canChooseSketch)
                            Menu("Other sketch sources") {
                                Button("Capture source video frame…") { nativeSource(.sourceFrame, shot: shot, moment: moment, snapshot: snapshot) }
                                Button("Import external sketch…") { nativeSource(.external, shot: shot, moment: moment, snapshot: snapshot) }
                                Button("Create from location…") {
                                    guard let home = editor.workingRoot else { return }
                                    spatialSketch = .init(home: home, shotID: shot.id, momentID: moment.id,
                                        intent: moment.intent, fingerprint: snapshot.fingerprint)
                                }
                            }.disabled(!canAttachSketch)
                            .reviewAcceptanceProbe("storyboard.sketch.sources.\(moment.id)", state: canAttachSketch)
                            Menu("Edit moment") {
                                Button("Timing and action…") { edit(.moment(moment), shot: shot, snapshot: snapshot) }
                                Button("Move earlier") { moveMoment(momentIndex, offset: -1, shot: shot, snapshot: snapshot) }
                                    .disabled(momentIndex == 0)
                                Button("Move later") { moveMoment(momentIndex, offset: 1, shot: shot, snapshot: snapshot) }
                                    .disabled(momentIndex + 1 == shot.moments.count)
                                if storyboardImages.contains(moment.id) {
                                    Button("Remove image") { apply(.removeSketch(shotID: shot.id, momentID: moment.id), snapshot: snapshot) }
                                }
                                Button("Delete moment", role: .destructive) {
                                    apply(.deleteMoment(shotID: shot.id, momentID: moment.id), snapshot: snapshot)
                                }.disabled(shot.moments.count <= 1)
                            }.disabled(!canAttachSketch)
                        }
                        .reviewAcceptanceProbe("storyboard.moment.\(moment.id)", text: snapshot.sketchProblems[moment.id] == nil
                            ? moment.asset?.image.sha256 ?? "missing" : "unavailable")
                    }
                    Button("Add sketch moment…") { edit(.addMoment, shot: shot, snapshot: snapshot) }
                        .buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("storyboard.moment.add.\(shot.id)")
                        .disabled(!canAttachSketch)
                }
                .padding(AppTheme.Spacing.lg)
                .background(AppTheme.Background.raisedColor)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
                .reviewAcceptanceProbe("storyboard.plan.\(shot.id)", text: shot.primaryStepID)
            }
        }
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
                        message: playback.tick >= playback.endTick ? "Play to start again." : sketchesDue ? "This interval has no image. Add its sketch before Shot List approval."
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
                restoringPlayback = nil
            }
        }
        guard let home = editor.workingRoot, let session, editor.openWorkingCopyGeneration == session,
              let root = DataRootResolver.dataRoot(of: home) else {
            snapshot = nil; sketches = [:]
            return
        }
        func current() -> Bool {
            request == loadGeneration && !Task.isCancelled && editor.workingRoot == home && editor.openWorkingCopyGeneration == session
        }
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent(StoryboardV2.currentPath).path) else {
                snapshot = nil; sketches = [:]
                return
            }
            let value = try await Task.detached(priority: .userInitiated) {
                let base = try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false)
                let snapshot = try PipelineStoryboardSketchAssignments.apply(to: base, dataRoot: root)
                let own = zip(base.timing.shots.flatMap(\.moments), snapshot.timing.shots.flatMap(\.moments))
                    .filter { $0.0.asset != nil && $0.0.asset == $0.1.asset }.map { $0.0.id }
                return (snapshot, try ProductionPlanningPresentation.sketchImages(snapshot, dataRoot: root), Set(own))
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
            if snapshot != value.0 {
                sketches = value.1
                storyboardImages = value.2
                snapshot = value.0
            }
            if animatic { editor.storyboardAnimaticPlayback = playback }
            if let restoringShotID, let index = value.0.timing.shots.firstIndex(where: { $0.id == restoringShotID }) {
                select(shot: value.0.timing.shots[index], number: index + 1, snapshot: value.0)
            }
        } catch {
            guard current() else { return }
            snapshot = nil; sketches = [:]; failure = error.localizedDescription
        }
    }

    private func select(shot: StoryboardTimingV1.PlannedShot, number: Int, snapshot: StoryboardBundleSnapshot) {
        guard let home = editor.workingRoot else { return }
        editor.storyboardPlanningSelection = .init(home: home, fingerprint: snapshot.fingerprint, shot: shot, number: number,
            steps: snapshot.storyboard.steps.filter { shot.stepIDs.contains($0.id) }, timebase: snapshot.timing.timebase,
            sketchProblems: snapshot.sketchProblems, sketchesDue: sketchesDue)
    }
}

struct StoryboardSketchThumbnail: View {
    let image: CGImage
    let intent: String
    let inspect: () -> Void

    var body: some View {
        Button(action: inspect) {
            Image(image, scale: 1, label: Text(intent)).resizable().aspectRatio(contentMode: .fit)
                .scrollViewportFittedHeight(AppTheme.Layout.storyboardSketchThumbnailMaxHeight)
        }.buttonStyle(.plain).accessibilityLabel("Inspect sketch: \(intent)")
    }
}
