import AppKit
import NexGenEngine

@Observable
@MainActor
final class PreviewPlayheadState {
    var timelineFrame: Int = 0
    var sourceFrame: Int = 0
}

struct PendingPanelSeed {
    let id = UUID()
    let asset: MediaAsset
    let stored: GenerationInput
    let context: GenerationPanelSeed.Context
    let replacementClipID: String?
    let trimmedSource: TrimmedSource?
    let audioPlacement: PendingAudioPlacement?
}

struct PendingAudioPlacement {
    let startFrame: Int
    let spanSeconds: Double
    let actionName: String
}

struct MediaImportProgress: Equatable {
    let completed: Int
    let total: Int
    let currentName: String?
}

@Observable
@MainActor
final class EditorViewModel {

    // MARK: - Persisted state (synced with VideoProject)

    var timeline = Timeline() {
        didSet { timelineRenderRevision &+= 1 }
    }
    var mediaManifest = MediaManifest()
    var generationLog = GenerationLog()
    var projectModelPreferences = ProjectModelPreferences() {
        didSet {
            guard oldValue.entries != projectModelPreferences.entries else { return }
            NotificationCenter.default.post(name: .projectModelChoicesChanged, object: self)
        }
    }

    // MARK: - Panel focus

    enum FocusedPanel: String {
        case media, preview, inspector, timeline, agent, mediaFolders, exports
        /// The Project cockpit when it is the center work surface.
        case project

        var accessibilityID: String { rawValue + "Panel" }

        init?(accessibilityID: String) {
            guard accessibilityID.hasSuffix("Panel") else { return nil }
            self.init(rawValue: String(accessibilityID.dropLast(5)))
        }
    }

    /// The top-level workspace. Workspaces rearrange canonical panels without changing project data.
    enum WorkspaceFocus: String, CaseIterable, Sendable {
        case media, production, edit, postproduction, export

        init(persistedValue: String?) {
            switch persistedValue {
            case "media": self = .media
            case "produce", "production": self = .production
            case "edit": self = .edit
            case "post", "postproduction": self = .postproduction
            case "finish", "export": self = .export
            default: self = .production
            }
        }

        var label: String {
            switch self {
            case .media: "Media"
            case .production: "Production"
            case .edit: "Edit"
            case .postproduction: "Postproduction"
            case .export: "Export"
            }
        }
    }

    struct WorkspacePresentationState {
        var sidebarVisible: Bool
        var inspectorVisible: Bool
        var focusedPanel: FocusedPanel?
        var maximizedPanel: FocusedPanel?
        var selectedClipIds: Set<String>
        var selectedGap: GapSelection?
        var selectedTimelineRange: TimelineRangeSelection?
        var selectedMediaAssetIds: Set<String>
        var selectedFolderIds: Set<String>
        var inspectedObject: InspectedObject?
        var activePreviewTabId: String
        var timelineFrame: Int
        var sourceFrame: Int
        var mediaPanelTab: MediaPanelTab
        var mediaFolderId: String?
    }

    var focusedPanel: FocusedPanel?
    var maximizedPanel: FocusedPanel? {
        didSet { if !canPresentMarkerPanel { markerPanelPresented = false } }
    }

    /// Theater is a VIEW toggle orthogonal to the stage (docs/UI_UX_CONCEPT.md §3): the player fills
    /// the window with floating transport, panels hidden; you stay in your current stage. Transient,
    /// never persisted. Esc exits.
    var theaterActive: Bool = false {
        didSet { if !canPresentMarkerPanel { markerPanelPresented = false } }
    }

    func toggleTheater() { theaterActive.toggle() }

    // MARK: - Tutorial tour

    let tour = TourController()

    // MARK: - Transient UI state

    var currentFrame: Int = 0 {
        didSet { playheadState.timelineFrame = currentFrame }
    }
    var activeFrame: Int { playheadState.timelineFrame }
    var isPlaying: Bool = false
    var selectedClipIds: Set<String> = [] {
        didSet {
            guard !selectedClipIds.isEmpty else { return }
            selectedTimelineMarkerIds = []
            timelineMarkerPreview = nil
        }
    }
    var isMarqueeSelecting: Bool = false
    var productionSequenceReviewDraft = ProductionSequenceReviewView.Draft()
    var sequenceFindingNavigation: (home: URL, target: SequenceFindingNavigation)?
    var sequenceFindingNotice: String?
    var selectedGap: GapSelection? {
        didSet {
            guard selectedGap != nil else { return }
            selectedTimelineMarkerIds = []
            timelineMarkerPreview = nil
        }
    }
    var selectedTimelineRange: TimelineRangeSelection? {
        didSet {
            guard selectedTimelineRange != nil else { return }
            selectedTimelineMarkerIds = []
            timelineMarkerPreview = nil
        }
    }
    var selectedTimelineMarkerIds: Set<String> = [] {
        didSet {
            guard !selectedTimelineMarkerIds.isEmpty else { return }
            selectedClipIds = []
            selectedGap = nil
            selectedTimelineRange = nil
        }
    }
    var timelineMarkerPreview: TimelineMarker?
    var markerPanelPresented = false
    var selectedMediaAssetIds: Set<String> = []
    var selectedFolderIds: Set<String> = []

    /// The single app-global inspected object driving the Inspector (Phase 0 selection law). The sets
    /// above are per-panel local selection (multi-select, marquee, ripple actions); only a *single*,
    /// focused object is ever inspected. Cockpit panels set this directly (`.entity`, `.shot`, `.look`);
    /// the timeline/media panels promote via `selectionInspectedObject`. See docs/UI_UX_CONCEPT.md §3.
    var inspectedObject: InspectedObject?

    /// The inspected object implied by the current timeline/media selection: a *single* selected clip or
    /// asset promotes; a marquee, a multi-selection, or an empty selection yields nil (the Inspector then
    /// shows a summary or panel content, never a half-inspected object). Consumed by the Inspector.
    var selectionInspectedObject: InspectedObject? {
        switch activePreviewTab {
        case .referenceImage(let image):
            return image.inspectedObject
        case .timeline:
            return InspectedObject.fromSelection(
                clipIDs: selectedClipIds,
                mediaAssetIDs: [],
                isMarquee: isMarqueeSelecting
            )
        case .mediaAsset:
            return InspectedObject.fromSelection(
                clipIDs: [],
                mediaAssetIDs: selectedMediaAssetIds,
                isMarquee: false
            )
        }
    }

    var selectedObjectRevisionTask: AgentTask? { revisionTask(AgentTaskSelectionContext.capture(editor: self)) }

    /// The displayed item and its source range, whatever else is selected in the workspace.
    func revisionTask(for asset: MediaAsset) -> AgentTask? {
        revisionTask(AgentTaskSelectionContext.capture(editor: self, displayed: asset))
    }

    private func revisionTask(_ context: AgentTaskSelectionContext) -> AgentTask? {
        guard let label = context.label, let target = context.target else { return nil }
        return AgentTask(title: "Revise: " + label, systemImage: "pencil",
            prompt: "Revise only this selected target: " + target + ". Apply the supplied correction through the existing project tools and respect phase gates.",
            requiresDirection: true, originContext: context.hint)
    }

    /// The Storyboard and the V2 Shot List inspect their own shot; media stays inspectable in every phase. Task capture shares this rule.
    func productionInspectorPresents(_ object: InspectedObject) -> Bool {
        switch object {
        case .mediaAsset, .projectReference: return true
        case .entity, .look, .shot, .shotUse: return !hasShotInspector
        case .clip: return false
        }
    }

    private var hasShotInspector: Bool { cockpitTab == .storyboard || (cockpitTab == .shotlist && usesProductionPlanningV2) }

    /// A media item selected after the shot takes the place of the shot's inspector.
    var productionInspectsMedia: Bool {
        switch inspectedObject {
        case .mediaAsset(let id)?: mediaAssets.contains { $0.id == id }
        case .projectReference(let id)?: projectReferenceImage(id) != nil
        default: false
        }
    }

    /// What Production inspects, also while another workspace is open.
    private var productionInspectedObject: InspectedObject? {
        get { workspaceFocus == .production ? inspectedObject : workspacePresentationStates[.production]?.inspectedObject }
        set {
            if workspaceFocus == .production { inspectedObject = newValue }
            else { workspacePresentationStates[.production]?.inspectedObject = newValue }
        }
    }

    /// Selecting a shot returns the inspector to it.
    func inspectProductionShot() {
        switch productionInspectedObject {
        case .mediaAsset?, .projectReference?: productionInspectedObject = nil
        default: break
        }
    }

    /// An object of the phase left behind closes; a media item belongs to no phase and stays.
    func closeProductionPhaseObject() {
        switch productionInspectedObject {
        case .mediaAsset?, .projectReference?: break
        default: productionInspectedObject = nil
        }
    }

    /// Agent grounding: one line describing what the user is currently inspecting/selecting, so scoped
    /// prose ("make this warmer") resolves against the selection instead of a guess — the Photoshop
    /// scope principle (docs/UI_UX_CONCEPT.md §4). Nil when nothing is selected.
    var selectionContextHint: String? {
        if activePreviewTab == .timeline && selectedTimelineMarkerIds.count > 1 {
            return "\(selectedTimelineMarkerIds.count) timeline markers are selected"
        }
        if activePreviewTab == .timeline, let marker = selectedTimelineMarker {
            return "the timeline marker \u{201C}\(marker.title)\u{201D} at \(formatTimecode(frame: marker.startFrame, fps: timeline.fps))"
        }
        if activePreviewTab == .timeline && selectedClipIds.count > 1 {

            return "\(selectedClipIds.count) timeline clips are selected"
        }
        guard let object = inspectedObject else { return nil }
        switch object {
        case .clip(let id):
            var perPrefixCount: [String: Int] = [:]
            for track in timeline.tracks {
                let prefix = track.type.trackLabelPrefix
                let ordinal = (perPrefixCount[prefix] ?? 0) + 1
                perPrefixCount[prefix] = ordinal
                guard let clip = track.clips.first(where: { $0.id == id }) else { continue }
                let name = mediaAssets.first { $0.id == clip.mediaRef }?.name ?? "clip"
                let range = "\(formatTimecode(frame: clip.startFrame, fps: timeline.fps))–\(formatTimecode(frame: clip.endFrame, fps: timeline.fps))"
                return "the timeline clip \u{201C}\(name)\u{201D} (track \(prefix)\(ordinal), \(range))"
            }
            return "a timeline clip"
        case .mediaAsset(let id):
            guard let asset = mediaAssets.first(where: { $0.id == id }) else { return "a library asset" }
            return "the library asset \u{201C}\(asset.name)\u{201D} (\(asset.type.rawValue))"
        case .entity(let ref):
            let name = bible?.entity(ref)?.name ?? ref.id
            return "the Bible \(ref.kind.rawValue) \u{201C}\(name)\u{201D}"
        case .look:
            return "the project's Look guide"
        case .shot(let id):
            if let shot = shotlist?.shots.first(where: { $0.id == id }) {
                let summary = shot.description
                return summary.isEmpty
                    ? "shot \(id) from the shotlist"
                    : "shot \(id) from the shotlist (\(String(summary.prefix(80))))"
            }
            return "shot \(id) from the shotlist"
        case .shotUse(let shot, let entity):
            return "shot \(shot)'s use of \(entity.kind.rawValue) \(entity.id)"
        case .projectReference(let id):
            guard let image = projectReferenceImage(id) else { return "a project reference input" }
            return "the project reference input \u{201C}\(image.name)\u{201D} (\(image.path))"
        }
    }

    var pendingSwapClipId: String?
    var clipClipboard: [ClipClipboardEntry] = []
    var zoomScale: Double = Defaults.pixelsPerFrame
    var canvasZoom: CGFloat = 1.0 {
        didSet {
            if canvasZoom <= 1.0 { canvasOffset = .zero }
        }
    }
    var canvasOffset: CGSize = .zero
    var timelineVisibleWidth: Double = 0
    var timelineRenderRevision: Int = 0
    var isScrubbing: Bool = false
    var toolMode: ToolMode = .pointer
    var showExportDialog: Bool = false
    var showGenerationPanel: Bool = false {
        didSet { if showGenerationPanel && !oldValue { revealMediaTools() } }
    }
    /// AIEditTab input consumed by GenerationView.
    var pendingPanelSeed: PendingPanelSeed?
    var pendingEditReplacementClipId: String?
    var pendingEditTrimmedSource: TrimmedSource?
    var pendingEditAudioPlacement: PendingAudioPlacement?
    /// Clip ids currently awaiting an AI-generated replacement.
    var pendingReplacements: Set<String> = []
    var cropEditingActive: Bool = false
    var cropAspectLock: CropAspectLock = .free
    var previewTabs: [PreviewTab] = [.timeline]
    var activePreviewTabId: String = PreviewTab.timeline.id
    var previewTabHistory: [String] = [PreviewTab.timeline.id]
    var previewTabHistoryIndex: Int = 0
    var sourcePlayheadFrame: Int = 0 {
        didSet { playheadState.sourceFrame = sourcePlayheadFrame }
    }
    var layoutPreset: LayoutPreset = {
        if let raw = UserDefaults.standard.string(forKey: "layoutPreset"),
           let preset = LayoutPreset(rawValue: raw) {
            return preset
        }
        return .default
    }() {
        didSet { UserDefaults.standard.set(layoutPreset.rawValue, forKey: "layoutPreset") }
    }
    // MARK: - Media library (in-memory, rebuilt on project open)

    var mediaAssets: [MediaAsset] = []
    var offlineMediaRefs: Set<String> = []
    var unprocessableMediaRefs: Set<String> = []
    var missingMediaRefs: Set<String> = []
    @ObservationIgnored var missingMediaRefreshTask: Task<Void, Never>?
    let mediaVisualCache = MediaVisualCache()
    let searchIndex = SearchIndexCoordinator()
    var projectURL: URL? {
        didSet {
            guard projectURL != oldValue else { return }
            productionSelectedPhase = nil
            showsAgentActivity = false
            _ = cancelAudioExtractionForProjectChange()
            if !pipelinePhaseRunCoordinator.hasRunningJobs {
                pipelinePhaseExecution.reset()
            }
            let nextProjectId = projectURL.flatMap {
                ProjectIdentity.existingUUID(for: $0)
            }
            let keepsLiveDeclaration = projectURL != nil
                && nextProjectId != nil
                && nextProjectId == projectId
                && workingCopyHome != nil
                && activeWorkingCopyKey != nil
            if !keepsLiveDeclaration {
                capturePluginDeclaration(from: projectURL)
            }
            pipelineAgentHarness.reset()
            workflowHandoffPending = false
            // Identity is the package UUID (travels with the file), resolved once here so the working
            // copy, caches, and telemetry all key off the same stable id.
            projectId = nextProjectId
            prepareWorkingCopy()
            discardForeignReferencePreviews()
        }
    }
    private(set) var projectId: String?

    // MARK: - Working copy (crash-safe editing home; synced into the .ngv package on save)

    /// The engine/agent edit here, NOT inside the `.ngv` package, so the project on disk stays pristine
    /// and unsaved work survives a crash. Nil until the project opens. See `docs/PROJECT_STORAGE.md`.
    private(set) var workingCopyHome: URL?
    /// The key of the copy currently live in THIS session. A rename/move keeps the package UUID, so the
    /// key is unchanged — used to tell "re-pointed at my own live copy" apart from "opened a project",
    /// so a move never re-reads the session's edits as crash-recovered.
    private var activeWorkingCopyKey: String?
    private var activeWorkingCopyGeneration: UUID? {
        didSet {
            if activeWorkingCopyGeneration != oldValue { pendingReplacements.removeAll() }
        }
    }
    private var preopenedWorkingCopy: (
        packageURL: URL,
        key: String,
        result: ProjectWorkingCopy.OpenResult
    )?
    /// A crash left a working copy from the last session — the UI offers to restore it. Bindable so the
    /// recovery alert can dismiss itself.
    var recoveredUnsavedWork = false
    /// Marks the document edited when the pipeline changes (so the user is prompted to save, which
    /// persists the working copy into the package). Set by the owning document.
    var onPipelineChanged: (() -> Void)?
    var onWorkingCopyReset: (@MainActor (URL) async -> Bool)?

    /// Stable store key derived once when `projectURL` changes. It never re-reads a package mid-save.
    var workingCopyKey: String? { projectId.map { "p-" + $0 } }

    /// The key of the working copy this session actually opened and has been writing into.
    var openWorkingCopyKey: String? { activeWorkingCopyKey }
    var openWorkingCopyGeneration: UUID? { activeWorkingCopyGeneration }

    var needsSavedProjectReload: Bool {
        workingCopyReloadGeneration != nil && workingCopyReloadGeneration == activeWorkingCopyGeneration
    }

    /// A failed change that couldn't be taken back yet. Writing on top of it would mix two states.
    var workingCopyChangeIsUnsettled: Bool {
        activeWorkingCopyKey.map { WorkingCopyCommit.isUnsettled(ProjectWorkingCopy.home($0)) } ?? false
    }

    /// A newer app wrote files into the open working copy, found when they were read again.
    @ObservationIgnored private var newerWorkingCopy: URL?

    var workingCopyWriteBlockReason: String? {
        if recoveryDiscardTask != nil { return "Wait for the saved project to finish reloading before saving." }
        if needsSavedProjectReload { return "The saved project could not be reloaded. Retry reload or close and reopen the project before saving." }
        if workingCopyChangeIsUnsettled { return "The last change couldn't be written. Check the disk, then try again." }
        if let newerWorkingCopy, newerWorkingCopy == workingRoot { return ProjectWorkingCopy.PersistError.newerProjectFiles.message }
        return nil
    }

    private func resetNativePlanningHistory() {
        sequenceFindingNavigation = nil
        sequenceFindingNotice = nil
        productionSequenceReviewDraft.clear()
        productionSequenceReviewDraft = ProductionSequenceReviewView.Draft()
        PipelineStoryboardEditor.resetHistory(editor: self)
        PipelineShotPlanningEditor.resetHistory(editor: self)
        PipelineBibleEditor.resetHistory(editor: self)
        PipelineProductionPlanWriter.resetNativeHistory(editor: self)
        storyDraftsByProject.removeAll()
        renderReviewDraftsByProject.removeAll()
        nativePlanningDraftRevision &+= 1
        productionSelectedPhase = nil
        storyboardPlanningSelection = nil
        productionPlanSelection = nil
        cockpitPackSurfaceID = nil
        acknowledgedReviewRequests.removeAll()
        projectStateLoadToken &+= 1
        engineArtifactsLoadToken &+= 1
    }

    func adoptWorkingCopy(
        _ result: ProjectWorkingCopy.OpenResult,
        key: String,
        packageURL: URL
    ) {
        preopenedWorkingCopy = (packageURL, key, result)
        if projectURL == packageURL {
            prepareWorkingCopy()
        } else {
            projectURL = packageURL
        }
    }

    /// Materialize the complete package into Recovery, or adopt a crash-surviving dirty copy.
    private func prepareWorkingCopy() {
        guard let projectURL else {
            recoveredUnsavedWork = false
            preopenedWorkingCopy = nil
            resetNativePlanningHistory()
            workingCopyHome = nil
            activeWorkingCopyKey = nil
            activeWorkingCopyGeneration = nil
            refreshProductionPipelineMarker()
            return
        }
        if let preopenedWorkingCopy,
           preopenedWorkingCopy.packageURL.standardizedFileURL
            == projectURL.standardizedFileURL {
            self.preopenedWorkingCopy = nil
            resetNativePlanningHistory()
            workingCopyHome = preopenedWorkingCopy.result.home
            activeWorkingCopyKey = preopenedWorkingCopy.key
            activeWorkingCopyGeneration = preopenedWorkingCopy.result.generation
            recoveredUnsavedWork = preopenedWorkingCopy.result.recoveredUnsaved
            adoptRecoveredProductionStart()
            rebindProjectMediaURLs()
            refreshProductionPipelineMarker()
            verifyPackWiring()
            Task { [weak self] in await self?.refreshEngineState() }
            return
        }
        guard let key = workingCopyKey else {
            recoveredUnsavedWork = false
            resetNativePlanningHistory()
            workingCopyHome = nil
            activeWorkingCopyKey = nil
            activeWorkingCopyGeneration = nil
            mediaPanelToast = MediaPanelToast(
                message: "The project identity is unavailable. Reopen the project."
            )
            refreshProductionPipelineMarker()
            return
        }
        // A move/rename keeps the package UUID, so the key is unchanged and the copy already open this
        // session is still ours — re-opening it would misread our own unsaved edits as crash-recovered.
        // Only open when the identity actually changed (first open, or Save-As to a new identity).
        if key == activeWorkingCopyKey, workingCopyHome != nil {
            refreshProductionPipelineMarker()
            return
        }
        recoveredUnsavedWork = false
        let result: ProjectWorkingCopy.OpenResult
        do {
            result = try ProjectWorkingCopy.open(key: key, packageURL: projectURL)
        } catch {
            resetNativePlanningHistory()
            workingCopyHome = nil
            activeWorkingCopyKey = nil
            activeWorkingCopyGeneration = nil
            mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            refreshProductionPipelineMarker()
            return
        }
        resetNativePlanningHistory()
        workingCopyHome = result.home
        activeWorkingCopyKey = key
        activeWorkingCopyGeneration = result.generation
        recoveredUnsavedWork = result.recoveredUnsaved
        adoptRecoveredProductionStart()
        rebindProjectMediaURLs()
        refreshProductionPipelineMarker()
        verifyPackWiring()
        Task { [weak self] in await self?.refreshEngineState() }
    }

    /// A format chosen or a production started after the last save is not in the saved project; the open verified it.
    private func adoptRecoveredProductionStart() {
        guard recoveredUnsavedWork, let home = workingCopyHome, let projectURL, let key = activeWorkingCopyKey else { return }
        if let chosen = UnsavedFormatChoice.recovered(from: home, packageURL: projectURL, key: key) {
            activePluginName = chosen.id
            declaredPluginName = chosen.id
            declaredPluginBinding = chosen
            return
        }
        guard declaredProductionContract == nil,
              ProjectPluginSettings.bindingResolution(projectURL: home) == .absent else { return }
        activePluginName = nil
        declaredPluginName = nil
        declaredPluginBinding = nil
        if case .bound(let contract) = ProjectPluginSettings.productionContractResolution(projectURL: home) {
            declaredProductionContract = contract
        }
    }

    /// True when the project DECLARES a pack that the runtime can't actually see in this session — the
    /// P0-class silent break (pack phases/gates/analysis all off). Drives a loud banner; the app must
    /// never quietly degrade to "generic" behavior on a pack project.
    private(set) var packWiringBroken: PackWiring.Result?

    /// Deterministic, LLM-free startup check: does the pack the package declares actually resolve AND run
    /// in the registry the runtime builds from the WORKING COPY (where the cockpit/tools/gates look)?
    private func verifyPackWiring() {
        guard let home = workingCopyHome else { packWiringBroken = nil; return }
        let resolved = ProjectPluginSettings.activePlugin(projectURL: home)
        let result = PackWiring.verify(expected: declaredPluginName, resolved: resolved,
                                       registry: PackCatalog.registry(activePack: resolved))
        if !result.isWired {
            Log.project.error(
                "PACK WIRING BROKEN (\(String(describing: result))): the project declares pack "
                    + "\"\(declaredPluginName ?? "?")\" but the runtime can't see it — its phases, gates and "
                    + "analysis are OFF this session.")
        }
        packWiringBroken = result.isWired ? nil : result
    }

    /// Keep the recovered working copy (it's already the live editing state) and mark the document
    /// edited so a save persists it back into the package.
    func keepRecoveredWork() {
        if let reason = workingCopyWriteBlockReason {
            mediaPanelToast = MediaPanelToast(message: reason)
            recoveredUnsavedWork = true
            return
        }
        recoveredUnsavedWork = false
        onPipelineChanged?()
        generationBatchCoordinator.resume(editor: self)
        Task { [weak self] in
            guard let self else { return }
            await self.generationService.reconcileOpenRuns(editor: self)
        }
    }

    /// Throw away the recovered working copy and start from the last saved project state.
    @discardableResult
    func discardRecoveredWork(
        beforeInstall: (@MainActor @Sendable () async throws -> Void)? = nil
    ) -> Task<Void, Never>? {
        guard recoveryDiscardTask == nil, let projectURL, let key = activeWorkingCopyKey,
              let generation = activeWorkingCopyGeneration, let home = workingCopyHome else { return nil }
        let root = DataRootResolver.dataRoot(of: home) ?? home
        let coordinator = pipelinePhaseRunCoordinator
        guard let lease = coordinator.beginMutation(projectRoot: root, label: "Discard recovered work") else {
            mediaPanelToast = MediaPanelToast(message: "Wait for the current project action before discarding recovered work.")
            recoveredUnsavedWork = true
            return nil
        }
        let id = UUID()
        recoveryDiscardInProgress = true; recoveredUnsavedWork = false
        let task = Task { @MainActor [weak self] in
            defer { coordinator.endMutation(projectRoot: root, id: lease) }
            guard let self else { return }
            defer { if self.recoveryDiscardTask?.id == id { self.recoveryDiscardTask = nil; self.recoveryDiscardInProgress = false } }
            @MainActor func isCurrent() -> Bool {
                self.projectURL == projectURL && self.workingCopyHome == home
                    && self.activeWorkingCopyKey == key && self.activeWorkingCopyGeneration == generation
            }
            do {
                let preparation = Task.detached(priority: .userInitiated) {
                    try ProjectWorkingCopy.prepareRematerialization(key: key, packageURL: projectURL,
                        expectedGeneration: generation, validate: VideoProject.validateEditableContents)
                }
                let prepared = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: { preparation.cancel() }
                let installed: ProjectWorkingCopy.OpenResult
                do {
                    try await beforeInstall?()
                    installed = try prepared.commit {
                        try Task.checkCancellation()
                        guard isCurrent(), coordinator.holdsMutation(projectRoot: root, id: lease) else {
                            throw ProjectWorkingCopy.PersistError.workingCopyChanged
                        }
                    }
                } catch {
                    await Task.detached(priority: .utility) { prepared.discard() }.value
                    throw error
                }
                self.resetNativePlanningHistory()
                self.workingCopyHome = installed.home
                self.activeWorkingCopyGeneration = installed.generation
                self.workingCopyReloadGeneration = installed.generation
                await Task.detached(priority: .utility) { prepared.discard() }.value
                guard !Task.isCancelled, self.projectURL == projectURL, self.activeWorkingCopyKey == key,
                      self.activeWorkingCopyGeneration == installed.generation else { return }
                self.capturePluginDeclaration(from: projectURL)
                if let reload = self.onWorkingCopyReset {
                    guard await reload(installed.home) else {
                        if !Task.isCancelled, self.projectURL == projectURL, self.activeWorkingCopyKey == key,
                           self.activeWorkingCopyGeneration == installed.generation {
                            self.mediaPanelToast = MediaPanelToast(message: "The saved project could not be reloaded. Retry reload or close and reopen the project.")
                            self.recoveredUnsavedWork = true
                        }
                        return
                    }
                }
                guard !Task.isCancelled, self.projectURL == projectURL, self.workingCopyHome == installed.home,
                      self.activeWorkingCopyKey == key, self.activeWorkingCopyGeneration == installed.generation else { return }
                self.workingCopyReloadGeneration = nil
                self.rebindProjectMediaURLs()
                self.refreshProductionPipelineMarker()
                self.verifyPackWiring()
                coordinator.endMutation(projectRoot: root, id: lease)
                await self.refreshEngineState()
            } catch {
                if !Task.isCancelled, isCurrent() {
                    Log.project.error(
                        "discard recovery failed: \(error.localizedDescription)"
                    )
                    self.mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
                    self.recoveredUnsavedWork = true
                }
            }
        }
        recoveryDiscardTask = (id, task)
        return task
    }

    /// Discard the working copy on a clean close (so no false crash-recovery prompt next time).
    func releaseWorkingCopy(afterGenerationRestoration restoration: Task<Void, Never>? = nil) {
        let recoveryStop = recoveryDiscardTask?.task
        recoveryStop?.cancel()
        let startupStop = cancelProductionStartupForClose()
        let generationWasRunning = generationBatchCoordinator.hasCloseWork
        let generationStop = generationBatchCoordinator.cancelForClose()
        let reviewRegistry = agentService.reviewChildRegistry
        let reviewRun = renderReviewRun
        let reviewWasRunning = reviewRegistry.activeRunID != nil
            || reviewRun.state == .running || reviewRun.state == .preparing || reviewRun.state == .stopping
        let reviewStop = Task { @MainActor in
            await reviewRun.cancel()
            await reviewRegistry.cancelAll()
        }
        guard let key = activeWorkingCopyKey,
              let generation = activeWorkingCopyGeneration
        else { return }
        let dataRoot = workingCopyHome.flatMap {
            DataRootResolver.dataRoot(of: $0)
        }
        if let dataRoot { BpyMediaReadScope.close(root: dataRoot, generation: generation) }
        let phaseCoordinator = pipelinePhaseRunCoordinator
        let importTail = mediaImportTail
        let extractionTask = cancelAudioExtractionForProjectChange()
        if importTail != nil {
            cancelMediaImport()
        }
        let phaseIsRunning = dataRoot.map {
            phaseCoordinator.runningPhase(projectRoot: $0) != nil
        } ?? false
        let exportIsRunning = ExportQueue.shared.jobs(ownerKey: key).contains {
            !$0.status.isTerminal
        }
        if exportIsRunning {
            ExportQueue.shared.cancelAll(ownerKey: key)
        }
        resetNativePlanningHistory()
        workingCopyHome = nil
        activeWorkingCopyKey = nil
        activeWorkingCopyGeneration = nil
        if restoration != nil || recoveryStop != nil || startupStop != nil || importTail != nil || extractionTask != nil || phaseIsRunning || exportIsRunning || reviewWasRunning || generationWasRunning {

            Task { @MainActor [phaseCoordinator] in
                await recoveryStop?.value
                await startupStop?.value
                await generationStop.value
                await restoration?.value
                await reviewStop.value
                _ = await importTail?.value
                _ = await extractionTask?.value
                if let dataRoot, phaseIsRunning {
                    await phaseCoordinator.waitUntilIdle(
                        projectRoot: dataRoot
                    )
                }
                if exportIsRunning {
                    await ExportQueue.shared.waitUntilIdle(ownerKey: key)
                }
                ExportQueue.shared.release(ownerKey: key)
                ProjectWorkingCopy.discard(
                    key: key,
                    ifGeneration: generation
                )
            }
        } else {
            ExportQueue.shared.release(ownerKey: key)
            ProjectWorkingCopy.discard(
                key: key,
                ifGeneration: generation
            )
        }
    }

    /// The project's ACTIVE format plugin — exactly one, or nil for the generic workflow. Installed
    /// plugins stay inert until activated here (gallery in Project settings). The embedded runtime
    /// loads only this plugin's dir; changing it applies to the NEXT agent session.
    private(set) var activePluginName: String?
    /// Trusted snapshot verified independently against the mutable working-copy file.
    private(set) var declaredPluginName: String?
    /// Exact trusted pack identity captured independently from the mutable working copy.
    private(set) var declaredPluginBinding: ProjectPackBinding?
    private(set) var declaredProductionContract: HostProductionContractBinding?
    var storyboardAnimaticPlayback: StoryboardAnimaticController?
    /// The Audio Analysis transport while that surface is on screen in the Production center.
    var analysisListening: AnalysisListeningTransport?

    private func capturePluginDeclaration(from projectURL: URL?) {
        if case .bound(let contract) = ProjectPluginSettings.productionContractResolution(projectURL: projectURL) {
            declaredProductionContract = contract
        } else { declaredProductionContract = nil }
        switch ProjectPluginSettings.bindingResolution(projectURL: projectURL) {
        case .absent:
            activePluginName = nil
            declaredPluginName = nil
            declaredPluginBinding = nil
        case .bound(let binding):
            activePluginName = binding.id
            declaredPluginName = binding.id
            declaredPluginBinding = projectURL.map {
                ProjectPackMigration.effectiveBinding(persisted: binding, projectURL: $0)
            } ?? binding
        case .unreadable:
            activePluginName = nil
            declaredPluginName = nil
            declaredPluginBinding = nil
        }
    }

    /// Whether the on-disk production pipeline (`pipeline/project.yaml`) exists. SYNCHRONOUS ground
    /// truth for "production has started" — cached from a disk probe on `projectURL` change and after
    /// scaffold, NOT the async `projectState` (which is nil during its load window, which would briefly
    /// reopen the format lock on an already-started project).
    private(set) var hasProductionPipeline = false

    private func refreshProductionPipelineMarker() {
        // Production has started if EITHER the live working copy OR the saved package holds a pipeline —
        // covers an unsaved just-started production (working copy only) and a freshly-opened project
        // (package only, before the working copy materializes).
        let roots = [workingCopyHome, projectURL].compactMap { $0 }
        hasProductionPipeline = roots.contains { DataRootResolver.dataRoot(of: $0) != nil }
        if let dataRoot = workingCopyHome.flatMap({ DataRootResolver.dataRoot(of: $0) }) {
            do {
                if let key = openWorkingCopyKey,
                   try ExportQueue.shared.recoverInterruptedDeliveries(
                       ownerKey: key,
                       dataRoot: dataRoot
                   ) {
                    onPipelineChanged?()
                }
            } catch {
                Log.export.error("delivery recovery failed: \(error.localizedDescription)")
            }
        }
    }

    /// The format may change only until production starts — after that its pipeline artifacts
    /// (phases/bible/shotlist) are format-specific and switching would strand them. Generic counts as
    /// a started workflow once its pipeline exists on disk. Gates on the durable marker, not async
    /// state, so no load window can reopen it.
    var canChangeFormat: Bool { !hasProductionPipeline && !productionStarting && declaredProductionContract == nil }

    /// Enforced at the MODEL so every surface (title-bar chip, project cockpit) honors the lock — not
    /// just the ones that remembered to check. A no-op once production has started.
    func setActivePlugin(_ name: String?) {
        guard let home = workingCopyHome, let projectURL, let key = activeWorkingCopyKey, canChangeFormat else { return }
        do {
            let binding: ProjectPackBinding?
            if let name {
                guard let resolvedBinding = PluginLoader.liveBinding(id: name) else {
                    mediaPanelToast = MediaPanelToast(
                        message: "Restart NexGenVideo before activating this format pack."
                    )
                    return
                }
                try UnsavedFormatChoice.choose(resolvedBinding, workingCopy: home, packageURL: projectURL, key: key)
                binding = resolvedBinding
            } else {
                try ProjectPluginSettings.setActivePlugin(nil, projectURL: home)
                binding = nil
            }
            activePluginName = name
            declaredPluginName = name
            declaredPluginBinding = binding
            onPipelineChanged?()
        } catch {
            mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
        }
    }

    /// The generic-workflow entry (docs/UI_UX_CONCEPT.md, Epic #98/G): every project can start AI
    /// production — no plugin required. Composes a deterministic agent command (concrete paths, no
    /// guessing) that initializes the engine pipeline inside the working copy, then hands off to
    /// assisted brief drafting. Plugins later SPECIALIZE this generic baseline; they never gate it.
    /// True until the host scaffold becomes visible or fails.
    private(set) var productionStarting = false
    @ObservationIgnored private var workflowHandoffPending = false

    func didStartProductionTurn() {
        workflowHandoffPending = false
    }

    // A kickoff that could not be sent while the agent backend was unavailable is sent once it becomes ready.
    private func retryPendingWorkflowHandoff() {
        guard workflowHandoffPending else { return }
        Task { await refreshEngineState() }
    }

    /// Whether every production-start affordance must be disabled.
    var productionStarted: Bool { productionStarting || hasProductionPipeline }

    func startProduction() {
        guard AppState.shared.permitsNewProjectWork,
              let url = projectURL, let key = openWorkingCopyKey, let generation = openWorkingCopyGeneration,
              !productionStarting, productionStartupTask == nil, !hasProductionPipeline,
              !agentService.isStreaming, !agentService.isComposerBlocked else { return }
        guard !ExportQueue.shared.jobs(ownerKey: key).contains(where: { !$0.status.isTerminal }) else {
            mediaPanelToast = MediaPanelToast(message: "Finish the current export first. The workflow cannot change while delivery is running.")
            return
        }
        let home = ProjectWorkingCopy.home(key)
        let root = home.appendingPathComponent(DataRootResolver.pipelineDirname)
        let declaration = ProjectPackGate.MutationDeclaration(packName: declaredPluginName,
            binding: declaredPluginBinding, productionContract: declaredProductionContract)
        // Without a format pack, the app's own production contract is declared together with the new pipeline.
        let productionContract = declaration.packName == nil ? HostProductionContractBinding.current : nil
        let declaresContract = productionContract != declaration.productionContract
        let projectID = projectId
        let coordinator = pipelinePhaseRunCoordinator
        guard workingRoot == home,
              let lease = coordinator.beginMutation(projectRoot: root, label: "Start production") else { return }
        let name = url.deletingPathExtension().lastPathComponent
        let extraDirs = PackCatalog.projectDirs(activePack: declaration.packName)
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: declaration.packName,
                declaredBinding: declaration.binding, declaredProductionContract: declaration.productionContract)
            try ProjectWorkingCopy.markDirty(key: key)
            _ = try ProjectLocalFile.ensureDirectory(DataRootResolver.pipelineDirname, dataRoot: home)
        } catch {
            coordinator.endMutation(projectRoot: root, id: lease)
            mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            return
        }
        resetNativePlanningHistory()
        productionStarting = true
        workflowHandoffPending = true
        setWorkspaceFocus(.production)
        showsAgentActivity = false
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            var holdsLease = true
            var committed = false
            var contractDeclared = false
            defer { if holdsLease { coordinator.endMutation(projectRoot: root, id: lease) } }
            guard let self else { return }
            defer {
                if self.productionStartupTask?.id == id {
                    self.productionStartupTask = nil
                    self.productionStarting = false
                    if !committed { self.workflowHandoffPending = false }
                }
            }
            @MainActor func requireCurrent() throws {
                try Task.checkCancellation()
                guard self.projectURL == url, self.projectId == projectID, self.workingRoot == home,
                      self.openWorkingCopyKey == key, self.openWorkingCopyGeneration == generation,
                      self.declaredPluginName == declaration.packName, self.declaredPluginBinding == declaration.binding,
                      self.declaredProductionContract == declaration.productionContract,
                      !self.agentService.isStreaming, !self.agentService.isComposerBlocked,
                      coordinator.holdsMutation(projectRoot: root, id: lease) else {
                    throw GateBlocked("The project changed while starting production. Start again in the current project.")
                }
                _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: declaration.packName,
                    declaredBinding: declaration.binding, declaredProductionContract: declaration.productionContract)
            }
            do {
                try requireCurrent()
                let preparation = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    _ = try ProjectPackGate.requireMutation(projectURL: home, declaredPack: declaration.packName,
                        declaredBinding: declaration.binding, declaredProductionContract: declaration.productionContract)
                    let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: root)
                    let transaction = try ProjectWorkingCopy.preparePipelineTransaction(at: root) { staging in
                        try Task.checkCancellation()
                        let stagingHome = FrameInventory.projectHome(of: staging)
                        if declaresContract {
                            try ProjectPluginSettings.setProductionContract(productionContract, projectURL: stagingHome)
                        }
                        do {
                            _ = try ProjectScaffold.initProject(home: stagingHome, name: name,
                                mode: productionContract == .current ? .generic : .beat, extraDirs: extraDirs)
                        } catch ProjectScaffold.ScaffoldError.alreadyAProject {
                            guard DataRootResolver.dataRoot(of: stagingHome) != nil else {
                                throw GateBlocked("This project already has production files, but its project file can't be read. Nothing was changed.")
                            }
                        }
                        try Task.checkCancellation()
                        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: staging,
                            expectedPack: declaration.binding, expectedProductionContract: productionContract) else {
                            throw GateBlocked("The new production workflow could not be read.")
                        }
                        try PhaseContractRuntime.initializeWorkflowStateIfNeeded(dataRoot: staging, workflow: workflow)
                        return true
                    }
                    do { try fence.requireUnchanged(); return (transaction, fence) }
                    catch { transaction.discard(); throw error }
                }
                let prepared = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
                do {
                    try requireCurrent()
                    try await self.productionStartupPreparationBarrier?()
                    try requireCurrent()
                    _ = try prepared.0.commit { _ in
                        try requireCurrent()
                        try prepared.1.requireCanonicalRootsUnchanged()
                        if declaresContract {
                            try ProjectPluginSettings.setProductionContract(productionContract, projectURL: home)
                            contractDeclared = true
                        }
                    }
                    committed = true
                    self.declaredProductionContract = productionContract
                } catch {
                    if contractDeclared { try? ProjectPluginSettings.setProductionContract(nil, projectURL: home) }
                    await Task.detached(priority: .utility) { prepared.0.discard() }.value
                    throw error
                }
                await Task.detached(priority: .utility) { prepared.0.discard() }.value
                coordinator.endMutation(projectRoot: root, id: lease)
                holdsLease = false
                self.onPipelineChanged?()
                await self.refreshEngineState()
            } catch {
                guard !Task.isCancelled, self.projectId == projectID, self.workingRoot == home,
                      self.openWorkingCopyKey == key, self.openWorkingCopyGeneration == generation else { return }
                self.mediaPanelToast = MediaPanelToast(message: "Couldn't set up the production pipeline: \(error.localizedDescription)")
            }
        }
        productionStartupTask = (id, task)
    }

    @discardableResult
    func cancelProductionStartupForClose() -> Task<Void, Never>? {
        productionStartupTask?.task.cancel()
        return productionStartupTask?.task
    }

    func waitForProductionStartup() async {
        await productionStartupTask?.task.value
    }

    func runActivePackStarter() {
        guard activePluginName != nil else { return }
        guard !productionStarting else { return }
        agentService.streamError = nil
        if hasProductionPipeline {
            let reconciliation = pipelineAgentHarness.reconcile(editor: self)
            if let failure = reconciliation.failure {
                reportWorkflowPreparationFailure(failure)
                workflowHandoffPending = false
                return
            }
            if !reconciliation.isReady {
                if agentService.pendingDialog?.purpose == .workflowIntake {
                    workflowHandoffPending = true
                }
                return
            }
            guard !agentService.isComposerBlocked, !agentService.isStreaming else { return }
            let order: AgentTask
            if let starter = completedWorkflowStarter() {
                order = .init(title: starter.title, systemImage: "puzzlepiece.extension", prompt: starter.prompt, phase: nil)
            } else {
                let prompt = reconciliation.agentPrompt
                    ?? "Continue from the next unapproved production phase."
                let phase = projectState?.nextPhaseName
                order = .init(title: phase.map { "Continue \(PhaseDisplay.label($0))" } ?? "Continue production",
                              systemImage: "play", prompt: prompt, phase: phase)
            }
            if agentService.sendWorkOrder(order, direction: "", mentions: []) {
                workflowHandoffPending = false
            }
        } else {
            startProduction()
        }
    }

    /// The pinned pack's own starter once every phase is approved, e.g. the Music Video cover utility.
    func completedWorkflowStarter() -> PackStarter? {
        completedWorkflowPack().flatMap { $0.pack.starters(for: $0.progress).first }
    }

    /// Resolves the completed-workflow starter's id off the main actor; the starter prompt reads packaged documents.
    func completedWorkflowStarterID() async -> String? {
        guard let resolved = completedWorkflowPack() else { return nil }
        return await Task.detached(priority: .utility) { resolved.pack.starters(for: resolved.progress).first?.id }.value
    }

    private func completedWorkflowPack() -> (pack: any Pack, progress: PackProgress)? {
        guard let state = projectState, state.isComplete, state.nextPhaseName == nil,
              let binding = declaredPluginBinding, binding.id == activePluginName,
              let pack = PackCatalog.pack(named: binding.id), pack.version == binding.version else { return nil }
        let progress = PackProgress(nextPhase: nil, approvedPhases: state.phases.filter(\.approved).count,
                                    totalPhases: state.phases.count)
        return progress.isComplete ? (pack, progress) : nil
    }

    private func reportWorkflowPreparationFailure(_ diagnostic: String) {
        Log.agent.error("Workflow preparation failed: \(diagnostic)")
        agentService.streamError = .upstream(
            "Couldn't prepare the next production phase. Reopen the project and try again."
        )
    }

    /// Complete live project root used by the editor, agent, media layer, and pipeline engine.
    var workingRoot: URL? { workingCopyHome }

    private func rebindProjectMediaURLs() {
        for asset in mediaAssets {
            guard let entry = mediaManifest.entries.first(where: { $0.id == asset.id }),
                  case .project = entry.source,
                  let url = mediaResolver.expectedURL(for: asset.id) else { continue }
            asset.url = url
        }
    }

    // Placeholder replaced in init() — @Observable doesn't support lazy var
    private(set) var mediaResolver: MediaResolver = MediaResolver(
        manifest: { MediaManifest() }, projectURL: { nil }
    )

    let generationService = GenerationService()
    let agentService: AgentService
    let pipelineAgentHarness = PipelineAgentHarness()
    let pipelinePhaseExecution = PipelinePhaseExecutionState()
    let pipelinePhaseRunCoordinator = PipelinePhaseRunCoordinator()
    let generationBatchCoordinator = GenerationBatchCoordinator()
    let phaseSpendApproval = PhaseSpendApprovalController()
    let renderReviewRun = PipelineRenderReviewRun()
    let phaseApprovalReadiness = PhaseApprovalReadinessModel()

    var agentPanelVisible: Bool {
        get { showsAgentActivity }
        set {
            if newValue {
                setWorkspaceFocus(.production)
                theaterActive = false
            }
            showsAgentActivity = newValue
        }
    }

    var agentConversationHistoryPresented = false

    var mediaPanelVisible: Bool = {
        UserDefaults.standard.object(forKey: "mediaPanelVisible") as? Bool ?? true
    }() {
        didSet {
            if !isRestoringWorkspacePresentation {
                UserDefaults.standard.set(mediaPanelVisible, forKey: "mediaPanelVisible")
            }
        }
    }

    var inspectorPanelVisible: Bool = {
        UserDefaults.standard.object(forKey: "inspectorPanelVisible") as? Bool ?? true
    }() {
        didSet {
            if !isRestoringWorkspacePresentation {
                UserDefaults.standard.set(inspectorPanelVisible, forKey: "inspectorPanelVisible")
            }
        }
    }

    var isSidebarPresented: Bool {
        guard !theaterActive else { return false }
        if let maximizedPanel = presentedMaximizedPanel {
            return maximizedPanel == sidebarPanel
        }
        return mediaPanelVisible
    }

    var isInspectorPresented: Bool {
        guard !theaterActive else { return false }
        if let maximizedPanel = presentedMaximizedPanel {
            return maximizedPanel == .inspector
        }
        return presentedInspectorVisible
    }

    func toggleSidebarPresentation() {
        if theaterActive {
            theaterActive = false
            maximizedPanel = nil
            mediaPanelVisible = true
        } else if let maximizedPanel = presentedMaximizedPanel {
            self.maximizedPanel = nil
            mediaPanelVisible = maximizedPanel != sidebarPanel
        } else {
            mediaPanelVisible.toggle()
        }
    }

    func revealInspector() {
        if workspaceFocus == .production { showsAgentActivity = false }
        theaterActive = false
        if maximizedPanel != .inspector { maximizedPanel = nil }
        inspectorPanelVisible = true
    }

    func toggleInspectorPresentation() {
        if productionActivityVisible {
            showsAgentActivity = false
            inspectorPanelVisible = false
        } else if theaterActive {
            theaterActive = false
            maximizedPanel = nil
            inspectorPanelVisible = true
        } else if let maximizedPanel {
            self.maximizedPanel = nil
            inspectorPanelVisible = maximizedPanel != .inspector
        } else {
            inspectorPanelVisible.toggle()
        }
    }

    private var sidebarPanel: FocusedPanel {
        switch workspaceFocus {
        case .media: .mediaFolders
        case .edit: .media
        case .production: .agent
        case .postproduction, .export: .project
        }
    }

    /// Per-project and session-scoped. Presentation state is retained independently per workspace.
    private(set) var workspaceFocus: WorkspaceFocus = .production

    /// Single gate for timeline editing: only Edit exposes mutation chrome and shortcuts.
    var allowsTimelineEditChrome: Bool { workspaceFocus == .edit }

    // The marker panel is a popover on the timeline toolbar, so it opens only while that toolbar is on screen.
    var canPresentMarkerPanel: Bool {
        (workspaceFocus == .edit || workspaceFocus == .postproduction) && !theaterActive
            && (maximizedPanel == nil || maximizedPanel == .timeline)
    }

    /// Selected tab of the Project cockpit. Kept on the view model (not local `@State`) so the status
    /// strip can deep-link into a specific panel (e.g. clicking it opens Project → Pipeline).
    var productionSelectedPhase: String?
    var showsAgentActivity = false {
        didSet { if showsAgentActivity, workspaceFocus == .production { theaterActive = false } }
    }

    var productionActivityVisible: Bool { workspaceFocus == .production && showsAgentActivity && !theaterActive }
    var presentedInspectorVisible: Bool { inspectorPanelVisible || productionActivityVisible }
    var presentedMaximizedPanel: FocusedPanel? {
        theaterActive ? .preview : productionActivityVisible ? nil : maximizedPanel
    }
    var cockpitTab: CockpitTab = .pipeline {
        didSet { if cockpitTab != oldValue, hasShotInspector { inspectProductionShot() } }
    }
    var storyboardPlanningSelection: StoryboardPlanningSelection?
    var productionPlanSelection: ProductionPlanSelection?
    var acknowledgedReviewRequests: Set<String> = []
    @ObservationIgnored private var decisionDraftsByProject: [URL: [String: DecisionNoteDraft]] = [:]
    func decisionNoteDraft(phase: String, action: DecisionNoteDraft.Action) -> DecisionNoteDraft {
        let project = projectURL ?? workingRoot ?? URL(fileURLWithPath: "/")
        let key = phase + ":" + action.rawValue
        if let draft = decisionDraftsByProject[project]?[key] { return draft }
        let draft = DecisionNoteDraft(phase: phase, action: action)
        decisionDraftsByProject[project, default: [:]][key] = draft
        return draft
    }

    @ObservationIgnored private var storyDraftsByProject: [URL: StoryPanelDrafts] = [:]
    var storyPanelDrafts: StoryPanelDrafts {
        _ = nativePlanningDraftRevision
        let key = workingRoot ?? URL(fileURLWithPath: "/")
        if let drafts = storyDraftsByProject[key] { return drafts }
        let drafts = StoryPanelDrafts()
        storyDraftsByProject[key] = drafts
        return drafts
    }
    @ObservationIgnored private var renderReviewDraftsByProject: [URL: ProductionRenderReviewDraft] = [:]
    var renderReviewDraft: ProductionRenderReviewDraft {
        _ = nativePlanningDraftRevision
        let key = workingRoot ?? URL(fileURLWithPath: "/")
        if let draft = renderReviewDraftsByProject[key] { return draft }
        let draft = ProductionRenderReviewDraft()
        renderReviewDraftsByProject[key] = draft
        return draft
    }

    /// When non-nil, a pack-contributed cockpit surface (by id) is the active cockpit view, overriding
    /// `cockpitTab`. Cleared when a generic tab is selected or the surface's data goes away.
    var cockpitPackSurfaceID: String?

    /// Reveal the Project cockpit on a specific panel without changing pipeline state.
    func revealCockpit(_ tab: CockpitTab) {
        switch tab {
        case .story: productionSelectedPhase = "brief"
        case .productionDesign: productionSelectedPhase = "production_design"
        case .treatment: productionSelectedPhase = "treatment"
        case .script: productionSelectedPhase = "script"
        case .storyboard: productionSelectedPhase = "storyboard"
        case .shotPlanning: productionSelectedPhase = "shot_planning"
        case .renderReview: productionSelectedPhase = "render_review"
        case .bible: productionSelectedPhase = "bible"
        case .shotlist: productionSelectedPhase = "shotlist"
        case .project: productionSelectedPhase = "project_init"
        case .pipeline: productionSelectedPhase = projectState?.nextPhaseName
        case .review:
            if !["sanity", "frames", "render"].contains(productionSelectedPhase ?? "") {
                productionSelectedPhase = "sanity"
            }
        }
        cockpitTab = tab
        cockpitPackSurfaceID = nil
        setWorkspaceFocus(.production)
    }

    /// Restore the target workspace's UI context without mutating project, pipeline, or undo state.
    func setWorkspaceFocus(_ focus: WorkspaceFocus) {
        guard focus != workspaceFocus else { return }
        productionImagePresentation = nil
        focusedImageThumbnail = nil
        requestedImageThumbnailFocus = nil
        if workspaceFocus == .production { showsAgentActivity = false }
        rememberSourcePosition()
        mediaBrowserState(for: workspaceFocus).sourceRanges = sourcePreviewStates
        workspacePresentationStates[workspaceFocus] = WorkspacePresentationState(
            sidebarVisible: mediaPanelVisible,
            inspectorVisible: inspectorPanelVisible,
            focusedPanel: focusedPanel,
            maximizedPanel: maximizedPanel,
            selectedClipIds: selectedClipIds,
            selectedGap: selectedGap,
            selectedTimelineRange: selectedTimelineRange,
            selectedMediaAssetIds: selectedMediaAssetIds,
            selectedFolderIds: selectedFolderIds,
            inspectedObject: inspectedObject,
            activePreviewTabId: activePreviewTabId,
            timelineFrame: currentFrame,
            sourceFrame: sourcePlayheadFrame,
            mediaPanelTab: mediaPanelTab,
            mediaFolderId: mediaPanelCurrentFolderId
        )
        workspaceFocus = focus
        markerPanelPresented = false
        if focus != .edit {
            selectedTimelineMarkerIds.removeAll()
            timelineMarkerPreview = nil
        }
        sourcePreviewStates = mediaBrowserState(for: focus).sourceRanges
        let state = workspacePresentationStates[focus] ?? Self.defaultWorkspacePresentation()
        isRestoringWorkspacePresentation = true
        defer { isRestoringWorkspacePresentation = false }
        mediaPanelVisible = state.sidebarVisible
        inspectorPanelVisible = state.inspectorVisible
        focusedPanel = state.focusedPanel
        maximizedPanel = state.maximizedPanel
        let clipIDs = Set(timeline.tracks.flatMap(\.clips).map(\.id))
        selectedClipIds = state.selectedClipIds.intersection(clipIDs)
        selectedGap = state.selectedGap.flatMap {
            timeline.tracks.indices.contains($0.trackIndex) ? $0 : nil
        }
        selectedTimelineRange = state.selectedTimelineRange
        let assetIDs = Set(mediaAssets.map(\.id))
        selectedMediaAssetIds = state.selectedMediaAssetIds.intersection(assetIDs)
        let folderIDs = Set(folders.map(\.id))
        selectedFolderIds = state.selectedFolderIds.intersection(folderIDs)
        inspectedObject = restorableInspectedObject(state.inspectedObject)
        activePreviewTabId = previewTabs.contains { $0.id == state.activePreviewTabId }
            ? state.activePreviewTabId
            : PreviewTab.timeline.id
        currentFrame = max(0, min(state.timelineFrame, timeline.editingExtentFrames))
        sourcePlayheadFrame = max(0, state.sourceFrame)
        mediaPanelTab = state.mediaPanelTab
        mediaPanelCurrentFolderId = state.mediaFolderId
        videoEngine?.activateTab(activePreviewTab)

        isMarqueeSelecting = false
    }

    private func restorableInspectedObject(_ object: InspectedObject?) -> InspectedObject? {
        guard let object else { return nil }
        switch object {
        case .clip(let id):
            return findClip(id: id) == nil ? nil : object
        case .mediaAsset(let id):
            return mediaAssets.contains { $0.id == id } ? object : nil
        case .projectReference(let id):
            return projectReferenceImage(id) == nil ? nil : object
        default:
            return object
        }
    }

    private static func defaultWorkspacePresentation() -> WorkspacePresentationState {
        WorkspacePresentationState(
            sidebarVisible: UserDefaults.standard.object(forKey: "mediaPanelVisible") as? Bool ?? true,
            inspectorVisible: UserDefaults.standard.object(forKey: "inspectorPanelVisible") as? Bool ?? true,
            focusedPanel: nil,
            maximizedPanel: nil,
            selectedClipIds: [],
            selectedGap: nil,
            selectedTimelineRange: nil,
            selectedMediaAssetIds: [],
            selectedFolderIds: [],
            inspectedObject: nil,
            activePreviewTabId: PreviewTab.timeline.id,
            timelineFrame: 0,
            sourceFrame: 0,
            mediaPanelTab: .assets,
            mediaFolderId: nil
        )
    }

    private static func initialWorkspacePresentations() -> [WorkspaceFocus: WorkspacePresentationState] {
        let initial = defaultWorkspacePresentation()
        return Dictionary(uniqueKeysWithValues: WorkspaceFocus.allCases.map { ($0, initial) })
    }

    /// Preserve the established AI-first landing point while exposing all five workspaces directly.
    func applyDefaultWorkspaceFocus() {
        setWorkspaceFocus(.production)
    }

    // MARK: - Pipeline health (window chrome + panels)

    /// Latest engine project-state snapshot (phases + budget). Owned by the view model — the single
    /// source the title-bar capsule reads — so chrome and panels can't drift apart.
    private(set) var projectState: ProjectStateData?
    @ObservationIgnored private var projectStateLoadToken = 0

    /// The state read that produced `engineStateRevision`; panels that reload on that revision reuse it.
    struct RevisionProjectState {
        let revision: Int
        let root: URL
        let declaration: ProjectPackGate.MutationDeclaration
        let result: Result<ProjectStateData?, CockpitError>
    }
    @ObservationIgnored private(set) var revisionProjectState: RevisionProjectState?

    @discardableResult
    func refreshProjectState() async -> (token: Int, declaration: ProjectPackGate.MutationDeclaration,
                                         result: Result<ProjectStateData?, CockpitError>)? {
        guard let dir = workingRoot else {
            projectState = nil
            return nil
        }
        projectStateLoadToken += 1
        let token = projectStateLoadToken
        let declaration = ProjectPackGate.MutationDeclaration(packName: declaredPluginName,
            binding: declaredPluginBinding, productionContract: declaredProductionContract)
        let result = await CockpitDataService.projectState(projectDir: dir, declaration: declaration)
        guard token == projectStateLoadToken, workingRoot == dir else { return nil }
        let previousPhase = projectState?.nextPhaseName
        projectState = (try? result.get()) ?? nil
        if let nextPhase = projectState?.nextPhaseName, nextPhase != previousPhase,
           productionSelectedPhase == nil || productionSelectedPhase == previousPhase {
            selectProductionPhase(nextPhase)
        }
        return (token, declaration, result)
    }

    /// Best-effort snapshots of the Bible and shotlist for object inspection and name-resolved
    /// breadcrumbs. Nil when absent or unreadable — the cockpit panels keep their own richer load
    /// pipelines (loading/error/retry); these feed the read model only.
    private(set) var bible: BibleData?
    private(set) var shotlist: ShotlistData?
    private(set) var ledger: LedgerData?
    private(set) var brief: BriefData?
    /// True when a brief exists on disk but cannot be read (e.g. a legacy schema) — the Story
    /// surface must show "unreadable", never the bootstrap prompt that invites overwriting it.
    private(set) var briefUnreadable = false
    private(set) var uiContract: ContractData?
    /// Bumped after every snapshot refresh; panels with their own load pipelines re-read on change.
    private(set) var engineStateRevision = 0
    @ObservationIgnored private var engineArtifactsLoadToken = 0
    @ObservationIgnored private var engineRefreshRequested: UInt64 = 0
    @ObservationIgnored private var engineRefreshCompleted: UInt64 = 0
    @ObservationIgnored private var engineRefreshTask: Task<Void, Never>?

    func resetWorkflowForSessionReload() {
        pipelineAgentHarness.reset()
        workflowHandoffPending = false
    }

    /// Refresh every engine-read snapshot (pipeline state, Bible, shotlist) in one pass.
    func refreshEngineState() async {
        guard ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] == nil else { return }
        let diagnosticID = HangDiagnosticRecorder.shared.record(.pipelineRefresh)
        defer {
            HangDiagnosticRecorder.shared.record(.pipelineRefresh, correlation: diagnosticID, end: true)
            agentService.captureDiagnosticTranscript()
        }
        engineRefreshRequested &+= 1
        let request = engineRefreshRequested
        if engineRefreshTask == nil {
            engineRefreshTask = Task { @MainActor [weak self] in
                await self?.drainEngineStateRefreshes()
            }
        }
        while engineRefreshCompleted < request, let task = engineRefreshTask {
            await task.value
        }
    }

    private func drainEngineStateRefreshes() async {
        while engineRefreshCompleted < engineRefreshRequested {
            let request = engineRefreshRequested
            await performEngineStateRefresh()
            engineRefreshCompleted = request
        }
        engineRefreshTask = nil
    }

    var diagnosticProjectContext: HangDiagnosticTranscript.ProjectContext {
        var manifest = mediaManifest
        for index in manifest.entries.indices {
            manifest.entries[index].cachedRemoteURL = nil
            manifest.entries[index].cachedRemoteURLExpiresAt = nil
            manifest.entries[index].generationInput = nil
            if case .external = manifest.entries[index].source {
                manifest.entries[index].source = .project(relativePath: "unavailable/\(manifest.entries[index].id)")
            }
        }
        return .init(timeline: timeline, manifest: manifest, pipeline: projectState,
                     binding: declaredPluginBinding, revision: engineStateRevision,
                     workspaceFocus: workspaceFocus.rawValue, cockpitTab: cockpitTab.rawValue)
    }

    func restoreDiagnosticProject(_ snapshot: HangDiagnosticTranscript.ProjectContext) {
        guard ProcessInfo.processInfo.environment["NGV_DIAGNOSTIC_REPLAY"] != nil else { return }
        timeline = snapshot.timeline
        mediaManifest = snapshot.manifest
        projectState = snapshot.pipeline
        activePluginName = snapshot.binding?.id
        declaredPluginName = snapshot.binding?.id
        declaredPluginBinding = snapshot.binding
        engineStateRevision = snapshot.revision
        hasProductionPipeline = snapshot.pipeline != nil
        setWorkspaceFocus(WorkspaceFocus(persistedValue: snapshot.workspaceFocus))
        if let rawValue = snapshot.cockpitTab,
           let tab = CockpitTab(rawValue: rawValue == "Story" ? "Project Brief" : rawValue) {
            cockpitTab = tab
        }
    }

    private func performEngineStateRefresh() async {
        // Re-probe the durable pipeline marker FIRST — a just-finished scaffold now exists on disk, so
        // the format lock stays closed the instant `productionStarting` clears below (no reopen gap).
        refreshProductionPipelineMarker()
        // Release the CTA lock once the scaffolded state is visible.
        if hasProductionPipeline { productionStarting = false }
        guard let dir = workingRoot else {
            newerWorkingCopy = nil
            bible = nil
            shotlist = nil
            ledger = nil
            brief = nil
            briefUnreadable = false
            uiContract = nil
            revisionProjectState = nil
            engineStateRevision += 1
            await refreshProjectState()
            return
        }
        engineArtifactsLoadToken += 1
        let token = engineArtifactsLoadToken
        async let bibleResult = CockpitDataService.bible(projectDir: dir)
        async let shotlistResult = CockpitDataService.shotlist(projectDir: dir)
        async let ledgerResult = CockpitDataService.ledger(projectDir: dir)
        async let briefResult = CockpitDataService.brief(projectDir: dir)
        let declaration = ProjectPackGate.MutationDeclaration(packName: declaredPluginName,
            binding: declaredPluginBinding, productionContract: declaredProductionContract)
        async let contractResult = CockpitDataService.contract(projectDir: dir, declaration: declaration)
        async let newerFiles = Task.detached(priority: .userInitiated) { ProjectWorkingCopy.holdsNewerFiles(dir) }.value
        let (b, s, l, br, ct) = await (bibleResult, shotlistResult, ledgerResult, briefResult, contractResult)
        let isNewer = await newerFiles
        // Read last: panels adopt this state with the new revision, so nothing may change unseen while the others load.
        let stateRead = await refreshProjectState()
        guard token == engineArtifactsLoadToken, workingRoot == dir else { return }
        if isNewer, newerWorkingCopy != dir {
            mediaPanelToast = MediaPanelToast(message: ProjectWorkingCopy.PersistError.newerProjectFiles.message)
        }
        newerWorkingCopy = isNewer ? dir : nil
        bible = (try? b.get()) ?? nil
        shotlist = (try? s.get()) ?? nil
        ledger = (try? l.get()) ?? nil
        switch br {
        case .success(let value):
            brief = value
            briefUnreadable = false
        case .failure(let error):
            brief = nil
            // "No pipeline yet" / "no project open" are bootstrap states, not a broken brief —
            // only a real read/decode failure means an EXISTING brief we can't parse.
            briefUnreadable = !(error == .notInitialized || error == .noProject)
        }
        uiContract = (try? ct.get()) ?? nil
        // Shared only while no newer state read started, so it equals the editor's current state.
        if let stateRead, stateRead.token == projectStateLoadToken {
            revisionProjectState = RevisionProjectState(revision: engineStateRevision + 1, root: dir,
                declaration: stateRead.declaration, result: stateRead.result)
        } else { revisionProjectState = nil }
        engineStateRevision += 1
        phaseSpendApproval.reconcile(editor: self)
        let reconciliation = pipelineAgentHarness.reconcile(editor: self)
        if let failure = reconciliation.failure {
            workflowHandoffPending = false
            reportWorkflowPreparationFailure(failure)
            return
        }
        if !reconciliation.isReady, agentService.pendingDialog?.purpose == .workflowIntake {
            workflowHandoffPending = true
        }
        guard reconciliation.isReady else { return }
        if agentService.resumePendingGateFollowUp(
            nextPhasePrompt: reconciliation.agentPrompt
        ) {
            workflowHandoffPending = false
            return
        }
        guard workflowHandoffPending, hasProductionPipeline else { return }
        let kickoff = reconciliation.agentPrompt
            ?? "The production pipeline is initialized. Continue from the next unapproved phase."
        if agentService.send(text: kickoff, mentions: [], hidden: true,
            taskActivity: .init(title: "Continue production", phase: projectState?.nextPhaseName)) {
            workflowHandoffPending = false
        }
    }

    var keyframesPanelVisible: Bool = {
        UserDefaults.standard.object(forKey: "keyframesPanelVisible") as? Bool ?? false
    }() {
        didSet { UserDefaults.standard.set(keyframesPanelVisible, forKey: "keyframesPanelVisible") }
    }

    // MARK: - Media panel navigation routing

    /// The Media panel's second-level tabs. On the view model (like `cockpitTab`) so tab state survives
    /// sidebar switches and other panels can deep-link.
    enum MediaPanelTab: String, CaseIterable {
        case assets = "Assets"
        case captions = "Captions"
        case music = "Music"
    }

    var mediaPanelTab: MediaPanelTab = .assets

    func mediaPanelTab(for workspace: WorkspaceFocus) -> MediaPanelTab {
        workspacePresentationStates[workspace]?.mediaPanelTab ?? .assets
    }

    func setMediaPanelTab(_ tab: MediaPanelTab, for workspace: WorkspaceFocus) {
        guard var state = workspacePresentationStates[workspace] else { return }
        state.mediaPanelTab = tab
        workspacePresentationStates[workspace] = state
        if workspace == workspaceFocus {
            mediaPanelTab = tab
        }
    }

    func publishMediaPanelFolder(_ folderId: String?, for workspace: WorkspaceFocus) {
        guard var state = workspacePresentationStates[workspace] else { return }
        state.mediaFolderId = folderId
        workspacePresentationStates[workspace] = state
        if workspace == workspaceFocus {
            mediaPanelCurrentFolderId = folderId
        }
    }

    var mediaPanelOrderedItemIds: [String] = []
    var mediaPanelColumnCount: Int = 1
    var mediaPanelScrollTarget: String?
    var mediaPanelRevealAssetId: String?
    var mediaPanelOpenFolderId: String?
    var mediaPanelCurrentFolderId: String?
    var mediaPanelPasteRequestTick: Int = 0
    var mediaPanelToast: MediaPanelToast?
    var generationFailure: GenerationFailureReport?
    /// The media asset whose inspector opens on Details, whatever tab was used last.
    var requestedMediaDetailsID: String?
    var mediaImportProgress: MediaImportProgress?
    @ObservationIgnored var mediaImportTail: Task<MediaImportSummary, Never>?
    @ObservationIgnored var mediaImportCancellation: (() -> Void)?
    @ObservationIgnored var mediaImportSequence: Int = 0
    @ObservationIgnored var mediaImportCancellationGeneration: Int = 0
    @ObservationIgnored var songAttachInProgress = false

    func showMediaPanelMediaTab() {
        setMediaPanelTab(.assets, for: workspaceFocus)
        // Refresh offline status when the user opens the media tab, so missing
        // files show as offline even for assets not on the timeline.
        refreshMissingMediaCache()
    }

    func revealMediaTools() {
        if workspaceFocus != .media && workspaceFocus != .edit {
            setWorkspaceFocus(.media)
        }
        theaterActive = false
        mediaPanelVisible = true
        maximizedPanel = nil
        focusedPanel = .media
        showMediaPanelMediaTab()
    }

    init(agentService: AgentService = AgentService()) {
        self.agentService = agentService
        mediaResolver = MediaResolver(
            manifest: { [weak self] in self?.mediaManifest ?? MediaManifest() },
            projectURL: { [weak self] in self?.workingCopyHome },
            productionDeclaration: { [weak self] in
                guard let self else { return nil }
                return .init(packName: self.declaredPluginName, binding: self.declaredPluginBinding,
                    productionContract: self.declaredProductionContract)
            }
        )
        agentService.editor = self
        agentService.onBackendReady = { [weak self] in self?.retryPendingWorkflowHandoff() }
        searchIndex.assetsProvider = { [weak self] in self?.mediaAssets ?? [] }

        // Files and engine state can change outside the app only while it is inactive; in-app panels and sheets are not external changes.
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshMissingMediaCache()
                Task { await self.refreshEngineState() }
            }
        }
    }

    @ObservationIgnored private nonisolated(unsafe) var didBecomeActiveObserver: NSObjectProtocol?

    deinit {
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        }
    }

    // MARK: - Document bridge

    weak var undoManager: UndoManager?
    var isDocumentEdited: Bool = false

    func telemetrySnapshot() -> [String: Any] {
        var mediaCounts: [String: Int] = [:]
        for asset in mediaAssets {
            mediaCounts[asset.type.rawValue, default: 0] += 1
        }
        let clipCount = timeline.tracks.reduce(0) { $0 + $1.clips.count }
        return [
            "projectId": projectId ?? "unknown",
            "tracks": timeline.tracks.count,
            "clips": clipCount,
            "totalFrames": timeline.totalFrames,
            "fps": timeline.fps,
            "media": mediaAssets.count,
            "mediaByType": mediaCounts,
            "offlineMedia": offlineMediaRefs.count,
            "unprocessableMedia": unprocessableMediaRefs.count,
            "generationLogEntries": generationLog.entries.count,
            "agentSessions": agentService.sessions.count
        ]
    }

    func updateTelemetryContext() {
        Telemetry.setExtra(value: telemetrySnapshot(), key: "project")
    }

    /// Preview playback bridge.
    var videoEngine: VideoEngine?

    @ObservationIgnored
    let playheadState = PreviewPlayheadState()

    // MARK: - Project settings

    /// Set when an imported clip's settings differ from the timeline's — drives the dialog.
    var pendingSettingsMismatch: SettingsMismatch?
    /// Deferred clip-addition, executed after the user resolves the mismatch.
    var pendingSettingsContinuation: (@MainActor () -> Void)?

    // MARK: - Playback

    /// Space while the Production center has focus plays what that surface shows (the Animatic or the
    /// analyzed track) instead of the film. Returns false when no such surface is on screen.
    func toggleProductionArtifactPlayback() -> Bool {
        guard workspaceFocus == .production, focusedPanel == .project else { return false }
        if let animatic = storyboardAnimaticPlayback {
            if animatic.isPlaying { animatic.pause() } else { Task { await animatic.play() } }
            return true
        }
        if let analysisListening {
            // The analysis owns Space while it is shown, also when its track cannot play.
            if analysisListening.canPlay { analysisListening.toggle(editor: self) }
            return true
        }
        return false
    }

    func togglePlayback() {
        guard activePreviewTab.clipType != .document, activePreviewTab.clipType != .image else { return }
        if let videoEngine {
            videoEngine.togglePlayback()
        } else {
            isPlaying.toggle()
        }
    }

    func play() {
        if let videoEngine {
            videoEngine.play()
        } else {
            isPlaying = true
        }
    }

    func pause() {
        if let videoEngine {
            videoEngine.pause()
        } else {
            isPlaying = false
        }
    }

    func resumePlayback() {
        if let videoEngine {
            videoEngine.resumePlayback()
        } else {
            isPlaying = true
        }
    }

    func seekToFrame(_ frame: Int, mode: PreviewSeekMode = .exact) {
        let clamped = min(max(0, frame), max(0, timeline.editingExtentFrames))
        if mode == .interactiveScrub {
            playheadState.timelineFrame = clamped
        } else {
            currentFrame = clamped
        }
        videoEngine?.seek(to: clamped, mode: mode)
    }

    // MARK: - Source playback (for preview tabs)

    func seekSourceToFrame(_ frame: Int, mode: PreviewSeekMode = .exact) {
        let clamped = min(max(0, frame), max(0, activePreviewDurationFrames))
        if mode == .interactiveScrub {
            playheadState.sourceFrame = clamped
        } else {
            sourcePlayheadFrame = clamped
        }
        videoEngine?.seek(to: clamped, mode: mode)
    }

    func toggleSourcePlayback() {
        togglePlayback()
    }

    func stepActivePreview(by frames: Int) {
        let position = activePreviewTab == .timeline ? currentFrame : sourcePlayheadFrame
        let destination = position.addingReportingOverflow(frames)
        guard !destination.overflow else { return }
        if activePreviewTab == .timeline {
            seekToFrame(destination.partialValue)
        } else if activePreviewTab.clipType != .document && activePreviewTab.clipType != .image {
            seekSourceToFrame(destination.partialValue)
        }
    }

    func stepForward() { seekToFrame(currentFrame + 1) }
    func stepBackward() { seekToFrame(currentFrame - 1) }

    // MARK: - Shared infrastructure

    /// Per-clip snapshot at drag start, keyed by clip id so multiple clips can be edited in tandem.
    var dragBefore: [String: Clip] = [:]

    /// Whole-timeline snapshot at drag start, for ripple mutations whose per-clip undos can't compose cleanly.
    var preDragTimeline: Timeline?

    /// Debounced commits, keyed "clipId:property".
    var pendingDebouncedCommits: [String: Task<Void, Never>] = [:]

    /// Coalesces rapid rebuild requests so `replaceCurrentItem` doesn't fire per keystroke.
    var pendingRebuildTask: Task<Void, Never>?
    func notifyTimelineChanged() {
        pendingRebuildTask?.cancel()
        pendingRebuildTask = nil
        if isPlaying {
            videoEngine?.pause()
        }
        videoEngine?.rebuild()
    }

    /// Coalesce rapid rebuilds. An immediate `notifyTimelineChanged` cancels any pending debounced one.
    func notifyTimelineChangedDebounced(debounce: Duration = .milliseconds(120)) {
        pendingRebuildTask?.cancel()
        pendingRebuildTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            self.pendingRebuildTask = nil
            if self.isPlaying { self.videoEngine?.pause() }
            self.videoEngine?.rebuild()
        }
    }

    /// Places one clip, optionally with linked audio.
    @discardableResult
    func placeClip(
        asset: MediaAsset,
        trackIndex: Int,
        startFrame: Int,
        durationFrames: Int,
        addLinkedAudio: Bool = true,
        linkedAudioTrackIndex: Int? = nil,
        sourceSegment: ClosedRange<Double>? = nil,
        trimStartFrame: Int? = nil,
        trimEndFrame: Int? = nil
    ) -> [String] {
        guard timeline.tracks.indices.contains(trackIndex) else { return [] }
        let targetIsVideo = timeline.tracks[trackIndex].type == .video
        let shouldLink = addLinkedAudio && targetIsVideo && asset.type == .video && asset.hasAudio
        let linkGroupId: String? = shouldLink ? UUID().uuidString : nil
        let trimStart = sourceSegment.map { secondsToFrame(seconds: $0.lowerBound, fps: timeline.fps) } ?? 0
        let totalSourceFrames = secondsToFrame(seconds: asset.duration, fps: timeline.fps)

        // sourceSegment (source seconds) and explicit trim frames are mutually exclusive; callers pass one.
        let applyTrim: (inout Clip) -> Void = { clip in
            if sourceSegment != nil {
                // trimStartFrame/trimEndFrame are amounts trimmed off the head/tail
                // (sourceDurationFrames = consumed + trimStart + trimEnd), so the tail
                // trim is whatever source remains after the head trim and visible span.
                let consumed = Int((Double(durationFrames) * clip.speed).rounded())
                clip.trimStartFrame = trimStart
                clip.trimEndFrame = max(0, totalSourceFrames - trimStart - consumed)
            } else {
                if let t = trimStartFrame { clip.trimStartFrame = t }
                if let t = trimEndFrame { clip.trimEndFrame = t }
            }
        }

        var clip = Clip(mediaRef: asset.id, mediaType: asset.type, sourceClipType: asset.type, startFrame: startFrame, durationFrames: durationFrames, transform: fitTransform(for: asset))
        clip.linkGroupId = linkGroupId
        applyTrim(&clip)
        timeline.tracks[trackIndex].clips.append(clip)
        sortClips(trackIndex: trackIndex)
        var ids = [clip.id]

        if let gid = linkGroupId {
            let audioTrackIdx = linkedAudioTrackIndex.flatMap { timeline.tracks.indices.contains($0) ? $0 : nil }
                ?? resolveOrCreateAudioTrack(startFrame: startFrame, duration: durationFrames)
            guard timeline.tracks.indices.contains(audioTrackIdx) else { return ids }
            var audioClip = Clip(mediaRef: asset.id, mediaType: .audio, sourceClipType: asset.type, startFrame: startFrame, durationFrames: durationFrames)
            audioClip.linkGroupId = gid
            applyTrim(&audioClip)
            timeline.tracks[audioTrackIdx].clips.append(audioClip)
            sortClips(trackIndex: audioTrackIdx)
            ids.append(audioClip.id)
        }
        return ids
    }

    /// Creates clips sequentially; callers clear the target range first.
    @discardableResult
    func createClips(
        from assets: [MediaAsset],
        trackIndex: Int,
        startFrame: Int,
        addLinkedAudio: Bool = true,
        linkedAudioTrackIndex: Int? = nil,
        segments: [String: ClosedRange<Double>] = [:],
        sourceFrameRanges: [String: Range<Int>] = [:]
    ) -> [String] {
        var cursor = startFrame
        var clipIds: [String] = []
        for asset in assets {
            let range = sourceFrameRanges[asset.id]
            let segment = range == nil ? segments[asset.id] : nil
            let durationFrames = range?.count ?? clipDurationFrames(for: asset, segment: segment)
            clipIds.append(contentsOf: placeClip(
                asset: asset,
                trackIndex: trackIndex,
                startFrame: cursor,
                durationFrames: durationFrames,
                addLinkedAudio: addLinkedAudio,
                linkedAudioTrackIndex: linkedAudioTrackIndex,
                sourceSegment: segment,
                trimStartFrame: range?.lowerBound,
                trimEndFrame: range.map { max(0, secondsToFrame(seconds: asset.duration, fps: timeline.fps) - $0.upperBound) }
            ))
            cursor += durationFrames
        }
        return clipIds
    }

    func clipDurationFrames(for asset: MediaAsset, segment: ClosedRange<Double>?) -> Int {
        if let segment {
            let start = secondsToFrame(seconds: segment.lowerBound, fps: timeline.fps)
            let end = secondsToFrame(seconds: segment.upperBound, fps: timeline.fps)
            return max(1, end - start)
        }
        return max(1, secondsToFrame(seconds: asset.duration, fps: timeline.fps))
    }

    func findClip(id: String) -> ClipLocation? {
        for ti in timeline.tracks.indices {
            if let ci = timeline.tracks[ti].clips.firstIndex(where: { $0.id == id }) {
                return ClipLocation(trackIndex: ti, clipIndex: ci)
            }
        }
        return nil
    }

    func clipFor(id: String) -> Clip? {
        guard let loc = findClip(id: id) else { return nil }
        return timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
    }

    func sortClips(trackIndex: Int) {
        timeline.tracks[trackIndex].clips.sort { $0.startFrame < $1.startFrame }
    }

    func fitTransform(for asset: MediaAsset) -> Transform {
        fitTransform(for: asset, canvasWidth: timeline.width, canvasHeight: timeline.height)
    }

    func fitTransform(for asset: MediaAsset, canvasWidth: Int, canvasHeight: Int) -> Transform {
        guard let sw = asset.sourceWidth, let sh = asset.sourceHeight,
              sw > 0, sh > 0, canvasWidth > 0, canvasHeight > 0 else {
            return Transform()
        }
        let canvasAspect = Double(canvasWidth) / Double(canvasHeight)
        let sourceAspect = Double(sw) / Double(sh)
        if abs(canvasAspect - sourceAspect) < Defaults.aspectTolerance {
            return Transform()
        }
        if sourceAspect > canvasAspect {
            return Transform(width: 1.0, height: canvasAspect / sourceAspect)
        }
        return Transform(width: sourceAspect / canvasAspect, height: 1.0)
    }

    /// Source aspect ratio relative to canvas; nil when source dimensions are unknown.
    func mediaCanvasAspect(for clip: Clip) -> Double? {
        guard let asset = mediaAssets.first(where: { $0.id == clip.mediaRef }),
              let sw = asset.sourceWidth, let sh = asset.sourceHeight,
              sw > 0, sh > 0 else { return nil }
        let canvasAspect = Double(timeline.width) / Double(timeline.height)
        return (Double(sw) / Double(sh)) / canvasAspect
    }

    /// Largest centered crop of `target` aspect inside the source.
    func cropFittingAspect(for clip: Clip, targetPixelAspect target: Double) -> Crop {
        guard let asset = mediaAssets.first(where: { $0.id == clip.mediaRef }),
              let sw = asset.sourceWidth, let sh = asset.sourceHeight,
              sw > 0, sh > 0, target > 0 else { return Crop() }
        let sourceAspect = Double(sw) / Double(sh)
        if abs(sourceAspect - target) < 0.0001 { return Crop() }
        if sourceAspect > target {
            let visibleWidthFrac = target / sourceAspect
            let inset = (1 - visibleWidthFrac) / 2
            return Crop(left: inset, top: 0, right: inset, bottom: 0)
        } else {
            let visibleHeightFrac = sourceAspect / target
            let inset = (1 - visibleHeightFrac) / 2
            return Crop(left: 0, top: inset, right: 0, bottom: inset)
        }
    }

    func removeClipInternal(id: String) {
        for i in timeline.tracks.indices {
            timeline.tracks[i].clips.removeAll { $0.id == id }
        }
        pendingReplacements.remove(id)
    }

    var availableCockpitPackSurfaces: [CockpitSurfaceData] = []
    var slipPreview: SlipPreviewState?

    var pendingAudioTrackSelection: AudioTrackSelectionRequest?
    var audioExtractionProgress: AudioExtractionProgress?
    @ObservationIgnored var audioExtractionTask: Task<Void, Never>?
    @ObservationIgnored var audioTrackExtractionClient = AudioTrackExtractionClient.live

    private var workspacePresentationStates = EditorViewModel.initialWorkspacePresentations()
    @ObservationIgnored private var isRestoringWorkspacePresentation = false
    var sourcePreviewStates: [String: SourcePreviewState] = [:]
    var mediaFolderNavigationRequest: MediaFolderNavigationRequest?
    @ObservationIgnored var mediaPickerStates: [MediaPickerPurpose: MediaPickerState] = [:]
    @ObservationIgnored var mediaBrowserStates: [WorkspaceFocus: MediaBrowserState] = [:]

    var effectResourceProblems: [ProjectEffectResources.Problem] = []
    var requestedLUTClipID: String?

    @ObservationIgnored var captionTranscriptionClient = CaptionTranscriptionClient.live
    @ObservationIgnored var confirmReplacingUnreadableModelPreferences: @MainActor () -> Bool = {
        EditorViewModel.confirmReplacingUnreadableModelPreferencesWithAlert()
    }
    var generationPanelServicesOverride: GenerationPanelServices?
    @ObservationIgnored var mediaPanelSelectionAnchor: String?

    @ObservationIgnored private var productionStartupTask: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var productionStartupPreparationBarrier: (@MainActor @Sendable () async throws -> Void)?

    private var nativePlanningDraftRevision: UInt64 = 0
    @ObservationIgnored private var recoveryDiscardTask: (id: UUID, task: Task<Void, Never>)?
    private var workingCopyReloadGeneration: UUID?
    private(set) var recoveryDiscardInProgress = false

    var isProjectEditingPaused: Bool { recoveryDiscardInProgress || needsSavedProjectReload }

    var productionImagePresentation: ProductionImagePresentation?
    var productionInspectorSheetPath: String?

    var generatedImageQuestion: GeneratedImageQuestion?

    var focusedImageThumbnail: UUID?

    var requestedImageThumbnailFocus: UUID?

    var productionDecisionDockOwners: Set<UUID> = []

    var productionDecisionDockVisible: Bool {
        !productionDecisionDockOwners.isEmpty && workspaceFocus == .production && !theaterActive
            && (presentedMaximizedPanel == nil || presentedMaximizedPanel == .project)
    }

    var showNewProjectFormat = false
}
