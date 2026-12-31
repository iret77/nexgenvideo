import SwiftUI

struct MusicTab: View {
    @Environment(EditorViewModel.self) var editor
    private let suppliedServices: GenerationPanelServices?
    private var services: GenerationPanelServices {
        (suppliedServices ?? (WorkspaceUIAcceptance.isRequested ? editor.generationPanelServicesOverride : nil) ?? .live)
            .scoped(to: editor)
    }

    init(services: GenerationPanelServices? = nil) { self.suppliedServices = services }

    /// The model picked for the current job; the next job starts from the routed model again.
    @State private var selectedModelId: String?
    @State private var mode: MusicGenerationSubmission.Mode = .videoToMusic
    @State private var prompt: String = ""
    @State private var textDuration: Double = 90
    @State private var isGenerating = false
    @State private var preparationTask: Task<Void, Never>?
    @State private var generatingLabel = "Generating..."
    /// Runtime feedback distinct from the calm validation guidance below the field: a failed render
    /// (error) or a finished one (success). Auto-clears; never shown in alarm-red for a mere "not
    /// ready yet" state.
    @State private var banner: Banner?
    /// The generative shaping dialog (#96): opened when the intent is too thin to compile, so the
    /// user shapes mood/character with clicks — the panel path enters the same generative flow the
    /// agent uses, never a silent render.
    @State private var genDialog: AgentDialog?
    /// The model the open question was asked for; a catalog or route change must not discard the answers.
    @State private var questionModelID: String?
    /// Seeds genDialog's mood section when opened from the Mood submenu.
    @State private var dialogPreselected: [String: Set<String>] = [:]
    @State private var dialogDraft = AgentDialogDraft()

    private struct Banner: Equatable { let text: String; let kind: Kind; enum Kind { case success, error } }

    // Every music model belongs here — filtering on a video input hid text-to-music models
    // entirely and showed "No music models available" although the catalog had them.
    // Usable-only (#159): an activated provider must service the model AND the user hasn't disabled it
    // in Settings → Models — never offer a music model that would fail at request time.
    private var models: [AudioModelConfig] {
        services.catalog.audio.filter {
            $0.category == .music && services.canRun($0.id)
        }
    }

    private var model: AudioModelConfig? {
        if let id = questionModelID, let m = models.first(where: { $0.id == id }) { return m }
        return currentModel
    }

    private var currentModel: AudioModelConfig? {
        if let id = selectedModelId, let m = models.first(where: { $0.id == id }) { return m }
        if let id = routedMusicModelID, let m = models.first(where: { $0.id == id }) { return m }
        return models.first
    }

    /// The project's preferred music model, else the setup default, as the agent routes music.
    private var routedMusicModelID: String? {
        let preferences = services.preferences
        return ProjectModelRouting.routedModelID(
            for: [.music], offered: models.map(\.id), preferences: editor.projectModelPreferences,
            state: preferences.state, isEnabled: services.isEnabled
        )
    }

    /// A model picked for this job that became the project's music preference stops overriding the route, so a
    /// later Use Setup Default reaches this panel.
    private func releasePickThatBecamePreferred() {
        guard let id = selectedModelId else { return }
        let preferences = services.preferences
        guard ProjectModelRouting.isRoutedPreference(
            id, for: [.music], offered: models.map(\.id), preferences: editor.projectModelPreferences,
            state: preferences.state, isEnabled: services.isEnabled
        ) else { return }
        selectedModelId = nil
    }

    private var offersProjectScope: Bool {
        guard let model else { return false }
        return ProjectModelRouting.canPrefer(
            model.id, for: .music, preferences: editor.projectModelPreferences, state: services.preferences.state
        )
    }

    private func supportsTextMode(_ m: AudioModelConfig) -> Bool {
        m.category == .music && m.inputs.contains(.text)
    }

    private func supportsVideoMode(_ m: AudioModelConfig) -> Bool {
        m.inputs.contains(.video)
    }

    /// The chosen mode, clamped to what the selected model can actually do.
    private var effectiveMode: MusicGenerationSubmission.Mode {
        guard let model else { return mode }
        if mode == .videoToMusic, !supportsVideoMode(model) { return .textToMusic }
        if mode == .textToMusic, !supportsTextMode(model) { return .videoToMusic }
        return mode
    }
    private var isTextMode: Bool { effectiveMode == .textToMusic }

    private var source: EditorViewModel.TimelineSpan? { MusicSourcePreparation.timelineSpan(editor: editor) }

    private var spanSeconds: Double {
        guard let source else { return 0 }
        return Double(source.frameCount) / Double(max(1, editor.timeline.fps))
    }

    /// Where a text-to-music clip lands: the marked range start, else the playhead.
    private var textPlacementFrame: Int {
        editor.validSelectedTimelineRange?.startFrame ?? editor.currentFrame
    }

    private var trimmedPrompt: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var costDuration: Int {
        guard let model else { return 0 }
        return (try? MusicSourcePreparation.providerDurationSeconds(spanSeconds: isTextMode ? textDuration : spanSeconds, model: model)) ?? 0
    }

    private var estimatedCost: Int? {
        guard let model, costDuration > 0 else { return nil }
        return CostEstimator.audioCost(model: model, prompt: trimmedPrompt, durationSeconds: costDuration)
    }

    private var validationNote: String? {
        guard let model else { return "No music models available." }
        if isTextMode {
            if trimmedPrompt.isEmpty { return "Describe the music — or prepare it to choose a direction." }
        } else {
            guard source != nil else {
                return "Add video to the timeline, then mark a range to score only part of it."
            }
            if let issue = model.validate(spanSeconds: spanSeconds) { return issue }
            do { _ = try MusicSourcePreparation.providerDurationSeconds(spanSeconds: spanSeconds, model: model) }
            catch { return error.localizedDescription }
        }
        return nil
    }

    private var canGenerate: Bool {
        guard let model, !isGenerating, genDialog == nil else { return false }
        // Text mode is always actionable: an empty intent opens the generative shaping dialog
        // rather than blocking. Video mode still needs a valid source span.
        if isTextMode { return true }
        return source != nil && (try? MusicSourcePreparation.providerDurationSeconds(spanSeconds: spanSeconds, model: model)) != nil
    }

    private var generateLabel: String {
        if let cost = estimatedCost, cost > 0 { return "Prepare Music · \(CostEstimator.format(cost))" }
        return "Prepare Music"
    }

    private var sourceSummary: String {
        guard let source else { return "No video" }
        let scope = editor.validSelectedTimelineRange != nil ? "" : "Whole timeline · "
        return "\(scope)\(clock(source.startFrame)) – \(clock(source.startFrame + source.frameCount)) · \(String(format: "%.1fs", spanSeconds))"
    }

    var body: some View {
        ZStack {
            VStack(spacing: AppTheme.Spacing.none) {
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
                        sourceSection
                        modelSection
                        promptSection
                    }
                    .padding(.horizontal, AppTheme.Spacing.lgXl)
                    .padding(.top, AppTheme.Spacing.md)
                    .padding(.bottom, AppTheme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                if let dialog = genDialog {
                    AgentDialogCard(
                        dialog: dialog,
                        preselected: dialogPreselected,
                        externalDraft: $dialogDraft,
                        accent: editor.activePackAccentColor ?? AppTheme.Accent.primary,
                        // Route through the ONE shared handler (audit #3). It dispatches on the
                        // dialog's `.generationIntent` purpose to the intent sink installed below.
                        onSubmit: { result in
                            editor.agentService.submitDialog(dialog, result: result)
                            dismissGenerationDialog()
                        },
                        onComplete: dismissGenerationDialog,
                        onCancel: dismissGenerationDialog
                    )
                    .id(dialog.id)
                    .padding(.bottom, AppTheme.Spacing.sm)
                    // The open question takes the height; the sections above are locked until it is answered.
                    .layoutPriority(1)
                }
                generateBar
                    .layoutPriority(1)
            }
            if isGenerating {
                AppTheme.Background.surfaceColor.opacity(AppTheme.Opacity.prominent)
                GeneratingOverlay(label: generatingLabel, size: .preview)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.Background.surfaceColor)
        .onAppear { synchronizeDuration() }
        .onChange(of: model?.id) { _, _ in dismissGenerationDialog(); synchronizeDuration() }
        .onChange(of: editor.projectModelPreferences) { _, _ in releasePickThatBecamePreferred() }
        .onDisappear { preparationTask?.cancel(); dismissGenerationDialog() }
    }

    private var sourceSection: some View {
        InspectorSection("Source") {
            if let model, supportsTextMode(model), supportsVideoMode(model) {
                InspectorRow(icon: "slider.horizontal.3", label: "Input") {
                    Menu {
                        Button("Video to Music") { mode = .videoToMusic }
                        Button("Text to Music") { mode = .textToMusic }
                    } label: { menuValueLabel(modeLabel(effectiveMode)) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
                    .disabled(isGenerating || genDialog != nil)
                    .reviewAcceptanceProbe("music.input", state: !isGenerating && genDialog == nil, text: modeLabel(effectiveMode))
                }
            }
            if isTextMode {
                InspectorRow(
                    icon: "clock",
                    label: "Duration",
                    labelHelp: "Length of the generated music. It's placed at the playhead, or at the marked range start."
                ) {
                    if let durations = model?.durations, !durations.isEmpty {
                        Menu {
                            ForEach(durations, id: \.self) { duration in
                                Button("\(duration) s") { textDuration = Double(duration) }
                            }
                        } label: { menuValueLabel("\(Int(textDuration)) s") }
                            .menuStyle(.button).buttonStyle(.capsule(.secondary)).menuIndicator(.hidden)
                            .reviewAcceptanceProbe("music.duration", text: String(Int(textDuration)))
                    } else {
                        ScrubbableNumberField(value: textDuration,
                            range: Double(model?.minSeconds ?? 1)...Double(model?.maxSeconds ?? 600),
                            format: "%.0f", valueSuffix: " s", onChanged: { textDuration = $0 }) { textDuration = $0 }
                            .reviewAcceptanceProbe("music.duration", text: String(Int(textDuration)))
                    }
                }
            } else {
                InspectorRow(
                    icon: "film",
                    label: "Video",
                    labelHelp: "Uses the whole timeline by default. Mark a range on the timeline to score only that span."
                ) { valueText(sourceSummary).reviewAcceptanceProbe("music.source", text: sourceSummary) }
                Text("Preparation adds a frozen video preview to Media. Generation starts only after approval.")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        .disabled(isGenerating || genDialog != nil)
    }

    private func modeLabel(_ m: MusicGenerationSubmission.Mode) -> String {
        switch m {
        case .videoToMusic: "Video to Music"
        case .textToMusic: "Text to Music"
        }
    }

    private func menuValueLabel(_ text: String) -> some View {
        HStack(spacing: AppTheme.Spacing.xxs) {
            Text(text)
            Image(systemName: "chevron.up.chevron.down").interfaceFont(size: AppTheme.Typography.metadata)
        }
        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
        .foregroundStyle(AppTheme.Text.tertiaryColor)
        .lineLimit(1)
    }

    private var modelSection: some View {
        InspectorSection("Model") {
            InspectorRow(icon: "music.note", label: "Model") {
                Menu {
                    ForEach(models, id: \.id) { m in
                        Button(m.displayName) { selectedModelId = m.id }
                    }
                    if let model, offersProjectScope {
                        Divider() // app-theme: native-menu-divider
                        ProjectModelScopeMenuSection(
                            editor: editor, modelID: model.id, modelName: model.displayName, task: .music
                        )
                    }
                } label: {
                    HStack(spacing: AppTheme.Spacing.xxs) {
                        Text(model?.displayName ?? "None")
                        Image(systemName: "chevron.up.chevron.down").interfaceFont(size: AppTheme.Typography.metadata)
                    }
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .lineLimit(1)
                }
                .menuStyle(.button).buttonStyle(.capsule(.secondary)).menuIndicator(.hidden).fixedSize().focusable(false)
                .disabled(models.isEmpty || isGenerating || genDialog != nil)
                .reviewAcceptanceProbe("music.model", state: !models.isEmpty && !isGenerating && genDialog == nil, text: model?.id)
            }
        }
    }

    private var promptSection: some View {
        InspectorSection("Direction") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                LabeledTextField(title: "Describe the music", prompt: "Mood, genre, energy, instruments…", text: $prompt,
                    probe: "music.intent", lines: 2...5)
                    .disabled(isGenerating || genDialog != nil)
                // Names the contract: this is intent, not the literal model prompt — NexGenVideo
                // compiles it (translate, context, model dialect) before anything is generated.
                Text("NexGenVideo writes the model prompt from this.")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
        }
    }

    private var generateBar: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            if let banner {
                Text(banner.text)
                    .reviewAcceptanceProbe("music.result", text: banner.text)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(banner.kind == .error ? AppTheme.Status.errorColor : AppTheme.Status.successColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else if genDialog == nil, let guidance = validationNote {
                // Calm guidance, not an error — an empty field is "not ready yet", not a failure.
                Text(guidance)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Button(action: generate) {
                    Text(generateLabel)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.capsule(.prominent, size: .regular))
                .disabled(!canGenerate)
                .reviewAcceptanceProbe("music.prepare", state: canGenerate)

                agentMenu
            }
        }
        .padding(.horizontal, AppTheme.Spacing.lgXl)
        .padding(.vertical, AppTheme.Spacing.md)
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.Border.subtleColor).frame(height: AppTheme.BorderWidth.hairline)
        }
    }

    private func valueText(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
            .foregroundStyle(AppTheme.Text.tertiaryColor)
            .lineLimit(1)
    }

    private func synchronizeDuration() {
        guard let model else { return }
        if let durations = model.durations, !durations.isEmpty {
            if !durations.contains(Int(textDuration.rounded())), let duration = durations.first { textDuration = Double(duration) }
        } else { textDuration = min(max(textDuration, Double(model.minSeconds)), Double(model.maxSeconds)) }
    }

    private func clock(_ frame: Int) -> String {
        let total = Double(frame) / Double(max(1, editor.timeline.fps))
        let m = Int(total) / 60
        let s = Int(total) % 60
        return String(format: "%d:%02d", m, s)
    }

    private var agentMenu: some View {
        Menu {
            Button {
                mode = .videoToMusic
            } label: { Label("Use Timeline Video", systemImage: effectiveMode == .videoToMusic ? "checkmark" : "film") }
            .disabled(isGenerating || genDialog != nil || source == nil || (model.map { !supportsVideoMode($0) } ?? true))
            // A plain item dims reliably; a submenu's own row does not have to follow `disabled`.
            if canGenerate {
                Menu {
                    ForEach(Self.moodMenuOptions, id: \.id) { option in
                        Button(option.label) { openMoodDialog(preselecting: option.id) }
                    }
                } label: { Label("Mood", systemImage: "slider.horizontal.3") }
            } else {
                Button {} label: { Label("Mood", systemImage: "slider.horizontal.3") }
                    .disabled(true)
            }
            Divider() // app-theme: native-menu-divider
            Button {
                editor.agentService.stageTask(.init(title: "Revise Timeline Music", systemImage: "music.note",
                    prompt: "Revise the music for the current timeline according to the supplied instructions. Use existing project tools and obtain any required spend approval.",
                    requiresDirection: true))
            } label: { Label("Revise timeline music…", systemImage: "music.note") }
            .disabled(editor.agentService.isStreaming || editor.agentService.isComposerBlocked)
        } label: {
            ActionMenuLabel(title: "Music Actions")
        }
        .menuStyle(.button)
        .buttonStyle(.capsule(.secondary, size: .regular))
        .menuIndicator(.hidden)
        .disabled(isGenerating || genDialog != nil)
        .reviewAcceptanceProbe("music.actions", state: !isGenerating && genDialog == nil)
        .help("Choose a musical direction or prepare a focused revision.")
    }

    // Mirrors the mood chip ids in makeMusicDialog's "mood" section.
    private static let moodMenuOptions: [(id: String, label: String)] = [
        ("cinematic", "Cinematic"), ("upbeat", "Upbeat"), ("ambient", "Ambient"),
        ("tense", "Tense"), ("lofi", "Lo-fi"),
    ]

    /// Opens the existing shaping dialog with a mood preselected — clicks compose the intent,
    /// never canned prose handed to the agent.
    private func openMoodDialog(preselecting moodId: String) {
        guard canGenerate, let model else { return }
        openGenerationDialog(model: model, selections: ["mood": [moodId]])
    }

    private func generate() {
        banner = nil
        guard canGenerate, let model else { return }
        // Text mode with no direction → enter the generative flow: shape the music with the dialog
        // instead of firing a silent, under-specified render.
        if isTextMode, trimmedPrompt.isEmpty {
            openGenerationDialog(model: model, selections: [:])
            return
        }
        performGenerate(intent: trimmedPrompt.isEmpty ? nil : trimmedPrompt, model: model)
    }

    private func openGenerationDialog(model: AudioModelConfig, selections: [String: Set<String>]) {
        let dialog = Self.makeMusicDialog()
        let inputMode = effectiveMode, selectedSource = source, duration = textDuration
        let timeline = editor.timeline, selectedRange = editor.validSelectedTimelineRange
        let root = editor.workingRoot, generation = editor.openWorkingCopyGeneration, direction = prompt
        banner = nil
        genDialog = dialog
        questionModelID = model.id
        dialogPreselected = selections
        dialogDraft = AgentDialogDraft()
        dialogDraft.direction = prompt
        editor.agentService.onGenerationDialogIntent = .init(dialogID: dialog.id) { intent in
            guard genDialog?.id == dialog.id, self.model?.id == model.id,
                  effectiveMode == inputMode, source == selectedSource, textDuration == duration,
                  editor.workingRoot == root, editor.openWorkingCopyGeneration == generation, prompt == direction,
                  editor.timeline == timeline, editor.validSelectedTimelineRange == selectedRange else {
                banner = .init(text: "The music input changed. Prepare the direction again.", kind: .error)
                return
            }
            let trimmed = intent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            prompt = trimmed
            // Closing the question must not switch the answered request to another model.
            if currentModel?.id != model.id { selectedModelId = model.id }
            performGenerate(intent: trimmed, model: model)
        }
    }

    private func dismissGenerationDialog() {
        if editor.agentService.onGenerationDialogIntent?.dialogID == genDialog?.id {
            editor.agentService.onGenerationDialogIntent = nil
        }
        genDialog = nil
        questionModelID = nil
        dialogPreselected = [:]
        dialogDraft = AgentDialogDraft()
    }

    private static func makeMusicDialog() -> AgentDialog {
        AgentDialog(
            id: UUID().uuidString,
            title: "Shape the music",
            symbol: "music.note",
            intro: "Pick a direction, or type your own — NexGenVideo writes the model prompt.",
            costHint: nil,
            confirmLabel: "Prepare Music",
            textField: AgentDialog.DialogTextField(placeholder: "Anything specific (instruments, reference, mood)…", multiline: false),
            sections: [
                AgentDialog.Section(id: "mood", label: "Mood", kind: .choices(options: [
                    .init(id: "cinematic", label: "Cinematic", symbol: "film"),
                    .init(id: "upbeat", label: "Upbeat", symbol: "bolt.fill"),
                    .init(id: "ambient", label: "Ambient", symbol: "waveform"),
                    .init(id: "tense", label: "Tense", symbol: "exclamationmark.triangle"),
                    .init(id: "lofi", label: "Lo-fi", symbol: "dial.low"),
                    .init(id: "melancholic", label: "Melancholic", symbol: "cloud.rain"),
                ], multiSelect: false)),
                AgentDialog.Section(id: "character", label: "Character", kind: .choices(options: [
                    .init(id: "driving", label: "Driving", symbol: "gauge.high"),
                    .init(id: "sparse", label: "Sparse", symbol: "circle.dotted"),
                    .init(id: "warm", label: "Warm", symbol: "sun.max"),
                    .init(id: "dark", label: "Dark", symbol: "moon.fill"),
                    .init(id: "playful", label: "Playful", symbol: "sparkles"),
                ], multiSelect: true)),
            ],
            purpose: .generationIntent
        )
    }

    /// Build a `GenerationRequest` and hand it to the shared controller (#114). Panel input is intent,
    /// never a raw model prompt: the controller composes it (locked ledger directives merged, engine
    /// linter gated) and drives `MusicGenerationSubmission` — which places the clip on the timeline.
    /// Success/failure/phase flow back through the callbacks and render as the Banner + spinner.
    private func performGenerate(intent: String?, model: AudioModelConfig) {
        guard !isGenerating else { return }
        let source: EditorViewModel.TimelineSpan
        let span: Double
        if isTextMode {
            let frameCount = max(1, Int(textDuration * Double(max(1, editor.timeline.fps))))
            source = .init(startFrame: textPlacementFrame, frameCount: frameCount)
            span = textDuration
        } else {
            guard let videoSource = self.source else {
                banner = .init(text: "Add video in the selected timeline range before preparing music.", kind: .error)
                return
            }
            source = videoSource
            span = spanSeconds
        }
        let mode: MusicGenerationSubmission.Mode = isTextMode ? .textToMusic : .videoToMusic
        if let issue = model.validate(spanSeconds: span) {
            banner = .init(text: issue, kind: .error)
            return
        }

        isGenerating = true
        banner = nil
        generatingLabel = (isTextMode ? MusicGenerationSubmission.Phase.generating : .exporting).label

        let request = GenerationRequest(
            modality: .music, modelId: model.id, intent: intent ?? "",
            durationSeconds: span,
            placement: .timelineAt(startFrame: source.startFrame, spanSeconds: span, actionName: "Add Music"),
            origin: .panel, target: services.target(model.id),
            submission: .music(make: { compiled in
                MusicGenerationSubmission(
                    mode: mode, model: model, prompt: compiled.isEmpty ? nil : compiled,
                    intent: intent, source: source, spanSeconds: span, name: nil)
            }))
        // Composition reads the ledger off the main thread (async); await the outcome and surface a
        // compile/preflight failure (nothing was submitted) as the error Banner.
        let direction = prompt
        let duration = textDuration
        preparationTask = Task { @MainActor in
            await services.awaitModelIndex()
            do {
                let generation = try await GenerationController.prepare(request, editor: editor, preflight: {
                    guard self.model?.id == model.id, self.effectiveMode == mode,
                          self.prompt == direction, self.textDuration == duration,
                          mode != .videoToMusic || self.source == source else {
                        return "The music input, direction, model or duration changed. Prepare the request again."
                    }
                    return nil
                }).get()
                _ = try await GenerationController.prepareReviewPackage(generation, editor: editor, quoteLoader: services.quoteLoader)
                guard try await GenerationReviewSheet.confirm(generation: generation, title: "Review Music", editor: editor, services: services) else {
                    isGenerating = false
                    return
                }
                let outcome = await GenerationController.submitPrepared(generation, editor: editor,
                    musicProgress: .init(onPhase: { generatingLabel = $0.label }, onFinished: { isGenerating = false }),
                    onSuccess: { _ in
                        banner = .init(text: "Music added on an audio track — selected on the timeline.", kind: .success)
                        selectedModelId = nil
                    }, onFailure: { isGenerating = false }, quoteLoader: services.quoteLoader)
                if case .failure(let error) = outcome { throw error }
            } catch {
                isGenerating = false
                banner = .init(text: error.localizedDescription, kind: .error)
            }
        }
    }
}
