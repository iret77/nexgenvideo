import SwiftUI

struct GenerationView: View {
    let maxPanelHeight: Double
    let workspace: EditorViewModel.WorkspaceFocus
    private let suppliedServices: GenerationPanelServices?
    private var services: GenerationPanelServices {
        (suppliedServices ?? (WorkspaceUIAcceptance.isRequested ? editor.generationPanelServicesOverride : nil) ?? .live)
            .scoped(to: editor)
    }

    init(maxPanelHeight: Double, workspace: EditorViewModel.WorkspaceFocus, services: GenerationPanelServices? = nil) {
        self.maxPanelHeight = maxPanelHeight; self.workspace = workspace; self.suppliedServices = services
    }

    private func probeID(_ suffix: String) -> String { "generation." + workspace.rawValue + "." + suffix }

    @Environment(EditorViewModel.self) var editor
    @State private var prompt = ""
    @State private var isLoadingSeed = false
    @State private var seedAttemptID: UUID?
    @State private var seedContext: GenerationPanelSeed.Context?
    @State private var seededTarget: ResolvedGenerationTarget?
    @State private var seedError: String?
    @State private var seededImageOptions: GenerationInput?
    @State private var reviewedGeneration: GenerationController.PreparedGeneration?
    @State private var reviewedDraft: [String]?
    @State private var reviewAttemptID: UUID?
    @State private var reviewModelID: String?
    @State private var isPreparingReview = false
    @State private var isSubmittingReview = false

    @State private var selectedType: GenerationType = .video
    @State private var chosenVideoModelID: String?
    @State private var chosenImageModelID: String?
    @State private var chosenAudioModelID: String?
    @State private var selectedDuration: VideoDuration = .seconds(5)
    @State private var selectedAspectRatio = "16:9"
    @State private var selectedResolution = "1080p"
    @State private var selectedQuality = "high"
    @State private var selectedNumImages = 1

    // Audio extras
    @State private var selectedVoice = ""
    @State private var lyrics = ""
    @State private var styleInstructions = ""
    @State private var instrumental = false
    @State private var selectedAudioDuration = 30
    @State private var generateAudio = true
    @State private var showSettingsPopover = false
    @FocusState private var isPromptFocused: Bool

    // Video frame references
    @State private var firstFrame: MediaAsset?
    @State private var lastFrame: MediaAsset?
    @State private var firstFrameTargeted = false
    @State private var lastFrameTargeted = false

    // Image references (image generation + video edit models' single ref slot)
    @State private var imageReferences: [MediaAsset] = []
    @State private var imageRefTargeted = false

    // Video reference-to-video
    @State private var refImages: [MediaAsset] = []
    @State private var refVideos: [MediaAsset] = []
    @State private var refAudios: [MediaAsset] = []
    @State private var refsTargeted = false

    /// See frames/references mode for `framesAndReferencesExclusive` models.
    @State private var framesRefsMode: FramesRefsMode = .firstLast

    // Source video (for video-to-video edit models)
    @State private var sourceVideo: MediaAsset?
    @State private var sourceVideoTargeted = false
    @State private var motionReferenceTargeted = false

    // Source video for video-to-audio models (Sonilo, Mirelo)
    @State private var audioVideoSource: MediaAsset?
    @State private var audioVideoTargeted = false

    @State private var isPopulatingPanel = false
    @State private var seededChanges = GenerationPanelSeedChanges()
    /// Types whose model the user or a seeded edit chose for the current job; the routed model no longer preselects
    /// there until the job is submitted or a new request starts.
    @State private var pickedModelTypes: Set<GenerationType> = []
    /// The panel follows a new input's use case; the next video model change keeps the inputs, which the model accepts.
    @State private var keepsInputsOnModelChange = false
    @State private var editFolderId: String?

    /// Bumped on `.providerKeysChanged` to re-evaluate the usable-model list and default
    /// selection; keychain-backed `hasKey` reads aren't observable on their own.
    @State private var providerKeyRevision = 0

    // Prompt @-autocomplete for reference tags (Seedance/Kling/Grok reference mode)
    @State private var refMentionQuery: String? = nil
    @State private var highlightedMentionIndex: Int = 0

    @State private var dropError: String? = nil
    @State private var dropErrorTask: Task<Void, Never>? = nil

    @AppStorage("generationPromptExtra") private var promptExtra: Double = 0
    @State private var liveExtra: Double?
    @State private var dragStartExtra: Double?
    @State private var measuredPanelHeight: CGFloat = 0
    @State private var measuredPromptHeight: CGFloat = 0
    @State private var measuredViewportHeight: CGFloat = 0
    @State private var measuredContentHeight: CGFloat = 0
    @State private var measuredActionHeight: CGFloat = 0

    private var reviewDraft: [String] {
        var values = [prompt, selectedType.rawValue, selectedModelID, String(describing: selectedDuration), selectedAspectRatio, selectedResolution,
            selectedQuality, String(selectedNumImages), selectedVoice, lyrics, styleInstructions, String(instrumental),
            String(selectedAudioDuration), String(generateAudio), framesRefsMode.rawValue, editFolderId ?? "",
            workspace.rawValue, editor.workspaceFocus.rawValue, editor.workingRoot?.path ?? "",
            editor.mediaPanelCurrentFolderId ?? "", editor.pendingEditReplacementClipId ?? "",
            seededImageOptions?.imageMaskAssetId ?? "", seedAttemptID?.uuidString ?? "",
            editor.pendingPanelSeed?.id.uuidString ?? ""]
        for group in [[firstFrame].compactMap { $0 }, [lastFrame].compactMap { $0 }, imageReferences,
                      refImages, refVideos, refAudios, [sourceVideo].compactMap { $0 }, [audioVideoSource].compactMap { $0 }] {
            values.append("group:\(group.count)")
            for asset in group { values += [asset.id, asset.url.absoluteString, String(asset.duration)] }
        }
        if let trim = editor.pendingEditTrimmedSource {
            values += [trim.sourceURL.absoluteString, String(trim.trimStartFrame), String(trim.trimEndFrame),
                String(trim.sourceFramesConsumed), String(trim.fps)]
        }
        if let placement = editor.pendingEditAudioPlacement {
            values += [String(placement.startFrame), String(placement.spanSeconds), placement.actionName]
        }
        return values
    }

    private var isActiveWorkspace: Bool { workspace == editor.workspaceFocus }

    /// Everything in the panel except the prompt's variable height, with the scrolled content at its full height,
    /// recovered from frame-consistent measurements so it never depends on the value we're trying to clamp.
    private var chromeHeight: CGFloat {
        max(0, measuredPanelHeight - measuredViewportHeight + measuredContentHeight - measuredPromptHeight)
    }

    /// Largest prompt growth that keeps the panel inside its allotted slot without scrolling.
    private var maxPromptExtra: Double {
        guard measuredPanelHeight > 0, maxPanelHeight > 0 else { return 0 }
        let available = maxPanelHeight
            - Double(AppTheme.Spacing.sm * 2)
            - Double(chromeHeight)
            - Double(AppTheme.GenerationPanel.promptMinHeight)
        return max(0, available)
    }

    /// The slot without the panel's outer padding.
    private var panelSlot: CGFloat {
        max(0, CGFloat(maxPanelHeight) - AppTheme.Spacing.xxs - AppTheme.Spacing.sm)
    }

    /// The actions stay below the scrolled content unless a very low column would leave it no usable height.
    private var pinsActions: Bool {
        panelSlot - measuredActionHeight - AppTheme.Spacing.md - AppTheme.Spacing.sm * 2 >= AppTheme.GenerationPanel.contentMinHeight
    }

    private var shownPackage: GenerationPackageV1? {
        reviewedDraft == reviewDraft ? reviewedGeneration?.reviewedPackage : nil
    }

    private var promptHeight: CGFloat {
        let extra = min(max(0, liveExtra ?? promptExtra), maxPromptExtra)
        return AppTheme.GenerationPanel.promptMinHeight + CGFloat(extra)
    }

    enum FramesRefsMode: String, CaseIterable {
        case firstLast = "First/Last"
        case reference = "Reference"
    }

    struct RefTag: Hashable, Identifiable {
        let label: String
        let kindLabel: String
        var id: String { label }
    }

    enum GenerationType: String, CaseIterable {
        case image = "Image"
        case video = "Video"
        case audio = "Audio"
        var icon: String {
            switch self {
            case .image: "photo"
            case .video: "video"
            case .audio: "waveform"
            }
        }
        var accentColor: Color {
            Color(clipType.themeColor)
        }
        var clipType: ClipType {
            switch self {
            case .image: .image
            case .video: .video
            case .audio: .audio
            }
        }
    }

    // MARK: - Computed state

    private var videoModels: [VideoModelConfig] { services.catalog.video }
    private var imageModels: [ImageModelConfig] { services.catalog.image }
    private var audioModels: [AudioModelConfig] { services.catalog.audio }

    // The catalog can reorder while the panel is open, so the choice is kept by ID.
    private var selectedVideoModelIndex: Int {
        get { videoModels.firstIndex { $0.id == chosenVideoModelID } ?? 0 }
        nonmutating set { if videoModels.indices.contains(newValue) { chosenVideoModelID = videoModels[newValue].id } }
    }
    private var selectedImageModelIndex: Int {
        get { imageModels.firstIndex { $0.id == chosenImageModelID } ?? 0 }
        nonmutating set { if imageModels.indices.contains(newValue) { chosenImageModelID = imageModels[newValue].id } }
    }
    private var selectedAudioModelIndex: Int {
        get { audioModels.firstIndex { $0.id == chosenAudioModelID } ?? 0 }
        nonmutating set { if audioModels.indices.contains(newValue) { chosenAudioModelID = audioModels[newValue].id } }
    }

    private var videoModelID: String { videoModels.isEmpty ? "" : videoModel.id }
    private var imageModelID: String { imageModels.isEmpty ? "" : imageModel.id }
    private var audioModelID: String { audioModels.isEmpty ? "" : audioModel.id }
    private var selectedModelID: String {
        switch selectedType {
        case .video: videoModelID
        case .image: imageModelID
        case .audio: audioModelID
        }
    }

    private var videoModel: VideoModelConfig { selectedModel(videoModels, at: selectedVideoModelIndex) }
    private var imageModel: ImageModelConfig { selectedModel(imageModels, at: selectedImageModelIndex) }
    private var audioModel: AudioModelConfig { selectedModel(audioModels, at: selectedAudioModelIndex) }

    private func selectedModel<T>(_ models: [T], at index: Int) -> T {
        let safeIndex = models.indices.contains(index) ? index : models.startIndex
        return models[safeIndex]
    }

    /// A model the user can run right now: not disabled, and some activated provider+transport
    /// (an API key, a configured MCP, or the ElevenLabs fal-hosted fallback) services it —
    /// see GenerationProvider.canRun. NOT `servicing(_).hasKey`: the resolver can pick a keyless
    /// provider (e.g. MCP), which would wrongly hide a model runnable via another binding.
    private func isUsable(_ id: String) -> Bool {
        _ = providerKeyRevision
        return services.canRun(id)
    }

    private var usableVideoModels: [(index: Int, model: VideoModelConfig)] {
        return videoModels.enumerated()
            .filter { isUsable($0.element.id) }
            .map { (index: $0.offset, model: $0.element) }
    }
    private var usableImageModels: [(index: Int, model: ImageModelConfig)] {
        return imageModels.enumerated()
            .filter { isUsable($0.element.id) }
            .map { (index: $0.offset, model: $0.element) }
    }
    private var usableAudioModels: [(index: Int, model: AudioModelConfig)] {
        return audioModels.enumerated()
            .filter { isUsable($0.element.id) }
            .map { (index: $0.offset, model: $0.element) }
    }
    private var usableAudioModelsByCategory: [AudioModelConfig.Category: [(index: Int, model: AudioModelConfig)]] {
        var grouped: [AudioModelConfig.Category: [(index: Int, model: AudioModelConfig)]] = [:]
        grouped.reserveCapacity(AudioModelConfig.Category.allCases.count)
        for item in usableAudioModels {
            grouped[item.model.category, default: []].append(item)
        }
        return grouped
    }

    /// The catalog, a key or a preference changed. A request under review keeps its model while it can run.
    private func refreshModelSelection() {
        guard !isPopulatingPanel else { return }
        if reviewAttemptID != nil, isUsable(selectedModelID) { return }
        normalizeModelSelection()
    }

    private func normalizeModelSelection() {
        switch selectedType {
        case .video:
            let ids = videoModels.map(\.id)
            selectedVideoModelIndex = enabledIndex(routedModelIndex(in: ids) ?? selectedVideoModelIndex, in: ids)
        case .image:
            let ids = imageModels.map(\.id)
            selectedImageModelIndex = enabledIndex(routedModelIndex(in: ids) ?? selectedImageModelIndex, in: ids)
        case .audio:
            let ids = audioModels.map(\.id)
            selectedAudioModelIndex = enabledIndex(routedModelIndex(in: ids) ?? selectedAudioModelIndex, in: ids)
        }
    }

    /// Use cases the request's inputs name, the most specific first. Audio inputs follow the model,
    /// so an audio request keeps the use case of its selected model.
    private var requestTasks: [GenerationTask] {
        switch selectedType {
        case .video:
            [GenerationTaskInference.video(startFrame: firstFrame != nil, endFrame: lastFrame != nil,
                                           references: !allRefs.isEmpty, sourceVideo: sourceVideo != nil,
                                           operation: selectedVideoInputPolicy?.sourceOperation)]
        case .image:
            [GenerationTaskInference.image(mask: seededImageOptions?.imageMaskAssetId != nil,
                                           references: !imageReferences.isEmpty)]
        case .audio:
            selectedAudioTask.map { [$0] } ?? []
        }
    }

    private var selectedAudioTask: GenerationTask? {
        guard !audioModels.isEmpty else { return nil }
        return services.preferences.state.index.listing(audioModel.id)?.tasks.first { $0.medium == .audio }
    }

    /// A model picked for this request that became the project's preference stops overriding the route.
    private func releasePickThatBecamePreferred() {
        guard pickedModelTypes.contains(selectedType) else { return }
        let ids: [String] = switch selectedType {
        case .video: videoModels.map(\.id)
        case .image: imageModels.map(\.id)
        case .audio: audioModels.map(\.id)
        }
        let preferences = services.preferences
        guard ProjectModelRouting.isRoutedPreference(
            currentModelId, for: requestTasks, offered: ids.filter { isUsable($0) },
            preferences: editor.projectModelPreferences, state: preferences.state,
            isEnabled: services.isEnabled
        ) else { return }
        pickedModelTypes.remove(selectedType)
    }

    /// The request's routed model (project preference, else setup default), until a model of this type was picked.
    private func routedModelIndex(in ids: [String]) -> Int? {
        guard !pickedModelTypes.contains(selectedType) else { return nil }
        let preferences = services.preferences
        guard let id = ProjectModelRouting.routedModelID(
            for: requestTasks, offered: ids.filter { isUsable($0) }, preferences: editor.projectModelPreferences,
            state: preferences.state, isEnabled: services.isEnabled
        ) else { return nil }
        return ids.firstIndex(of: id)
    }

    /// The selected model and the use case it serves here, when "Always in This Project" would make it the preference.
    private var projectScopeOffer: (modelID: String, task: GenerationTask)? {
        let preferences = services.preferences
        let id = currentModelId
        guard let tasks = preferences.state.index.listing(id)?.tasks,
              let task = requestTasks.first(where: { tasks.contains($0) }) ?? tasks.first,
              ProjectModelRouting.canPrefer(
                  id, for: task, preferences: editor.projectModelPreferences, state: preferences.state
              ) else { return nil }
        return (id, task)
    }

    private func pickModel(_ type: GenerationType, select: () -> Void) {
        pickedModelTypes.insert(type)
        keepsInputsOnModelChange = false
        select()
    }

    /// An input changed the request's use case: switch to its routed model unless a model was picked for this job.
    /// The inputs stay, so the routed model must accept all of them.
    private func followRequestTask() {
        guard !isPopulatingPanel, !pickedModelTypes.contains(selectedType) else { return }
        switch selectedType {
        case .video:
            guard let index = routedModelIndex(in: videoModels.map(\.id)), index != selectedVideoModelIndex,
                  acceptsCurrentInputs(videoModels[index]) else { return }
            keepsInputsOnModelChange = true
            selectedVideoModelIndex = index
        case .image:
            guard let index = routedModelIndex(in: imageModels.map(\.id)), index != selectedImageModelIndex,
                  imageReferences.isEmpty || (imageModels[index].supportsImageReference
                    && imageReferences.count <= imageModels[index].maxReferenceImages) else { return }
            selectedImageModelIndex = index
        case .audio:
            return
        }
    }

    /// Whether the video model takes every input of the current request under the reference tags the prompt uses.
    private func acceptsCurrentInputs(_ model: VideoModelConfig) -> Bool {
        guard let capabilities = videoTarget(for: model).binding?.resolvedVideoCapabilities,
              capabilities.inputPolicy.requiresSourceVideo == (sourceVideo != nil),
              refImages.isEmpty || model.referenceTagNoun == videoModel.referenceTagNoun else { return false }
        let inputs = capabilities.inputPolicy.requiresSourceVideo
            ? VideoGenerationSubmission.InputAssets(sourceVideo: sourceVideo, imageRefs: imageReferences)
            : VideoGenerationSubmission.InputAssets(
                frames: [firstFrame, lastFrame].compactMap { $0 },
                imageRefs: refImages, videoRefs: refVideos, audioRefs: refAudios
            )
        return inputs.validate(for: model, offeringCapabilities: capabilities) == nil
    }

    /// Preselects a runnable default: keeps the current pick when it's still usable,
    /// else the first usable model, then falls back to any enabled model / a safe clamp.
    private func enabledIndex(_ current: Int, in ids: [String]) -> Int {
        if ids.indices.contains(current), isUsable(ids[current]) { return current }
        if let firstUsable = ids.firstIndex(where: { isUsable($0) }) { return firstUsable }
        if ids.indices.contains(current), services.isEnabled(ids[current]) { return current }
        return ids.firstIndex { services.isEnabled($0) } ?? (ids.indices.contains(current) ? current : 0)
    }

    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespaces) }
    private var isPromptEmpty: Bool { trimmedPrompt.isEmpty }

    private var canSubmit: Bool {
        guard editor.pendingPanelSeed == nil, !isLoadingSeed, seedFailureReason == nil,
              isUsable(currentModelId) else { return false }
        if selectedType == .video && selectedVideoCapabilities == nil { return false }
        if selectedType == .video && selectedVideoInputPolicy?.requiresSourceVideo == true {
            guard sourceVideo != nil else { return false }
            if selectedVideoInputPolicy?.sourceOperation == .extendForward {
                guard let width = sourceVideo?.sourceWidth, let height = sourceVideo?.sourceHeight,
                      width > 0, height > 0 else { return false }
            }
            if selectedVideoCapabilities?.requiresReferenceImage == true,
               imageReferences.isEmpty { return false }
            if selectedVideoCapabilities?.supportsReferences == false,
               isPromptEmpty { return false }
            return true
        }
        if selectedType == .video
            && selectedVideoCapabilities?.framesAndReferencesExclusive == true
            && framesRefsMode == .reference && refImages.isEmpty
            && refVideos.isEmpty && refAudios.isEmpty {
            return false
        }
        if selectedType == .video,
           selectedVideoCapabilities?.requiresReferenceImage == true {
            if selectedVideoCapabilities?.supportsFirstFrame == true,
               firstFrame == nil { return false }
            if selectedVideoCapabilities?.supportsFirstFrame == false,
               refImages.isEmpty { return false }
        }
        if selectedType == .audio {
            if audioModel.inputs.contains(.video) {
                return audioVideoSource != nil
            }
            return trimmedPrompt.count >= audioModel.minPromptLength
        }
        if selectedType == .image,
           imageModel.requiresImageReference,
           imageReferences.isEmpty {
            return false
        }
        return !isPromptEmpty
    }

    private var allRefs: [MediaAsset] { refImages + refVideos + refAudios }
    private var selectedVideoCapabilities: ResolvedVideoOfferingCapabilitiesV1? {
        guard selectedType == .video else { return nil }
        return videoTarget(for: videoModel).binding?.resolvedVideoCapabilities
    }
    private var selectedVideoInputPolicy: ProviderProductionInputPolicyV1? {
        selectedVideoCapabilities?.inputPolicy
    }

    private func videoTarget(for model: VideoModelConfig) -> ResolvedGenerationTarget {
        services.videoTarget(model.id, hasSource: sourceVideo != nil, preferred: seededTarget)
    }
    private var selectedFrameCount: Int {
        return videoInputAssets(for: videoModel).frames.count
    }
    private var framesInImageLimit: Int {
        selectedVideoInputPolicy?.framesCountTowardImageReferenceLimit == true
            ? selectedFrameCount : 0
    }
    private var framesInTotalLimit: Int {
        selectedVideoInputPolicy?.framesCountTowardTotalReferenceLimit == true
            ? selectedFrameCount : 0
    }
    private var totalRefCount: Int { allRefs.count + framesInTotalLimit }

    private var isRefCapReached: Bool {
        guard let capabilities = selectedVideoCapabilities else { return true }
        if let total = capabilities.maxTotalReferences, totalRefCount >= total { return true }
        let imageLimit = capabilities.maxReferenceImages(
            hasVideoReference: !refVideos.isEmpty
        )
        let imgFull = imageLimit == 0 || refImages.count + framesInImageLimit >= imageLimit
        let vidFull = capabilities.maxReferenceVideos == 0
            || refVideos.count >= capabilities.maxReferenceVideos
        let audFull = capabilities.maxReferenceAudios == 0
            || refAudios.count >= capabilities.maxReferenceAudios
        return imgFull && vidFull && audFull
    }

    private var showsRefSections: Bool {
        guard selectedType == .video,
              selectedVideoInputPolicy?.requiresSourceVideo == false,
              selectedVideoCapabilities?.supportsReferences == true else { return false }
        if selectedVideoCapabilities?.framesAndReferencesExclusive == true {
            return framesRefsMode == .reference
        }
        return true
    }

    private var showsFrameStrip: Bool {
        guard selectedType == .video,
              selectedVideoInputPolicy?.requiresSourceVideo == false,
              selectedVideoCapabilities?.supportsFirstFrame == true else { return false }
        if selectedVideoCapabilities?.framesAndReferencesExclusive == true {
            return framesRefsMode == .firstLast
        }
        return true
    }

    private var hasAnySettings: Bool {
        switch selectedType {
        case .video:
            return !(selectedVideoCapabilities?.durationCapabilities.options ?? []).isEmpty
                || !(selectedVideoCapabilities?.aspectRatios ?? []).isEmpty
                || selectedVideoCapabilities?.resolutions != nil
                || videoModel.audioDiscountRate != nil
        case .image: return !imageModel.aspectRatios.isEmpty || imageModel.resolutions != nil || imageModel.qualities != nil || imageModel.maxImages > 1
        case .audio: return audioModel.supportsInstrumental || (!audioModel.inputs.contains(.video) && audioModel.supportsDurationSelection)
        }
    }

    private var currentModelName: String {
        switch selectedType {
        case .video: videoModel.displayName
        case .image: imageModel.displayName
        case .audio: audioModel.displayName
        }
    }

    private var currentModelId: String {
        switch selectedType {
        case .video: videoModel.id
        case .image: imageModel.id
        case .audio: audioModel.id
        }
    }

    private var seededImageSize: (aspectRatio: String, resolution: String)? {
        seededImageOptions.flatMap { GenerationPanelSeed.storedSize($0, model: imageModel) }
    }

    private var currentAspectRatios: [String] {
        switch selectedType {
        case .video: selectedVideoCapabilities?.aspectRatios ?? []
        case .image: GenerationPanelSeed.choices(imageModel.aspectRatios, adding: seededImageSize?.aspectRatio)
        case .audio: []
        }
    }

    private var currentResolutions: [String]? {
        switch selectedType {
        case .video: selectedVideoCapabilities?.resolutions
        case .image: imageModel.resolutions.map { GenerationPanelSeed.choices($0, adding: seededImageSize?.resolution) }
        case .audio: nil
        }
    }

    private var effectiveResolution: String? {
        currentResolutions != nil ? selectedResolution : nil
    }

    private var currentQualities: [String]? {
        selectedType == .image ? imageModel.qualities : nil
    }

    private var audioPromptHint: String {
        audioModel.minPromptLength > 1 ? " (min \(audioModel.minPromptLength) chars)" : ""
    }

    private var supportsAudioToggle: Bool {
        selectedType == .video
            && selectedVideoCapabilities?.supportsNativeAudio == true
    }

    private var effectiveGenerateAudio: Bool {
        guard selectedVideoCapabilities?.supportsNativeAudio == true else { return false }
        return supportsAudioToggle ? generateAudio : true
    }

    private var promptPlaceholder: String {
        switch selectedType {
        case .image: "Describe the image"
        case .video: "Describe the video"
        case .audio:
            switch audioModel.category {
            case .tts: "Text to speak\(audioPromptHint)"
            case .music: "Describe the music style or mood\(audioPromptHint)"
            case .sfx: "Describe the sound\(audioPromptHint)"
            }
        }
    }

    private var effectiveVideoSeconds: Int {
        guard selectedVideoInputPolicy?.preservesSourceComposition == true else {
            return selectedDuration.seconds
                ?? selectedVideoCapabilities?.durationCapabilities.maximumSeconds ?? 0
        }
        if let trim = editor.pendingEditTrimmedSource,
           let sv = sourceVideo,
           trim.sourceURL == sv.url, trim.hasTrim {
            return max(1, Int(trim.durationSeconds.rounded()))
        }
        return max(0, Int((sourceVideo?.duration ?? 0).rounded()))
    }

    private var effectiveVideoAspectRatio: String {
        guard let capabilities = selectedVideoCapabilities, capabilities.inputPolicy.requiresSourceVideo,
              capabilities.inputPolicy.sourceOperation == .extendForward || capabilities.aspectRatios.isEmpty,
              let width = sourceVideo?.sourceWidth, let height = sourceVideo?.sourceHeight,
              width > 0, height > 0 else { return selectedAspectRatio }
        var divisor = width, remainder = height
        while remainder != 0 { (divisor, remainder) = (remainder, divisor % remainder) }
        return "\(width / divisor):\(height / divisor)"
    }

    private var effectiveAudioVideoSpanSeconds: Double {
        guard let source = audioVideoSource else { return 0 }
        if let trim = audioVideoTrimmedSource(for: source), trim.hasTrim {
            return trim.durationSeconds
        }
        return source.duration
    }

    private var effectiveAudioVideoSeconds: Int {
        max(1, Int(effectiveAudioVideoSpanSeconds.rounded()))
    }

    private func audioVideoTrimmedSource(for source: MediaAsset) -> TrimmedSource? {
        guard let trim = editor.pendingEditTrimmedSource, trim.sourceURL == source.url else { return nil }
        return trim
    }

    private var settingsSummary: String {
        var parts: [String] = []
        if selectedType == .audio {
            if audioModel.inputs.contains(.video) { parts.append("\(effectiveAudioVideoSeconds)s source") }
            else if audioModel.supportsDurationSelection { parts.append("\(selectedAudioDuration)s") }
            if audioModel.supportsInstrumental && instrumental { parts.append("Instrumental") }
            return parts.isEmpty ? "Settings" : parts.joined(separator: " \u{00B7} ")
        }
        if currentResolutions != nil { parts.append(resolutionLabel(selectedResolution)) }
        if currentQualities != nil { parts.append(selectedQuality) }
        if selectedType == .video {
            parts.append(selectedVideoInputPolicy?.preservesSourceComposition == true
                ? "\(effectiveVideoSeconds)s source" : selectedDuration.displayLabel)
        }
        if !selectedAspectRatio.isEmpty, !currentAspectRatios.isEmpty {
            parts.append(selectedAspectRatio)
        }
        if selectedType == .image, imageModel.maxImages > 1, selectedNumImages > 1 {
            parts.append("×\(selectedNumImages)")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func resolutionLabel(_ id: String) -> String {
        selectedType == .image ? ImageModelConfig.resolutionDisplayLabel(id) : id
    }

    // MARK: - Body

    private var refGridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: AppTheme.GenerationPanel.referenceTileWidth), spacing: AppTheme.Spacing.xs)]
    }

    private func modelCount(for type: GenerationType) -> Int {
        switch type {
        case .video: videoModels.count
        case .image: imageModels.count
        case .audio: audioModels.count
        }
    }

    /// Modalities that have at least one model. Drives the visible type tabs.
    private var availableTypes: [GenerationType] {
        GenerationType.allCases.filter { modelCount(for: $0) > 0 }
    }

    var body: some View {
        Group {
            if !services.catalog.isLoaded {
                catalogLoadingView
            } else if availableTypes.isEmpty {
                emptyCatalogView
            } else if availableTypes.contains(selectedType) {
                bodyContent
            } else {
                // selectedType transiently empty; normalizeSelectedType fixes it next frame.
                catalogLoadingView
            }
        }
        .onAppear { normalizeSelectedType() }
        .onChange(of: availableTypes) { _, _ in normalizeSelectedType() }
        .onChange(of: reviewDraft) { _, _ in discardOutdatedReview() }
        .onDisappear { reviewAttemptID = nil; reviewedGeneration = nil; reviewedDraft = nil; seedAttemptID = nil; isLoadingSeed = false }
        .onChange(of: editor.workingRoot) { _, _ in
            reviewAttemptID = nil; reviewedGeneration = nil; reviewedDraft = nil; seedAttemptID = nil
            isLoadingSeed = false; seedError = nil; seedContext = nil; seededImageOptions = nil; seededTarget = nil
            seededChanges = .init()
            if availableTypes.contains(selectedType) { resetSettings(resetAudio: false) }
            if isActiveWorkspace {
                editor.pendingEditReplacementClipId = nil
                editor.pendingEditTrimmedSource = nil
                editor.pendingEditAudioPlacement = nil
            }
            prompt = ""; lyrics = ""; styleInstructions = ""; editFolderId = nil; clearReferences()
        }
    }

    /// selectedType must never point at an empty modality; the model accessors trap on an empty array.
    private func normalizeSelectedType() {
        guard !availableTypes.contains(selectedType) else { return }
        selectedType = availableTypes.first ?? .image
    }

    private var catalogLoadingView: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            ProgressView()
            Text("Loading models…")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: min(AppTheme.GenerationPanel.loadingHeight, panelSlot))
        .background {
            RoundedRectangle(cornerRadius: AppTheme.Radius.lg)
                .fill(AppTheme.Background.raisedColor)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg))
        .shadow(AppTheme.Shadow.sm)
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var emptyCatalogView: some View {
        WorkspaceStateView(
            title: "No models available",
            message: "Connect a provider, or refresh its model list in Providers.",
            systemImage: "square.stack.3d.up.slash",
            fillsSpace: false
        ) {
            Button("Open Providers…", systemImage: "arrow.right") {
                SettingsWindowController.shared.show(tab: .providers)
            }
            .buttonStyle(.capsule(.prominent, size: .regular))
        }
        .frame(minHeight: min(AppTheme.GenerationPanel.loadingHeight, panelSlot))
        .background(AppTheme.Background.raisedColor, in: RoundedRectangle(cornerRadius: AppTheme.Radius.lg))
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var bodyContent: some View {
        ScrollViewReader { proxy in
            GenerationPanelLayout(maxHeight: panelSlot, spacing: AppTheme.Spacing.sm) {
                resizeHandle
                // The content's height follows its width, so no scroller may take width from it.
                ScrollView {
                    panelContent(proxy)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredContentHeight = $0 }
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredViewportHeight = $0 }
                if pinsActions {
                    actionRow
                        .padding(.horizontal, AppTheme.Spacing.sm)
                        .padding(.bottom, AppTheme.Spacing.sm)
                }
            }
        }
        .padding(.top, AppTheme.Spacing.xxs)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredPanelHeight = $0 }
        .reviewAcceptanceProbe(probeID("panel"))
        .background {
            RoundedRectangle(cornerRadius: AppTheme.Radius.lg)
                .fill(AppTheme.Background.raisedColor)
                .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.Radius.lg)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.thin)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.lg))
        .shadow(AppTheme.Shadow.sm)
        .padding(.horizontal, AppTheme.Spacing.sm)
        .padding(.bottom, AppTheme.Spacing.sm)
        .onAppear {
            guard isActiveWorkspace else { return }
            let hadSeed = editor.pendingPanelSeed != nil
            consumePendingPanelSeed()
            // A seeded edit may reuse a now-disabled model; keep its selection.
            if !hadSeed { normalizeModelSelection() }
        }
        .onChange(of: editor.pendingPanelSeed?.id) { _, _ in
            guard isActiveWorkspace else { return }
            consumePendingPanelSeed()
        }
        .onChange(of: editor.workspaceFocus) { _, focus in
            guard focus == workspace else { return }
            let hadSeed = editor.pendingPanelSeed != nil
            consumePendingPanelSeed()
            if !hadSeed { normalizeModelSelection() }
        }
        .onChange(of: services.preferences.revision) { _, _ in refreshModelSelection() }
        .onChange(of: editor.projectModelPreferences) { _, _ in
            guard !isPopulatingPanel else { return }
            releasePickThatBecamePreferred()
            normalizeModelSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .providerKeysChanged)) { _ in
            providerKeyRevision += 1
            refreshModelSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .modelCatalogChanged)) { _ in
            providerKeyRevision += 1
            refreshModelSelection()
        }
        .onChange(of: selectedType) { _, newValue in
            guard !isPopulatingPanel, !seededChanges.consume(.type, value: newValue.rawValue, currentValue: selectedType.rawValue) else { return }
            startNewRequest()
            normalizeModelSelection()
            resetSettings()
            clearReferences()
            if newValue == .audio { resetAudioState() }
            editFolderId = nil
        }
        .onChange(of: requestTasks) { _, _ in followRequestTask() }
        .onChange(of: videoModelID) { _, value in
            let keepsInputs = keepsInputsOnModelChange
            keepsInputsOnModelChange = false
            guard !isPopulatingPanel, !seededChanges.consume(.videoModel, value: value, currentValue: videoModelID) else { return }
            seededTarget = nil
            if selectedType == .video {
                // A switch an input caused keeps the user's audio choice; a model the user picked starts fresh.
                resetSettings(resetAudio: !keepsInputs)
                if keepsInputs {
                    framesRefsMode = allRefs.isEmpty ? .firstLast : .reference
                    return
                }
                if selectedVideoInputPolicy?.requiresSourceVideo != true {
                    sourceVideo = nil
                }
                let hadReferences = !refImages.isEmpty || !refVideos.isEmpty || !refAudios.isEmpty
                framesRefsMode = .firstLast
                resetRefPools()
                if hadReferences { flashDropError("Reference slots were cleared for the changed video model. Assign the inputs for this request before reviewing it.") }
                if selectedVideoCapabilities?.supportsFirstFrame != true { firstFrame = nil }
                if selectedVideoCapabilities?.supportsLastFrame != true { lastFrame = nil }
            }
        }
        .onChange(of: imageModelID) { _, value in
            guard !isPopulatingPanel, !seededChanges.consume(.imageModel, value: value, currentValue: imageModelID) else { return }
            seededTarget = nil
            if selectedType == .image {
                let hadStoredOptions = seededImageOptions != nil
                seededImageOptions = nil
                resetSettings()
                if hadStoredOptions {
                    flashDropError("The changed image model starts a new request without the prior mask and output options.")
                }
                if !imageModel.supportsImageReference, !imageReferences.isEmpty {
                    imageReferences = []
                    flashDropError("The changed model does not accept reference images. The previous references were removed.")
                }
            }
        }
        .onChange(of: selectedAspectRatio) { _, value in
            guard !isPopulatingPanel, !seededChanges.consume(.aspect, value: value, currentValue: selectedAspectRatio), selectedType == .image else { return }
            if let resolution = GenerationPanelSeed.resolution(
                forPicked: selectedAspectRatio, stored: seededImageOptions, model: imageModel
            ) {
                selectedResolution = resolution
            }
        }
        .onChange(of: selectedResolution) { _, newValue in
            guard !isPopulatingPanel, !seededChanges.consume(.resolution, value: newValue, currentValue: selectedResolution), selectedType == .image,
                  imageModel.customSize != nil, newValue == "auto" else { return }
            selectedAspectRatio = "auto"
        }
        .onChange(of: audioModelID) { _, value in
            guard !isPopulatingPanel, !seededChanges.consume(.audioModel, value: value, currentValue: audioModelID) else { return }
            seededTarget = nil
            if selectedType == .audio { resetAudioState() }
        }
    }

    @ViewBuilder
    private var referencesContent: some View {
        if selectedType == .video && selectedVideoInputPolicy?.requiresSourceVideo == true {
            editVideoStrip
        } else if selectedType == .video && selectedVideoInputPolicy != nil {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if showsFrameStrip { videoFrameStrip }
                if showsRefSections { videoReferenceSections }
            }
        } else if selectedType == .image && imageModel.supportsImageReference {
            imageReferenceStrip
        } else if selectedType == .audio && audioModel.inputs.contains(.video) {
            audioVideoStrip
        }
    }

    private var audioVideoStrip: some View {
        frameSlot(
            label: "Source Video",
            asset: audioVideoSource,
            isTargeted: $audioVideoTargeted,
            accepting: [.video],
            iconName: "video.badge.plus",
            onDrop: { audioVideoSource = $0 },
            onClear: { audioVideoSource = nil }
        )
    }

    private enum PanelAnchor: Hashable { case seedError, error, review }

    private func panelContent(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            // Type tabs (left) · credits · activity · close (right)
            HStack(spacing: AppTheme.Spacing.sm) {
                typeTabs
                Spacer()
                ProjectActivityButton()
                Button {
                    if editor.pendingPanelSeed == nil {
                        editor.pendingEditReplacementClipId = nil
                        editor.pendingEditTrimmedSource = nil
                        editor.pendingEditAudioPlacement = nil
                        editFolderId = nil
                    }
                    editor.showGenerationPanel = false
                } label: {
                    Image(systemName: "xmark")
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                        .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
                        .hoverHighlight()
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, AppTheme.Spacing.sm)

            if showsFramesRefsPicker {
                framesRefsModePicker
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppTheme.Spacing.sm)
            }

            VStack(spacing: AppTheme.Spacing.xs) {
                referencesContent
                    .layoutPriority(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if isLoadingSeed { Text("Restoring generation inputs…").foregroundStyle(AppTheme.Text.secondaryColor) }
                if let seedError = seedFailureReason {
                    Text(seedError).foregroundStyle(AppTheme.Status.warningColor)
                        .reviewAcceptanceProbe(probeID("seed-error"), text: seedError)
                        .id(PanelAnchor.seedError)
                        .onAppear { proxy.scrollTo(PanelAnchor.seedError) }
                    if let seed = editor.pendingPanelSeed, seed.context.matches(editor: editor) {
                        Button("Retry restoring edit inputs") { consumePendingPanelSeed() }
                            .buttonStyle(InlineActionButtonStyle())
                            .disabled(!isActiveWorkspace || isLoadingSeed)
                            .reviewAcceptanceProbe(probeID("retry-seed"), state: isActiveWorkspace && !isLoadingSeed)
                    }
                    Button("Start a new request") {
                        startNewRequest()
                        prompt = ""; clearReferences()
                        normalizeModelSelection()
                    }.buttonStyle(InlineActionButtonStyle())
                        .reviewAcceptanceProbe(probeID("new-request"))
                }
                if !isUsable(currentModelId) {
                    Text("Choose an enabled model with an available provider.")
                        .foregroundStyle(AppTheme.Status.warningColor)
                        .reviewAcceptanceProbe(probeID("unavailable-model"))
                }
                if let dropError {
                    Text(dropError)
                        .reviewAcceptanceProbe(probeID("error"), text: dropError)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Status.warningColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                        .id(PanelAnchor.error)
                        .onAppear { proxy.scrollTo(PanelAnchor.error) }
                }

                VStack(spacing: AppTheme.Spacing.none) {
                    promptArea
                    if selectedType == .audio && audioModel.supportsLyrics {
                        inputDivider
                        secondaryField(
                            placeholder: "Lyrics (optional). [Verse] and [Chorus] tags supported.",
                            text: $lyrics,
                            minHeight: AppTheme.ComponentSize.generationPromptMinHeight,
                            maxHeight: AppTheme.ComponentSize.generationPromptMaxHeight
                        )
                        .reviewAcceptanceProbe(probeID("lyrics"), text: lyrics)
                    }
                    if selectedType == .audio && audioModel.supportsStyleInstructions {
                        inputDivider
                        secondaryField(
                            placeholder: "Style instructions (optional). e.g., warm and slow, British accent.",
                            text: $styleInstructions,
                            minHeight: AppTheme.ComponentSize.generationNegativePromptMinHeight,
                            maxHeight: AppTheme.ComponentSize.generationNegativePromptMaxHeight
                        )
                        .reviewAcceptanceProbe(probeID("style"), text: styleInstructions)
                    }
                    if let package = shownPackage {
                        inputDivider
                        modelRow(submits: false)
                        inputDivider
                        GenerationPackageReviewView(package: package, probePrefix: probeID("package"))
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .padding(AppTheme.Spacing.md)
                            .id(PanelAnchor.review)
                            .onAppear { proxy.scrollTo(PanelAnchor.review, anchor: .top) }
                    }
                }
                .background {
                    let r = AppTheme.Radius.concentric(outer: AppTheme.Radius.lg, padding: AppTheme.Spacing.sm)
                    RoundedRectangle(cornerRadius: r)
                        .fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.subtle))
                }
                .overlay {
                    let r = AppTheme.Radius.concentric(outer: AppTheme.Radius.lg, padding: AppTheme.Spacing.sm)
                    RoundedRectangle(cornerRadius: r)
                        .strokeBorder(
                            isPromptFocused ? AppTheme.Accent.primary.opacity(AppTheme.Opacity.strong) : AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.faint),
                            lineWidth: AppTheme.BorderWidth.thin
                        )
                }
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.concentric(outer: AppTheme.Radius.lg, padding: AppTheme.Spacing.sm)))
                if !pinsActions { actionRow }
            }
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.bottom, AppTheme.Spacing.sm)
        }
    }

    // MARK: - Resize handle

    private var resizeHandle: some View {
        Capsule()
            .fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.soft))
            .frame(width: AppTheme.IconSize.mdLg, height: AppTheme.BorderWidth.thick)
            .frame(maxWidth: .infinity, minHeight: AppTheme.Spacing.md)
            .contentShape(Rectangle())
            .pointerStyle(.rowResize)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartExtra ?? Double(liveExtra ?? promptExtra)
                        dragStartExtra = start
                        let raw = start - Double(value.translation.height)
                        liveExtra = min(max(0, raw), maxPromptExtra)
                    }
                    .onEnded { _ in
                        if let live = liveExtra { promptExtra = live }
                        liveExtra = nil
                        dragStartExtra = nil
                    }
            )
    }

    // MARK: - Prompt area (inside input box)

    private var promptArea: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $prompt)
                .accessibilityLabel("Prompt")
                .interfaceFont(size: AppTheme.Typography.ui)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.automatic)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.top, AppTheme.Spacing.sm)
                .padding(.bottom, AppTheme.Spacing.xs)
                .focused($isPromptFocused)
                .reviewAcceptanceProbe(probeID("intent"), text: prompt)
                .onChange(of: prompt) { _, new in updateRefMentionQuery(from: new) }
                .onKeyPress(phases: [.down, .repeat]) { press in handleMentionKey(press) }
                .popover(isPresented: Binding(
                    get: { showMentionPicker },
                    set: { if !$0 { refMentionQuery = nil } }
                ), attachmentAnchor: .point(.topLeading), arrowEdge: .top) {
                    refMentionPopover
                }

            if prompt.isEmpty {
                Text(promptPlaceholder)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.top, AppTheme.Spacing.md)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: promptHeight)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredPromptHeight = $0 }
    }

    private var refMentionPopover: some View {
        let tags = matchedRefTags
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            if tags.isEmpty {
                Text("No matches")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .padding(AppTheme.Spacing.md)
            } else {
                ForEach(Array(tags.enumerated()), id: \.element.id) { index, tag in
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("@\(tag.label)")
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                            .foregroundStyle(AppTheme.Text.primaryColor)
                        Text(tag.kindLabel)
                            .interfaceFont(size: AppTheme.Typography.metadata)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, AppTheme.Spacing.sm)
                    .padding(.vertical, AppTheme.Spacing.xs)
                    .frame(minWidth: AppTheme.ComponentSize.generationMentionMinWidth, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                            .fill(index == highlightedMentionIndex ? AppTheme.Accent.primary.opacity(AppTheme.Opacity.moderate) : AppTheme.Background.clearColor)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { pickRefTag(tag) }
                    .onHover { hovering in if hovering { highlightedMentionIndex = index } }
                }
            }
        }
        .padding(AppTheme.Spacing.xs)
        .frame(minWidth: AppTheme.ComponentSize.generationMentionPopoverMinWidth)
        .glassEffect(.clear, in: .rect(cornerRadius: AppTheme.Radius.md))
    }

    private func updateRefMentionQuery(from text: String) {
        let newQuery: String? = {
            guard !availableRefTags.isEmpty else { return nil }
            guard let lastAt = text.lastIndex(of: "@") else { return nil }
            let after = text[text.index(after: lastAt)...]
            if after.contains(where: { $0.isWhitespace || $0.isNewline }) { return nil }
            if lastAt > text.startIndex {
                let prev = text[text.index(before: lastAt)]
                if !prev.isWhitespace && !prev.isNewline { return nil }
            }
            return String(after)
        }()
        guard newQuery != refMentionQuery else { return }
        refMentionQuery = newQuery
        highlightedMentionIndex = 0
    }

    private func handleMentionKey(_ press: KeyPress) -> KeyPress.Result {
        guard showMentionPicker else { return .ignored }
        let tags = matchedRefTags
        switch press.key {
        case .upArrow:
            guard !tags.isEmpty else { return .handled }
            highlightedMentionIndex = max(0, highlightedMentionIndex - 1)
            return .handled
        case .downArrow:
            guard !tags.isEmpty else { return .handled }
            highlightedMentionIndex = min(tags.count - 1, highlightedMentionIndex + 1)
            return .handled
        case .return:
            if tags.indices.contains(highlightedMentionIndex) {
                pickRefTag(tags[highlightedMentionIndex])
                return .handled
            }
            return .ignored
        case .escape:
            refMentionQuery = nil
            return .handled
        default:
            return .ignored
        }
    }

    private func pickRefTag(_ tag: RefTag) {
        if let lastAt = prompt.lastIndex(of: "@") {
            let prefix = prompt[..<lastAt]
            prompt = String(prefix) + "@\(tag.label) "
        } else {
            prompt += "@\(tag.label) "
        }
        refMentionQuery = nil
        highlightedMentionIndex = 0
    }

    // MARK: - Secondary fields (lyrics / style instructions)

    private var inputDivider: some View {
        Rectangle().fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.hint)).frame(height: AppTheme.BorderWidth.hairline)
    }

    private func secondaryField(
        placeholder: String,
        text: Binding<String>,
        minHeight: CGFloat,
        maxHeight: CGFloat
    ) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: text)
                .accessibilityLabel(placeholder)
                .interfaceFont(size: AppTheme.Typography.ui)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.automatic)
                .padding(.horizontal, AppTheme.Spacing.sm)
                .padding(.vertical, AppTheme.Spacing.xs)

            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.top, AppTheme.Spacing.sm)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: minHeight, idealHeight: minHeight, maxHeight: maxHeight)
    }

    // MARK: - Actions

    private var actionRow: some View {
        Group {
            if shownPackage != nil {
                WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
                    // Discard takes the place of Review Request, so a second click there never spends.
                    Button(isSubmittingReview ? "Submitting…" : "Approve and Generate") { submitReviewedGeneration() }
                        .reviewAcceptanceProbe(probeID("approve"), state: !isSubmittingReview && !isPreparingReview && canSubmit)
                        .buttonStyle(.capsule(.prominent, size: .regular))
                        .disabled(isSubmittingReview || isPreparingReview || !canSubmit)
                    Button("Discard Review") { reviewAttemptID = nil; reviewedGeneration = nil; reviewedDraft = nil }
                        .reviewAcceptanceProbe(probeID("discard"))
                        .buttonStyle(.capsule(.secondary, size: .regular))
                }
                .padding(.horizontal, AppTheme.Spacing.md)
            } else {
                modelRow(submits: true)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredActionHeight = $0 }
    }

    private func modelRow(submits: Bool) -> some View {
        WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: submits) {
            modelPicker
            if selectedType == .audio, audioModel.voices != nil {
                voicePicker
            }
            if hasAnySettings { settingsButton }

            if workspace == .media {
                Text("New project medium")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            if submits { submitButton }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, submits ? AppTheme.Spacing.none : AppTheme.Spacing.sm)
    }

    private var voicePicker: some View {
        Menu {
            if let voices = audioModel.voices {
                ForEach(voices, id: \.self) { voice in
                    Button(voice) { selectedVoice = voice }
                }
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "person.wave.2")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                Text(selectedVoice.isEmpty ? (audioModel.defaultVoice ?? "Voice") : selectedVoice)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            .padding(.horizontal, AppTheme.Spacing.xs)
            .padding(.vertical, AppTheme.Spacing.xs)
        }
        .reviewAcceptanceProbe(probeID("voice"), text: selectedVoice.isEmpty ? audioModel.defaultVoice : selectedVoice)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .hoverHighlight()
    }

    // MARK: - Video frame references

    private var videoFrameStrip: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            frameSlot(label: "First Frame", asset: firstFrame, isTargeted: $firstFrameTargeted,
                      onDrop: { firstFrame = $0 }, onClear: { firstFrame = nil })
            if selectedVideoCapabilities?.supportsLastFrame == true {
                frameSlot(label: "Last Frame", asset: lastFrame, isTargeted: $lastFrameTargeted,
                          onDrop: { lastFrame = $0 }, onClear: { lastFrame = nil })
            }
        }
    }

    // MARK: - First/Last / Reference mode picker (Seedance, Grok)

    private var framesRefsModePicker: some View {
        HStack(spacing: AppTheme.Spacing.lg) {
            ForEach(FramesRefsMode.allCases, id: \.self) { mode in
                Button {
                    framesRefsMode = mode
                    switch mode {
                    case .firstLast: resetRefPools()
                    case .reference: firstFrame = nil; lastFrame = nil
                    }
                } label: {
                    VStack(spacing: AppTheme.Spacing.xxs) {
                        Text(mode.rawValue)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: framesRefsMode == mode ? .semibold : .medium)
                            .foregroundStyle(framesRefsMode == mode
                                ? AppTheme.Text.primaryColor
                                : AppTheme.Text.tertiaryColor)
                            .fixedSize()
                        Rectangle()
                            .fill(framesRefsMode == mode ? AppTheme.Accent.primary : AppTheme.Background.clearColor)
                            .frame(height: AppTheme.BorderWidth.medium)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .reviewAcceptanceProbe(probeID("mode." + mode.rawValue), state: framesRefsMode == mode)
            }
        }
        .fixedSize()
    }

    // MARK: - Unified video references strip (Seedance/Kling/Grok reference-to-video)

    private var videoReferenceSections: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Text("References")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                Text(refCounterLabel)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }

            LazyVGrid(
                columns: refGridColumns,
                alignment: .leading,
                spacing: AppTheme.Spacing.xs
            ) {
                ForEach(allRefCardItems, id: \.asset.id) { item in
                    refCard(asset: item.asset, tag: item.tag) {
                        removeRef(item.type, byId: item.asset.id)
                    }
                }
                if !isRefCapReached {
                    dropZone(
                        isTargeted: $refsTargeted,
                        accepting: Set(ClipType.allCases),
                        iconName: "plus"
                    ) { asset in
                        addRefAsset(asset)
                    }
                }
            }
            LibraryAssetPickerButton(
                purpose: .generationSlot("\(workspace.rawValue):video-references"),
                acceptedTypes: Set(ClipType.allCases.filter { refCap(for: $0) > refCount(for: $0) }),
                excludedIDs: Set(allRefCardItems.map { $0.asset.id }),
                onPick: addRefAsset
            )
            .disabled(isRefCapReached)
            .reviewAcceptanceProbe(probeID("pick.References"), state: !isRefCapReached)
        }
    }

    private var allRefCardItems: [(asset: MediaAsset, tag: String, type: ClipType)] {
        ClipType.allCases.flatMap { type -> [(asset: MediaAsset, tag: String, type: ClipType)] in
            let assets: [MediaAsset]
            switch type {
            case .image: assets = refImages
            case .video: assets = refVideos
            case .audio: assets = refAudios
            case .text, .lottie, .subtitle, .document: assets = []
            }
            let noun = tagNoun(for: type)
            return assets.enumerated().map {
                (asset: $1, tag: "@\(noun)\($0 + 1)", type: type)
            }
        }
    }

    private func refCap(for type: ClipType) -> Int {
        guard let capabilities = selectedVideoCapabilities else { return 0 }
        return switch type {
        case .image:
            capabilities.maxReferenceImages(hasVideoReference: !refVideos.isEmpty)
        case .video: capabilities.maxReferenceVideos
        case .audio: capabilities.maxReferenceAudios
        case .text, .lottie, .subtitle, .document: 0
        }
    }

    private func refCount(for type: ClipType) -> Int {
        switch type {
        case .image: refImages.count
        case .video: refVideos.count
        case .audio: refAudios.count
        case .text, .lottie, .subtitle, .document: 0
        }
    }

    /// Tag noun used in `@Image1` / `@Video1` / `@Audio1` / `@Element1` labels.
    private func tagNoun(for type: ClipType) -> String {
        switch type {
        case .image: videoModel.referenceTagNoun
        case .video: "Video"
        case .audio: "Audio"
        case .text: "Text"
        case .lottie: "Lottie"
        case .subtitle: "Captions"
        case .document: "Document"
        }
    }

    private func addRefAsset(_ asset: MediaAsset) {
        let inflight = editor.mediaAssets.filter(\.isGenerating).count
        Log.generation.notice("addRefAsset id=\(asset.id.prefix(8)) type=\(asset.type.rawValue) existing=\(refImages.count)+\(refVideos.count)+\(refAudios.count) inflightGen=\(inflight)")
        if allRefs.contains(where: { $0.id == asset.id }) {
            flashDropError("\(asset.libraryDisplayName) is already a reference")
            return
        }
        guard let capabilities = videoTarget(for: videoModel).binding?
                .resolvedVideoCapabilities else {
            flashDropError("No runnable provider endpoint has a verified video input contract.")
            return
        }
        var selection = videoInputAssets(
            for: videoModel,
            offeringCapabilities: capabilities
        )
        switch asset.type {
        case .image: selection.imageRefs.append(asset)
        case .video: selection.videoRefs.append(asset)
        case .audio: selection.audioRefs.append(asset)
        case .text, .lottie, .subtitle, .document:
            let supported = ClipType.allCases.filter { refCap(for: $0) > 0 }.map(\.rawValue).joined(separator: " and ")
            flashDropError("\(videoModel.displayName) only accepts \(supported) references.")
            return
        }
        if let err = selection.validate(
            for: videoModel,
            offeringCapabilities: capabilities
        ) {
            flashDropError(err)
            return
        }
        switch asset.type {
        case .image: refImages.append(asset)
        case .video: refVideos.append(asset)
        case .audio: refAudios.append(asset)
        case .text, .lottie, .subtitle, .document: break
        }
    }

    private func validatedDropZone(
        isTargeted: Binding<Bool>,
        expects: Set<ClipType>,
        iconName: String,
        onDrop: @escaping (MediaAsset) -> Void
    ) -> some View {
        dropZone(
            isTargeted: isTargeted,
            accepting: Set(ClipType.allCases),
            iconName: iconName
        ) { asset in
            if expects.contains(asset.type) {
                onDrop(asset)
            } else {
                let kinds = expects.map(\.rawValue).sorted().joined(separator: " or ")
                flashDropError("Drop \(kinds) here.")
            }
        }
    }

    private func flashDropError(_ text: String) {
        // The switch to another model reports what it dropped; why the review is gone stays in front of it.
        let message = dropError == Self.missingModel && text != Self.missingModel ? Self.missingModel + " " + text : text
        dropErrorTask?.cancel()
        dropError = message
        dropErrorTask = Task { @MainActor in
            // Long enough to read it: a refused prompt says what to write instead.
            try? await Task.sleep(for: .seconds(max(3, Double(message.count) / 12)))
            if !Task.isCancelled { dropError = nil }
        }
    }

    private func removeRef(_ type: ClipType, byId id: MediaAsset.ID) {
        switch type {
        case .image: refImages.removeAll { $0.id == id }
        case .video: refVideos.removeAll { $0.id == id }
        case .audio: refAudios.removeAll { $0.id == id }
        case .text, .lottie, .subtitle, .document: break
        }
    }

    private func resetRefPools() {
        refImages.removeAll()
        refVideos.removeAll()
        refAudios.removeAll()
    }

    private var refCounterLabel: String {
        let total = totalRefCount
        if let cap = selectedVideoCapabilities?.maxTotalReferences {
            let shortLabel: (ClipType) -> String = { switch $0 { case .image: "img"; case .video: "vid"; case .audio: "aud"; case .text: "txt"; case .lottie: "lot"; case .subtitle: "cap"; case .document: "doc" } }
            var parts = ClipType.allCases
                .filter { refCap(for: $0) > 0 }
                .map { "\(refCount(for: $0)) \(shortLabel($0))" }
            if framesInTotalLimit > 0 {
                parts.insert("\(framesInTotalLimit) frame", at: 0)
            }
            return "\(total)/\(cap) · \(parts.joined(separator: " · "))"
        }
        let singleCap = ClipType.allCases.map(refCap(for:)).max() ?? 0
        return "\(total)/\(singleCap)"
    }

    private var availableRefTags: [RefTag] {
        guard showsRefSections else { return [] }
        return ClipType.allCases.flatMap { type -> [RefTag] in
            let noun = tagNoun(for: type)
            return (0..<refCount(for: type)).map { i in
                RefTag(label: "\(noun)\(i + 1)", kindLabel: type.rawValue)
            }
        }
    }

    private var matchedRefTags: [RefTag] {
        let q = (refMentionQuery ?? "").lowercased()
        if q.isEmpty { return availableRefTags }
        return availableRefTags.filter { $0.label.lowercased().contains(q) }
    }

    private var showMentionPicker: Bool {
        refMentionQuery != nil && !availableRefTags.isEmpty
    }

    private func frameSlot(
        label: String, asset: MediaAsset?,
        isTargeted: Binding<Bool>,
        accepting acceptedTypes: Set<ClipType> = [.image],
        iconName: String = "photo.badge.plus",
        onDrop: @escaping (MediaAsset) -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.tertiaryColor)

            if let asset {
                Group {
                    if let thumb = asset.thumbnail {
                        Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: AppTheme.GenerationPanel.referenceTileWidth, height: AppTheme.GenerationPanel.referenceTileHeight)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.thin))
                .overlay(alignment: .topTrailing) {
                    Button { onClear() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.prominent))
                            .shadow(AppTheme.Shadow.control)
                            .frame(width: AppTheme.IconSize.smMd, height: AppTheme.IconSize.smMd)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                validatedDropZone(
                    isTargeted: isTargeted,
                    expects: acceptedTypes,
                    iconName: iconName,
                    onDrop: onDrop
                )
            }
            LibraryAssetPickerButton(
                purpose: .generationSlot("\(workspace.rawValue):\(label)"),
                acceptedTypes: acceptedTypes,
                onPick: onDrop
            )
            .reviewAcceptanceProbe(probeID("pick." + label), text: asset?.id ?? "")
        }
        .reviewAcceptanceProbe(probeID("slot." + label), text: asset?.id ?? "")
    }

    // MARK: - Image references

    private var imageReferenceStrip: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("References")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.tertiaryColor)

            LazyVGrid(
                columns: refGridColumns,
                alignment: .leading,
                spacing: AppTheme.Spacing.xs
            ) {
                ForEach(imageReferences) { asset in
                    refCard(asset: asset) {
                        imageReferences.removeAll { $0.id == asset.id }
                    }
                }
                validatedDropZone(
                    isTargeted: $imageRefTargeted,
                    expects: [.image],
                    iconName: "photo.badge.plus"
                ) { asset in
                    if imageReferences.contains(where: { $0.id == asset.id }) {
                        flashDropError("\(asset.libraryDisplayName) is already a reference")
                    } else {
                        imageReferences.append(asset)
                    }
                }
            }
            LibraryAssetPickerButton(
                purpose: .generationSlot("\(workspace.rawValue):image-references"),
                acceptedTypes: [.image],
                excludedIDs: Set(imageReferences.map(\.id))
            ) { asset in
                if !imageReferences.contains(where: { $0.id == asset.id }) { imageReferences.append(asset) }
            }
        }
    }

    private func refCard(asset: MediaAsset, tag: String? = nil, onRemove: @escaping () -> Void) -> some View {
        Group {
            if let thumb = asset.thumbnail {
                Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: asset.type.sfSymbolName)
                        .interfaceFont(size: AppTheme.Typography.reading)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
        }
        .frame(width: AppTheme.GenerationPanel.referenceTileWidth, height: AppTheme.GenerationPanel.referenceTileHeight)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
            .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.thin))
        .overlay(alignment: .bottomLeading) {
            if let tag {
                Text(tag)
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .padding(.horizontal, AppTheme.Spacing.xs)
                    .padding(.vertical, AppTheme.Spacing.xxs)
                    .background(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.strong), in: Capsule())
                    .padding(AppTheme.Spacing.xs)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { onRemove() } label: {
                Image(systemName: "xmark.circle.fill")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.prominent))
                    .shadow(AppTheme.Shadow.control)
                    .frame(width: AppTheme.IconSize.smMd, height: AppTheme.IconSize.smMd)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .reviewAcceptanceProbe(probeID("reference.remove." + asset.id))
        }
        .reviewAcceptanceProbe(probeID("reference." + asset.id), text: tag ?? "")
    }

    // MARK: - Edit (video-to-video) strip

    private var editVideoStrip: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.xs) {
                frameSlot(
                    label: "Source Video",
                    asset: sourceVideo,
                    isTargeted: $sourceVideoTargeted,
                    accepting: [.video],
                    iconName: "video.badge.plus",
                    onDrop: { asset in sourceVideo = asset; Task { await asset.loadMetadata() } },
                    onClear: { sourceVideo = nil }
                )
                if selectedVideoCapabilities?.supportsReferences == true {
                    frameSlot(
                        label: "Reference Image",
                        asset: imageReferences.first,
                        isTargeted: $motionReferenceTargeted,
                        accepting: [.image],
                        iconName: "photo.badge.plus",
                        onDrop: { asset in imageReferences = [asset] + imageReferences.dropFirst().filter { $0.id != asset.id } },
                        onClear: { if !imageReferences.isEmpty { imageReferences.removeFirst() } }
                    )
                }
            }
            if selectedVideoCapabilities?.supportsReferences == true, imageReferences.count > 1 {
                LazyVGrid(columns: refGridColumns, alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ForEach(Array(imageReferences.dropFirst())) { asset in
                        refCard(asset: asset) { imageReferences.removeAll { $0.id == asset.id } }
                    }
                }
            }
        }
    }

    // MARK: - Shared drop zone

    private func dropZone(
        isTargeted: Binding<Bool>,
        accepting acceptedTypes: Set<ClipType> = [.image],
        iconName: String = "photo.badge.plus",
        onDrop: @escaping (MediaAsset) -> Void
    ) -> some View {
        Image(systemName: iconName)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(isTargeted.wrappedValue ? AppTheme.Accent.primary : AppTheme.Text.mutedColor)
            .frame(width: AppTheme.GenerationPanel.referenceTileWidth, height: AppTheme.GenerationPanel.referenceTileHeight)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .fill(isTargeted.wrappedValue ? AppTheme.Accent.primary.opacity(AppTheme.Opacity.faint) : AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(
                        isTargeted.wrappedValue ? AppTheme.Accent.primary.opacity(AppTheme.Opacity.strong) : AppTheme.Border.primaryColor,
                        style: StrokeStyle(lineWidth: AppTheme.BorderWidth.thin, dash: AppTheme.Border.compactDash)
                    )
            )
            .overlay {
                DropTargetOverlay(isTargeted: isTargeted) { payload in
                    for asset in editor.assetsFromDragPayload(payload)
                    where acceptedTypes.contains(asset.type) {
                        onDrop(asset)
                    }
                }
            }
    }

    // MARK: - Submit button

    private var submitButton: some View {
        Button(isPreparingReview ? "Preparing…" : "Review Request") { prepareGenerationReview() }
            .reviewAcceptanceProbe(probeID("review"), state: canSubmit && !isPreparingReview && !isSubmittingReview)
            .buttonStyle(.capsule(.prominent, size: .regular))
            .disabled(!canSubmit || isPreparingReview || isSubmittingReview)
            .help("Compile the request and review its inputs and estimated cost before generating.")
    }

    // MARK: - Type picker

    private var showsFramesRefsPicker: Bool {
        selectedType == .video
            && selectedVideoCapabilities?.framesAndReferencesExclusive == true
    }

    private var typeTabs: some View {
        HStack(spacing: AppTheme.Spacing.none) {
            ForEach(availableTypes, id: \.self) { type in
                Button {
                    withAnimation(.easeInOut(duration: AppTheme.Anim.hover)) { selectedType = type }
                } label: {
                    Image(systemName: type.icon)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: selectedType == type ? .semibold : .medium)
                        .foregroundStyle(selectedType == type ? type.accentColor : AppTheme.Text.tertiaryColor)
                        .frame(width: AppTheme.IconSize.xl + AppTheme.Spacing.lg)
                        .interfaceControlHeight()
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.concentric(outer: AppTheme.Radius.sm, padding: AppTheme.Spacing.xxs))
                            .fill(selectedType == type ? AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.faint) : AppTheme.Background.clearColor)
                    )
                    .hoverHighlight(cornerRadius: AppTheme.Radius.concentric(outer: AppTheme.Radius.sm, padding: AppTheme.Spacing.xxs))
                }
                .buttonStyle(.plain)
                .help(type.rawValue)
                .accessibilityLabel(type.rawValue)
                .reviewAcceptanceProbe(probeID("type." + type.rawValue), state: selectedType == type)
            }
        }
        .padding(AppTheme.Spacing.xxs)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Border.primaryColor, lineWidth: AppTheme.BorderWidth.thin)
        )
    }

    // MARK: - Model picker

    private var modelPicker: some View {
        Menu {
            switch selectedType {
            case .video:
                ForEach(usableVideoModels, id: \.index) { item in
                    Button(item.model.displayName) { pickModel(.video) { selectedVideoModelIndex = item.index } }
                }
            case .image:
                ForEach(usableImageModels, id: \.index) { item in
                    Button(item.model.displayName) { pickModel(.image) { selectedImageModelIndex = item.index } }
                }
            case .audio:
                ForEach(AudioModelConfig.Category.allCases, id: \.self) { category in
                    if let items = usableAudioModelsByCategory[category], !items.isEmpty {
                        Section(category.label) {
                            ForEach(items, id: \.index) { item in
                                Button(item.model.displayName) { pickModel(.audio) { selectedAudioModelIndex = item.index } }
                            }
                        }
                    }
                }
            }
            if let offer = projectScopeOffer {
                Divider() // app-theme: native-menu-divider
                ProjectModelScopeMenuSection(
                    editor: editor, modelID: offer.modelID, modelName: currentModelName, task: offer.task
                )
            }
            Divider() // app-theme: native-menu-divider
            Button {
                SettingsWindowController.shared.show(tab: .models)
            } label: {
                Label("Add models…", systemImage: "plus")
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Text(currentModelName)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            .padding(.horizontal, AppTheme.Spacing.xs)
            .padding(.vertical, AppTheme.Spacing.xxs)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .hoverHighlight()
        .help("Model — you decide. Changing it changes what this render costs and runs on.")
        .accessibilityLabel("Model, you decide. Currently \(currentModelName).")
        .reviewAcceptanceProbe(probeID("model"), text: currentModelId)
    }

    // MARK: - Settings

    private var settingsButton: some View {
        Button { showSettingsPopover.toggle() } label: {
            HStack(spacing: AppTheme.Spacing.xs) {
                Text(settingsSummary)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if supportsAudioToggle {
                    Image(systemName: generateAudio ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.xs)
            .padding(.vertical, AppTheme.Spacing.xxs)
            .hoverHighlight()
        }
        .buttonStyle(.plain)
        .reviewAcceptanceProbe(probeID("settings"))
        .popover(isPresented: $showSettingsPopover, arrowEdge: .bottom) {
            settingsPopoverContent
        }
    }

    private var settingsPopoverContent: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if selectedType == .video,
               let durationOptions = selectedVideoCapabilities?
                    .durationCapabilities.options,
               !durationOptions.isEmpty {
                settingsPicker(
                    "Duration", selection: $selectedDuration,
                    options: durationOptions
                ) { $0.displayLabel }
            }
            if selectedType == .video, selectedVideoInputPolicy?.sourceOperation == .extendForward {
                Text("Aspect ratio follows the source video: \(effectiveVideoAspectRatio)")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            if selectedType == .audio, !audioModel.inputs.contains(.video) {
                if let durations = audioModel.durations {
                    settingsPicker("Duration", selection: $selectedAudioDuration, options: durations) { "\($0)s" }
                } else if audioModel.supportsDurationSelection {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text("Duration")
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                        ScrubbableNumberField(value: Double(selectedAudioDuration),
                            range: Double(audioModel.minSeconds)...Double(audioModel.maxSeconds), format: "%.0f",
                            valueSuffix: " s", onChanged: { selectedAudioDuration = Int($0.rounded()) }) {
                                selectedAudioDuration = Int($0.rounded())
                            }
                            .reviewAcceptanceProbe(probeID("duration"), text: String(selectedAudioDuration))
                    }
                }
            }
            if !currentAspectRatios.isEmpty {
                settingsPicker("Aspect Ratio", selection: $selectedAspectRatio, options: currentAspectRatios) { $0 }
            }
            if let resolutions = currentResolutions {
                settingsPicker("Resolution", selection: $selectedResolution, options: resolutions) { resolutionLabel($0) }
            }
            if let qualities = currentQualities {
                settingsPicker("Quality", selection: $selectedQuality, options: qualities) { $0.capitalized }
            }
            if selectedType == .image, imageModel.maxImages > 1 {
                settingsPicker(
                    "Count",
                    selection: $selectedNumImages,
                    options: Array(1...imageModel.maxImages)
                ) { "\($0)" }
            }
            if selectedType == .audio && audioModel.supportsInstrumental {
                Toggle("Instrumental", isOn: $instrumental)
                    .reviewAcceptanceProbe(probeID("instrumental"), text: instrumental ? "on" : "off")
                    .controlSize(.small)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            if selectedType == .video, supportsAudioToggle {
                let discount = videoModel.audioDiscount(for: effectiveResolution)
                let savings = discount.map { Int(((1 - $0) * 100).rounded()) }
                Toggle("Generate audio", isOn: $generateAudio)
                    .reviewAcceptanceProbe(probeID("audio"), text: generateAudio ? "on" : "off")
                    .controlSize(.small)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .help(savings.map { "Turn off to save \($0)% on generation cost." } ?? "Turn off to skip audio generation.")
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(width: AppTheme.ComponentSize.generationMenuWidth)
    }

    private func settingsPicker<T: Hashable>(_ label: String, selection: Binding<T>, options: [T], format: @escaping (T) -> String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            if options.count <= 5 {
                Picker("", selection: selection) {
                    ForEach(options, id: \.self) { Text(format($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .reviewAcceptanceProbe(probeID("option." + label), text: format(selection.wrappedValue))
            } else {
                let cols = options.count == 6 ? 3 : 5
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.xs), count: cols), spacing: AppTheme.Spacing.xs) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            selection.wrappedValue = option
                        } label: {
                            Text(format(option))
                                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                                .foregroundStyle(selection.wrappedValue == option ? AppTheme.Text.primaryColor : AppTheme.Text.tertiaryColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, AppTheme.Spacing.xs)
                                .background(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                        .fill(selection.wrappedValue == option ? AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.soft) : AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
                                )
                        }
                        .buttonStyle(.plain)
                        .reviewAcceptanceProbe(probeID("option." + label + "." + format(option)), state: selection.wrappedValue == option)
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func videoInputAssets(for model: VideoModelConfig) -> VideoGenerationSubmission.InputAssets {
        guard let capabilities = videoTarget(for: model).binding?
                .resolvedVideoCapabilities else {
            return VideoGenerationSubmission.InputAssets()
        }
        return videoInputAssets(for: model, offeringCapabilities: capabilities)
    }

    private func videoInputAssets(
        for model: VideoModelConfig,
        offeringCapabilities: ResolvedVideoOfferingCapabilitiesV1
    ) -> VideoGenerationSubmission.InputAssets {
        let inputPolicy = offeringCapabilities.inputPolicy
        if inputPolicy.requiresSourceVideo {
            return VideoGenerationSubmission.InputAssets(
                sourceVideo: sourceVideo,
                imageRefs: offeringCapabilities.supportsReferences ? imageReferences : []
            )
        }

        var frames: [MediaAsset] = []
        if showsFrameStrip {
            if let firstFrame { frames.append(firstFrame) }
            if let lastFrame { frames.append(lastFrame) }
        }
        return VideoGenerationSubmission.InputAssets(
            frames: frames,
            imageRefs: showsRefSections ? refImages : [],
            videoRefs: showsRefSections ? refVideos : [],
            audioRefs: showsRefSections ? refAudios : []
        )
    }

    private func preflightValidation(audioDuration: Int) -> String? {
        switch selectedType {
        case .video:
            guard let capabilities = videoTarget(for: videoModel)
                    .binding?.resolvedVideoCapabilities else {
                return "No runnable provider endpoint has a verified video input contract."
            }
            let inputPolicy = capabilities.inputPolicy
            let inputAssets = videoInputAssets(
                for: videoModel,
                offeringCapabilities: capabilities
            )
            let modelError: String?
            if inputPolicy.requiresSourceVideo {
                modelError = capabilities.validate(
                    duration: .seconds(effectiveVideoSeconds),
                    aspectRatio: effectiveVideoAspectRatio,
                    resolution: effectiveResolution,
                    generateAudio: effectiveGenerateAudio,
                    displayName: videoModel.displayName
                )
            } else {
                modelError = capabilities.validate(
                    duration: selectedDuration,
                    aspectRatio: selectedAspectRatio,
                    resolution: effectiveResolution,
                    generateAudio: effectiveGenerateAudio,
                    displayName: videoModel.displayName
                )
            }
            return modelError ?? inputAssets.validate(
                for: videoModel,
                offeringCapabilities: capabilities
            )
        case .image:
            if let maskID = seededImageOptions?.imageMaskAssetId,
               !editor.mediaAssets.contains(where: { $0.id == maskID && $0.type == .image }) {
                return "The saved image mask is unavailable. Restore it or choose a new request before generating."
            }
            let quality = imageModel.qualities != nil ? selectedQuality : nil
            let imageCount = imageModel.maxImages > 1
                ? min(imageModel.maxImages, max(1, selectedNumImages)) : 1
            return imageModel.validate(
                aspectRatio: selectedAspectRatio,
                resolution: effectiveResolution,
                quality: quality,
                imageRefCount: imageReferences.count,
                numImages: imageCount, background: seededImageOptions?.imageBackground,
                outputFormat: seededImageOptions?.imageOutputFormat, outputCompression: seededImageOptions?.imageOutputCompression,
                hasMask: seededImageOptions?.imageMaskAssetId != nil
            )
        case .audio:
            if audioModel.inputs.contains(.video) {
                guard audioVideoSource != nil else { return "Drop a video to score." }
                return audioModel.validate(spanSeconds: effectiveAudioVideoSpanSeconds)
            }
            return audioModel.validate(params: audioParams(audioDuration: audioDuration))
        }
    }

    private func audioParams(audioDuration: Int, videoURL: String? = nil, compiledPrompt: String? = nil) -> AudioGenerationParams {
        AudioGenerationParams(
            prompt: compiledPrompt ?? prompt,
            voice: audioModel.voices != nil && !selectedVoice.isEmpty ? selectedVoice : nil,
            lyrics: audioModel.supportsLyrics && !lyrics.isEmpty ? lyrics : nil,
            styleInstructions: audioModel.supportsStyleInstructions && !styleInstructions.isEmpty
                ? styleInstructions : nil,
            instrumental: audioModel.supportsInstrumental ? instrumental : false,
            durationSeconds: (audioModel.supportsDurationSelection || audioModel.inputs.contains(.video)) ? audioDuration : nil,
            videoURL: videoURL
        )
    }

    private func prepareGenerationReview() {
        guard canSubmit, !isPreparingReview, !isSubmittingReview else { return }
        let draft = reviewDraft
        let rawIntent = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let audioDuration: Int = selectedType == .audio
            ? (audioModel.inputs.contains(.video) ? effectiveAudioVideoSeconds : audioModel.supportsDurationSelection ? selectedAudioDuration : 0)
            : 0
        if let error = preflightValidation(audioDuration: audioDuration) { flashDropError(error); return }
        let replacement = workspace == .media ? nil : editor.pendingEditReplacementClipId
        let audioPlacement = workspace == .media ? nil : editor.pendingEditAudioPlacement
        let request: GenerationRequest
        switch selectedType {
        case .video:
            guard let value = buildVideoRequest(intent: rawIntent, replacementClipId: replacement) else {
                flashDropError("No runnable provider endpoint has a verified video input contract.")
                return
            }
            request = value
        case .image:
            guard let value = buildImageRequest(intent: rawIntent, replacementClipId: replacement) else {
                flashDropError("The saved image mask is unavailable. Restore it or choose a new request before generating.")
                return
            }
            request = value
        case .audio: request = buildAudioRequest(intent: rawIntent, audioDuration: audioDuration,
            replacementClipId: replacement, pendingAudioPlacement: audioPlacement)
        }
        let attemptID = UUID()
        reviewAttemptID = attemptID
        reviewModelID = request.modelId
        reviewedGeneration = nil
        reviewedDraft = nil
        isPreparingReview = true
        Task { @MainActor in
            defer { isPreparingReview = false }
            // A catalog that is being rebuilt cannot confirm the route, so the request is prepared again with the new one.
            for remaining in (0..<3).reversed() {
                await services.awaitModelIndex()
                var catalogIsLoading = false
                do {
                    let generation = try await GenerationController.prepare(request, editor: editor, preflight: {
                        guard reviewAttemptID == attemptID, reviewDraft == draft, isActiveWorkspace, editor.showGenerationPanel else { return Self.changedInputs }
                        do {
                            guard let target = request.target, try services.isCurrent(target) else {
                                return "The reviewed provider or model is unavailable. Prepare the request again."
                            }
                        } catch {
                            catalogIsLoading = true
                            return error.localizedDescription
                        }
                        return preflightValidation(audioDuration: audioDuration)
                    }).get()
                    _ = try await GenerationController.prepareReviewPackage(generation, editor: editor, quoteLoader: services.quoteLoader)
                    guard reviewAttemptID == attemptID, reviewDraft == draft, isActiveWorkspace, editor.showGenerationPanel else { return }
                    reviewedGeneration = generation
                    reviewedDraft = draft
                    return
                } catch {
                    guard reviewAttemptID == attemptID else { return }
                    if catalogIsLoading, remaining > 0 { continue }
                    reviewAttemptID = nil
                    flashDropError(isUsable(request.modelId) ? error.localizedDescription : Self.missingModel)
                    return
                }
            }
        }
    }

    private static let changedInputs = "The inputs changed. Review the request again."
    private static let missingModel = "The chosen model is no longer available. Choose a model and review the request again."

    private func discardOutdatedReview() {
        let wasPreparing = isPreparingReview && reviewAttemptID != nil
        let hadReview = reviewedGeneration != nil
        reviewAttemptID = nil
        reviewedGeneration = nil
        reviewedDraft = nil
        guard wasPreparing || hadReview, let reviewModelID else { return }
        if !isUsable(reviewModelID) {
            flashDropError(Self.missingModel)
        } else if wasPreparing {
            flashDropError(Self.changedInputs)
        }
    }

    private func submitReviewedGeneration() {
        guard canSubmit, let generation = reviewedGeneration, let draft = reviewedDraft, draft == reviewDraft,
              isActiveWorkspace, !isSubmittingReview else { return }
        isSubmittingReview = true
        Task { @MainActor in
            defer { isSubmittingReview = false }
            let outcome = await GenerationController.submitPrepared(generation, editor: editor, quoteLoader: services.quoteLoader)
            reviewAttemptID = nil
            reviewedGeneration = nil
            reviewedDraft = nil
            switch outcome {
            case .failure(let error): flashDropError(error.errorDescription ?? "Generation failed.")
            case .success:
                guard reviewDraft == draft else { return }
                if workspace != .media {
                    editor.pendingEditReplacementClipId = nil
                    editor.pendingEditAudioPlacement = nil
                }
                editor.pendingEditTrimmedSource = nil
                lyrics = ""
                styleInstructions = ""
                prompt = ""
                editFolderId = nil
                clearReferences()
                pickedModelTypes = []
                normalizeModelSelection()
            }
        }
    }

    /// Base `GenerationInput` shared by the three type builders — carries the compiled prompt plus the
    /// panel's structured options. `intent` rides along so a later rerun recompiles against the ledger.
    private func baseGenInput(
        compiledPrompt: String,
        audioDuration: Int,
        imageCount: Int,
        videoInputPolicy: ProviderProductionInputPolicyV1? = nil
    ) -> GenerationInput {
        var genInput = GenerationInput(
            prompt: compiledPrompt,
            intent: prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prompt,
            model: currentModelId,
            duration: selectedType == .video ? effectiveVideoSeconds : audioDuration,
            aspectRatio: selectedType == .video ? effectiveVideoAspectRatio : selectedAspectRatio,
            resolution: effectiveResolution,
            quality: selectedType == .image && imageModel.qualities != nil ? selectedQuality : nil,
            voice: selectedType == .audio && audioModel.voices != nil && !selectedVoice.isEmpty
                ? selectedVoice : nil,
            lyrics: selectedType == .audio && audioModel.supportsLyrics && !lyrics.isEmpty
                ? lyrics : nil,
            styleInstructions: selectedType == .audio && audioModel.supportsStyleInstructions && !styleInstructions.isEmpty
                ? styleInstructions : nil,
            instrumental: selectedType == .audio && audioModel.supportsInstrumental
                ? instrumental : nil,
            generateAudio: selectedType == .video ? effectiveGenerateAudio : nil
        )
        if selectedType == .video {
            genInput.videoDuration = videoInputPolicy?.preservesSourceComposition == true
                ? .seconds(effectiveVideoSeconds)
                : selectedDuration
        }
        if imageCount > 1 { genInput.numImages = imageCount }
        if selectedType == .image {
            genInput.imageOutputFormat = seededImageOptions == nil ? imageModel.defaultOutputFormat : seededImageOptions?.imageOutputFormat
            genInput.imageBackground = seededImageOptions?.imageBackground
            genInput.imageOutputCompression = seededImageOptions?.imageOutputCompression
        }
        return genInput
    }

    private var currentImageCount: Int {
        guard selectedType == .image, imageModel.maxImages > 1 else { return 1 }
        return min(imageModel.maxImages, max(1, selectedNumImages))
    }

    private func placement(replacementClipId: String?, folderId: String?, resetTrim: Bool = false) -> GenerationRequest.Placement {
        if let clipId = replacementClipId { return .replaceClip(id: clipId, resetTrim: resetTrim) }
        return .mediaLibrary(folderId: folderId)
    }

    private func buildVideoRequest(
        intent: String,
        replacementClipId: String?
    ) -> GenerationRequest? {
        let model = videoModel
        let target = videoTarget(for: model)
        guard let capabilities = target.binding?.resolvedVideoCapabilities else {
            return nil
        }
        let inputPolicy = capabilities.inputPolicy
        let inputAssets = videoInputAssets(
            for: model,
            offeringCapabilities: capabilities
        )
        let trimmedSource: TrimmedSource? = {
            guard inputPolicy.requiresSourceVideo,
                  let trim = editor.pendingEditTrimmedSource,
                  let sv = sourceVideo,
                  trim.sourceURL == sv.url else { return nil }
            return trim
        }()
        let placeholderDuration: Double
        if inputPolicy.preservesSourceComposition {
            if let trim = trimmedSource, trim.hasTrim {
                placeholderDuration = trim.durationSeconds
            } else {
                placeholderDuration = sourceVideo?.duration ?? 5
            }
        } else {
            placeholderDuration = Double(effectiveVideoSeconds)
        }
        let folderId = editFolderId ?? (
            inputPolicy.requiresSourceVideo
                ? (inputAssets.sourceVideo?.folderId ?? inputAssets.imageRefs.last?.folderId)
                : inputAssets.textToVideoReferences.last?.folderId
        ) ?? editor.mediaPanelCurrentFolderId
        let generateAudioFlag = effectiveGenerateAudio
        return GenerationRequest(
            modality: .video, modelId: currentModelId, intent: intent,
            aspectRatio: effectiveVideoAspectRatio, durationSeconds: Double(effectiveVideoSeconds),
            placement: placement(
                replacementClipId: replacementClipId, folderId: folderId,
                resetTrim: trimmedSource?.hasTrim == true),
            origin: .panel,
            target: target,
            submission: .video(make: { compiled in
                VideoGenerationSubmission.make(
                    genInput: baseGenInput(
                        compiledPrompt: compiled,
                        audioDuration: 0,
                        imageCount: 1,
                        videoInputPolicy: inputPolicy
                    ),
                    model: model,
                    offeringCapabilities: capabilities,
                    inputAssets: inputAssets,
                    placeholderDuration: placeholderDuration,
                    trimmedSourceOverride: trimmedSource,
                    folderId: folderId, generateAudio: generateAudioFlag)
            }))
    }

    private func buildImageRequest(intent: String, replacementClipId: String?) -> GenerationRequest? {
        let model = imageModel
        let imageCount = currentImageCount
        let mask = seededImageOptions?.imageMaskAssetId.flatMap { id in
            editor.mediaAssets.first { $0.id == id && $0.type == .image }
        }
        guard seededImageOptions?.imageMaskAssetId == nil || mask != nil else { return nil }
        let folderId = editFolderId ?? imageReferences.last?.folderId ?? editor.mediaPanelCurrentFolderId
        return GenerationRequest(
            modality: .image, modelId: currentModelId, intent: intent,
            aspectRatio: selectedAspectRatio,
            placement: placement(replacementClipId: replacementClipId, folderId: folderId),
            origin: .panel, target: services.target(model.id, preferred: seededTarget),
            submission: .image(make: { compiled in
                ImageGenerationSubmission.make(
                    genInput: baseGenInput(compiledPrompt: compiled, audioDuration: 0, imageCount: imageCount),
                    model: model, references: imageReferences,
                    mask: mask,
                    numImages: imageCount, folderId: folderId)
            }))
    }

    private func buildAudioRequest(
        intent: String, audioDuration: Int, replacementClipId: String?,
        pendingAudioPlacement: PendingAudioPlacement?
    ) -> GenerationRequest {
        let model = audioModel
        let input = baseGenInput(compiledPrompt: "", audioDuration: audioDuration, imageCount: 1)
        let parameters = audioParams(audioDuration: audioDuration)
        if model.inputs.contains(.video), let asset = audioVideoSource {
            let folderId = editFolderId ?? asset.folderId ?? editor.mediaPanelCurrentFolderId
            let trimmedSource = audioVideoTrimmedSource(for: asset)
            let placementValue: GenerationRequest.Placement
            if let clipId = replacementClipId {
                placementValue = .replaceClip(id: clipId, resetTrim: false)
            } else if let p = pendingAudioPlacement {
                placementValue = .timelineAt(startFrame: p.startFrame, spanSeconds: p.spanSeconds, actionName: p.actionName)
            } else {
                placementValue = .mediaLibrary(folderId: folderId)
            }
            return GenerationRequest(
                modality: .audio, modelId: currentModelId, intent: intent,
                durationSeconds: Double(audioDuration),
                placement: placementValue, origin: .panel, target: services.target(model.id, preferred: seededTarget),
                submission: .audio(make: { compiled in
                    var genInput = input
                    genInput.prompt = compiled
                    genInput.referenceVideoAssetIds = [asset.id]
                    return AudioGenerationSubmission.make(
                        genInput: genInput, model: model,
                        params: parameters.replacingPrompt(compiled),
                        folderId: folderId, references: [asset], trimmedSourceOverride: trimmedSource)
                }))
        }
        let folderId = editFolderId ?? editor.mediaPanelCurrentFolderId
        return GenerationRequest(
            modality: .audio, modelId: currentModelId, intent: intent,
            durationSeconds: Double(audioDuration),
            placement: placement(replacementClipId: replacementClipId, folderId: folderId),
            origin: .panel, target: services.target(model.id, preferred: seededTarget),
            submission: .audio(make: { compiled in
                var genInput = input
                genInput.prompt = compiled
                return AudioGenerationSubmission.make(
                    genInput: genInput,
                    model: model, params: parameters.replacingPrompt(compiled),
                    folderId: folderId)
            }))
    }

    private func clearReferences() {
        firstFrame = nil
        lastFrame = nil
        imageReferences.removeAll()
        resetRefPools()
        sourceVideo = nil
        audioVideoSource = nil
    }

    private func consumePendingPanelSeed() {
        guard isActiveWorkspace, let seed = editor.pendingPanelSeed else { return }
        let context = seed.context
        let attempt = UUID()
        seedAttemptID = attempt; isLoadingSeed = true
        seedContext = context
        seededTarget = nil; seededImageOptions = nil; seededChanges = .init()
        seedError = "The edit setup was interrupted. Retry restoring its inputs or start a new request."
        Task { @MainActor in
            defer { if seedAttemptID == attempt { isLoadingSeed = false } }
            do {
                guard context.matches(editor: editor) else { return }
                let packageID = seed.stored.generationPackageID
                let home = context.home
                let target = try await Task.detached(priority: .userInitiated) {
                    guard let packageID, let home else { return Optional<ResolvedGenerationTarget>.none }
                    return try GenerationPackageV1.load(id: packageID, home: home).payload.target
                }.value
                guard seedAttemptID == attempt, editor.pendingPanelSeed?.id == seed.id,
                      context.matches(editor: editor), isActiveWorkspace, editor.showGenerationPanel else { return }
                seededTarget = target
                guard let restored = populatePanel(asset: seed.asset, stored: seed.stored) else { return }
                guard GenerationPanelSeed.commitEditContext(seed, restored: restored, editor: editor) else {
                    seedError = "The edit setup changed. Choose the edit again or start a new request."
                    return
                }
            } catch {
                if seedAttemptID == attempt, editor.pendingPanelSeed?.id == seed.id, context.matches(editor: editor) {
                    seedError = error.localizedDescription
                }
            }
        }
    }

    private func populatePanel(asset: MediaAsset, stored: GenerationInput) -> GenerationPanelSeed.Restored? {
        let restored: GenerationPanelSeed.Restored
        do { restored = try GenerationPanelSeed.restore(stored, assets: editor.mediaAssets) }
        catch { seedError = error.localizedDescription; return nil }
        seedError = "The original generation model is not in the current catalog. Choose an available model for a new request."
        let previousSelection = panelSelection
        switch services.catalog.byId[stored.model] {
        case .video:
            guard let idx = videoModels.firstIndex(where: { $0.id == stored.model }) else { return nil }
            isPopulatingPanel = true
            selectedType = .video
            selectedVideoModelIndex = idx
        case .image:
            guard let idx = imageModels.firstIndex(where: { $0.id == stored.model }) else { return nil }
            isPopulatingPanel = true
            selectedType = .image
            selectedImageModelIndex = idx
        case .audio:
            guard let idx = audioModels.firstIndex(where: { $0.id == stored.model }) else { return nil }
            isPopulatingPanel = true
            selectedType = .audio
            selectedAudioModelIndex = idx
        case .upscale, .none:
            seedError = "The original generation model is not in the current catalog. Choose an available model for a new request."
            return nil
        }
        seedError = nil
        pickedModelTypes.insert(selectedType)
        defer {
            seededChanges = .init(before: previousSelection, after: panelSelection)
            isPopulatingPanel = false
        }
        do {
            if selectedType == .audio {
                try GenerationPanelSeed.requireAudioOptions(stored, model: audioModel)
                let ids = Set((stored.referenceVideoAssetIds ?? []) + [stored.sourceVideoAssetId].compactMap { $0 }
                    + (stored.imageURLAssetIds ?? []))
                guard ids.count <= 1, ids.allSatisfy({ id in editor.mediaAssets.contains { $0.id == id && $0.type == .video } }) else {
                    throw GenerationRequestError.optionsInvalid("The original audio request has unsupported or multiple sources. Start a new request and select one source video explicitly.")
                }
            }
            if selectedType == .video, let capabilities = selectedVideoCapabilities {
                let original = try EditSubmitter.videoInputAssets(stored, editor: editor)
                if let error = original.validate(for: videoModel, offeringCapabilities: capabilities) {
                    throw GenerationRequestError.optionsInvalid("The original references are no longer supported: " + error)
                }
                if stored.generateAudio == true, !capabilities.supportsNativeAudio {
                    throw GenerationRequestError.optionsInvalid("The original request includes native audio, which this offering no longer supports. Start a new request to choose current options.")
                }
            }
        } catch { seedError = error.localizedDescription; return nil }

        prompt = restored.intent
        seededImageOptions = selectedType == .image ? stored : nil
        if selectedType == .image {
            let size = GenerationPanelSeed.imageSize(stored, model: imageModel, panelAspect: selectedAspectRatio)
            selectedAspectRatio = size.aspectRatio
            selectedResolution = size.resolution ?? ""
        } else {
            if !stored.aspectRatio.isEmpty { selectedAspectRatio = stored.aspectRatio }
            selectedResolution = stored.resolution ?? ""
        }
        if let q = stored.quality { selectedQuality = q }
        if stored.duration > 0 {
            selectedDuration = stored.videoDuration ?? .seconds(stored.duration)
            selectedAudioDuration = stored.duration
        }
        if let n = stored.numImages { selectedNumImages = max(1, n) }
        selectedVoice = stored.voice ?? ""
        lyrics = stored.lyrics ?? ""
        styleInstructions = stored.styleInstructions ?? ""
        instrumental = stored.instrumental ?? false
        generateAudio = stored.generateAudio ?? true

        clearReferences()

        let assetsById = Dictionary(editor.mediaAssets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let lookup: (String) -> MediaAsset? = { assetsById[$0] }
        let primary = (stored.imageURLAssetIds ?? []).compactMap(lookup)

        switch selectedType {
        case .video:
            let semanticSource = stored.sourceVideoAssetId.flatMap(lookup)
            let legacySource = primary.first.flatMap { $0.type == .video ? $0 : nil }
            if let selectedSource = semanticSource ?? legacySource,
               services.target(videoModel.id, sourceVideo: true).binding?.resolvedVideoCapabilities?
                    .inputPolicy.requiresSourceVideo == true {
                sourceVideo = selectedSource
                if selectedVideoCapabilities?.supportsReferences == true {
                    imageReferences = stored.referenceImageAssetIds.map { $0.compactMap(lookup) }
                        ?? Array(primary.dropFirst())
                }
            } else if selectedVideoInputPolicy?.requiresSourceVideo == false {
                if selectedVideoCapabilities?.supportsFirstFrame == true {
                    firstFrame = stored.startFrameAssetId.flatMap(lookup) ?? primary.first
                    if selectedVideoCapabilities?.supportsLastFrame == true,
                       primary.count > 1 || stored.endFrameAssetId != nil {
                        lastFrame = stored.endFrameAssetId.flatMap(lookup) ?? primary[1]
                    }
                }
                refImages = (stored.referenceImageAssetIds ?? []).compactMap(lookup)
                refVideos = (stored.referenceVideoAssetIds ?? []).compactMap(lookup)
                refAudios = (stored.referenceAudioAssetIds ?? []).compactMap(lookup)
                if selectedVideoCapabilities?.framesAndReferencesExclusive == true {
                    framesRefsMode = (!refImages.isEmpty || !refVideos.isEmpty || !refAudios.isEmpty)
                        ? .reference : .firstLast
                } else {
                    framesRefsMode = .firstLast
                }
            }
        case .image:
            imageReferences = primary
        case .audio:
            audioVideoSource = (stored.referenceVideoAssetIds ?? []).compactMap(lookup).first
                ?? stored.sourceVideoAssetId.flatMap(lookup) ?? primary.first(where: { $0.type == .video })
        }

        editFolderId = asset.folderId

        resetSettings(resetAudio: false)
        return restored
    }

    private var panelSelection: [GenerationPanelSeedChanges.Field: String] {
        [.type: selectedType.rawValue, .videoModel: videoModelID,
         .imageModel: imageModelID, .audioModel: audioModelID,
         .aspect: selectedAspectRatio, .resolution: selectedResolution]
    }

    private var seedFailureReason: String? {
        if let context = editor.pendingPanelSeed?.context ?? seedContext, !context.matches(editor: editor) {
            return "This edit belongs to a different project session. Choose the edit again or start a new request."
        }
        guard !isLoadingSeed else { return nil }
        return seedError ?? (editor.pendingPanelSeed == nil ? nil
            : "The edit setup was interrupted. Retry restoring its inputs or start a new request.")
    }

    private func startNewRequest() {
        pickedModelTypes = []
        seedAttemptID = nil
        isLoadingSeed = false
        seededChanges = .init()
        seedError = nil
        seedContext = nil
        seededTarget = nil
        seededImageOptions = nil
        if availableTypes.contains(selectedType) { resetSettings(resetAudio: false) }
        editFolderId = nil
        if isActiveWorkspace {
            editor.pendingPanelSeed = nil
            editor.pendingEditReplacementClipId = nil
            editor.pendingEditTrimmedSource = nil
            editor.pendingEditAudioPlacement = nil
        }
    }

    private func resetAudioState() {
        let model = audioModel
        selectedVoice = model.defaultVoice ?? ""
        if !model.inputs.contains(.video) { audioVideoSource = nil }
        if !model.supportsLyrics { lyrics = "" }
        if !model.supportsStyleInstructions { styleInstructions = "" }
        if !model.supportsInstrumental { instrumental = false }
        if let durations = model.durations, !durations.contains(selectedAudioDuration) {
            selectedAudioDuration = durations.first ?? 30
        } else if model.supportsDurationSelection {
            selectedAudioDuration = min(max(selectedAudioDuration, model.minSeconds), model.maxSeconds)
        }
    }

    private func resetSettings(resetAudio: Bool = true) {
        if !currentAspectRatios.contains(selectedAspectRatio) {
            selectedAspectRatio = currentAspectRatios.first ?? "16:9"
        }
        if let resolutions = currentResolutions, !resolutions.contains(selectedResolution) {
            selectedResolution = selectedType == .image
                ? (imageModel.defaultResolution(for: selectedAspectRatio) ?? resolutions.first ?? "1080p")
                : (resolutions.first ?? "1080p")
        }
        if let qualities = currentQualities, !qualities.contains(selectedQuality) {
            selectedQuality = qualities.contains("high") ? "high" : (qualities.last ?? "high")
        }
        if selectedType == .video,
           let durationCapabilities = selectedVideoCapabilities?.durationCapabilities,
           !durationCapabilities.accepts(selectedDuration) {
            selectedDuration = durationCapabilities.defaultValue
        }
        if selectedType == .video && resetAudio { generateAudio = true }
        if selectedType == .image {
            selectedNumImages = min(max(1, selectedNumImages), imageModel.maxImages)
        }
    }
}
