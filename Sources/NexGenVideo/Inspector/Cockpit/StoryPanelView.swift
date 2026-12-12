import NexGenEngine
import SwiftUI

// The front of the pipeline (docs/UI_UX_CONCEPT.md §4 "assisted prose"): the Brief as a structured
// surface and the Treatment as reviewable prose. The AI pre-drafts, the user directs — every action
// composes a structured agent command (the engine phases own the writes), so the artifacts stay the
// single source of truth and nothing lives only in chat.

@Observable
final class StoryPanelDrafts {
    var briefDraft = ""
    var treatmentDraft = ""
    var editedMission = ""
    var editedPlatform = ""
    var editedAspect = ""
    var editedMode = ""
    var seededBrief: BriefData?
    var isSeeded = false
    var playbackRange = PlaybackRangeDraft()
}


struct StoryPanelView: View {
    let document: CockpitTab
    @Bindable var drafts: StoryPanelDrafts
    @Environment(EditorViewModel.self) private var editor

    private enum TreatmentState: Equatable {
        case idle, loading
        case loaded(TreatmentData?)
        case failed(CockpitError)
    }

    @State private var treatment: TreatmentState = .idle
    @State private var storyVariants: TreatmentVariants?
    @State private var loadToken = 0

    // Inline-editable structured Brief fields — seeded from `editor.brief` and diffed against it
    // to compose the Apply command (briefEditsCommand), so only changed fields are sent.

    private static let aspectRatioOptions = [
        "16:9", "9:16", "1:1", "4:5", "5:4", "4:3", "3:4", "21:9", "9:21", "other",
    ]
    private var projectModeOptions: [String] {
        editor.declaredProductionContract == .current ? ["generic"] : BriefWriteContract.briefProjectModes
    }

    var body: some View {
        Group {
            if editor.projectState == nil {
                // No pipeline yet → ONE coherent state with the entry point, instead of the
                // brief/treatment fragments each reporting their own flavor of "nothing here".
                CockpitStateView.error(
                    .notInitialized, title: document.rawValue, subject: document == .treatment ? "the treatment" : "the project brief",
                    activePack: InstalledPack.named(editor.activePluginName),
                    startProduction: { editor.startProduction() },
                    isStarting: editor.productionStarting, hasProduction: editor.hasProductionPipeline,
                    retry: { Task { await editor.refreshEngineState() } }
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                            if document == .treatment { treatmentSection(proxy) } else { briefSection }
                        }
                        .padding(.horizontal, AppTheme.Spacing.lg)
                        .padding(.vertical, AppTheme.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(document)
                }
            }
        }
        .task(id: editor.projectURL) { await loadTreatment() }
        .onChange(of: editor.engineStateRevision) { _, _ in
            Task { await loadTreatment() }
        }
        .onChange(of: editor.agentService.pendingDialog?.id) { _, _ in loadStoryVariants() }
        .onChange(of: editor.brief, initial: true) { _, brief in seedBriefEdits(brief) }
    }

    // MARK: - Brief

    @ViewBuilder
    private var briefSection: some View {
        // While the AI drafts or revises the brief, the workspace shows that work instead of offering input.
        let content = PhaseWorkspaceContent.resolve(hasResult: editor.brief != nil || editor.briefUnreadable,
            work: editor.phaseWork(for: "brief"))
        if editor.workspaceFocus != .production { sectionHeader("Brief") }
        if let work = content.workOnResult { PhaseWorkingBanner(work: work) }
        if editor.declaredProductionContract == .current { StorySourceChoiceView() }
        if editor.usesProductionPlanningV2 && editor.declaredPluginBinding?.id == "musicvideo" {
            PlaybackRangeView(draft: drafts.playbackRange)
        }
        if editor.briefUnreadable {
            // A brief EXISTS but can't be read (e.g. legacy schema). Never show the bootstrap
            // prompt here — it would invite drafting over the user's existing brief.
            Label("The brief exists but can't be read (older schema?). Ask the agent to migrate it.",
                  systemImage: "exclamationmark.triangle")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            if content.acceptsDirection {
                promptRow(
                    placeholder: "e.g. migrate the brief to the current schema…",
                    draft: $drafts.briefDraft,
                    phase: "brief",
                    action: "Repair brief",
                    command: { "The project's brief.yaml fails to load. \($0)" }
                )
            }
        } else if let brief = editor.brief {
            if editor.declaredPluginBinding != nil { PatternRecommendationsView() }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
                ForEach(briefGroups(brief)) { group in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        sectionHeader(group.id)
                        ForEach(group.rows) { row in
                            if case .prose(let label, let text) = row, label == group.id {
                                ArtifactDocumentView(text: text, probePrefix: "brief.notes")
                            } else { briefRowView(row) }
                        }
                    }
                }
                if content.acceptsDirection, let apply = briefEditsCommand(against: brief) {
                    applyBriefEditsRow(apply)
                }
            }
            .padding(AppTheme.Spacing.mdLg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
            )
            if content.acceptsDirection {
                promptRow(
                    placeholder: "Direction for the brief…",
                    draft: $drafts.briefDraft,
                    phase: "brief",
                    action: "Update brief",
                    command: { "Update the project brief: \($0). Apply it via the brief phase and show the diff." }
                )
            }
        } else if let work = content.workWithoutResult {
            PhaseWorkingView(work: work)
        } else {
            Text("No brief yet — this is where the project starts.")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            promptRow(
                placeholder: "Describe the video you want…",
                draft: $drafts.briefDraft,
                phase: "brief",
                action: "Draft brief",
                command: { "Draft the project brief from this direction, then walk me through the open choices: \($0)" }
            )
        }
    }

    // MARK: - Brief rows

    /// The brief is what the user approves, so the panel lays out every field the payload carries —
    /// grouped, and skipping what isn't set rather than printing a column of dashes. Rows are built as
    /// data so a group that ends up empty can drop out entirely.
    private enum BriefRow: Identifiable {
        case value(String, String)
        case prose(String, String)
        case editableText(String, Binding<String>)
        case editableMenu(String, Binding<String>, [String])

        var id: String {
            switch self {
            case .value(let label, _), .prose(let label, _),
                 .editableText(let label, _), .editableMenu(let label, _, _):
                return label
            }
        }
    }

    private struct BriefGroup: Identifiable {
        let id: String
        let rows: [BriefRow]
    }

    @ViewBuilder
    private func briefRowView(_ row: BriefRow) -> some View {
        switch row {
        case .value(let label, let value): briefRow(label, value)
        case .prose(let label, let text): proseBlock(label, text)
        case .editableText(let label, let text): editableTextRow(label, text: text)
        case .editableMenu(let label, let selection, let options):
            editableMenuRow(label, selection: selection, options: options)
        }
    }

    private func briefGroups(_ brief: BriefData) -> [BriefGroup] {
        [
            BriefGroup(id: "Creative", rows: creativeRows(brief)),
            BriefGroup(id: "Delivery", rows: deliveryRows(brief)),
            BriefGroup(id: "Production", rows: productionRows(brief)),
            BriefGroup(id: "Budget", rows: budgetRows(brief)),
            BriefGroup(id: "Notes", rows: notesRows(brief)),
        ].filter { !$0.rows.isEmpty }
    }

    private func creativeRows(_ brief: BriefData) -> [BriefRow] {
        var rows: [BriefRow] = []
        Self.add(&rows, "Concept", BriefPresentation.choice(brief.conceptType, other: brief.conceptTypeOther))
        Self.add(&rows, "Medium", BriefPresentation.choice(brief.visualMedium, other: brief.visualMediumOther))
        Self.addProse(&rows, "Medium notes", brief.visualMediumNotes)
        Self.add(&rows, "Tone", BriefPresentation.choices(brief.tone, other: brief.toneOther))
        Self.add(&rows, "References", brief.styleReferences.joined(separator: ", "))
        Self.add(&rows, "Figures", BriefPresentation.choice(brief.figures, other: brief.figuresOther))
        Self.add(&rows, "Figure count", brief.figureCountHint)
        Self.add(&rows, "Lyrics", BriefPresentation.choice(brief.lyricsIntegration, other: brief.lyricsIntegrationOther))
        return rows
    }

    private func deliveryRows(_ brief: BriefData) -> [BriefRow] {
        var rows: [BriefRow] = [.editableText("Mission", missionDisplay)]
        rows.append(.editableText("Platform", $drafts.editedPlatform))
        Self.add(&rows, "Audience", brief.targetAudience)
        rows.append(.editableMenu("Aspect", $drafts.editedAspect, Self.aspectRatioOptions))
        Self.add(&rows, "Length", BriefPresentation.choice(brief.lengthMode))
        Self.add(&rows, "Cut handles", brief.cutHandlesMode.map(BriefPresentation.choice))
        return rows
    }

    private func productionRows(_ brief: BriefData) -> [BriefRow] {
        var rows: [BriefRow] = [.editableMenu("Mode", $drafts.editedMode, projectModeOptions)]
        Self.add(&rows, "Video model", modelName(brief.modelPreference, other: brief.modelPreferenceOther))
        Self.add(&rows, "Frame images", modelName(brief.frameImageModel, other: brief.frameImageModelOther))
        Self.add(&rows, "Reference images", modelName(brief.bibleImageModel, other: brief.frameImageModelOther))
        Self.add(&rows, "Composite images", modelName(brief.compositeImageModel, other: brief.frameImageModelOther))
        Self.add(&rows, "Stems", brief.stemsProvider)
        Self.add(&rows, "Resolution", brief.finalResolution)
        Self.add(&rows, "Preview pass", brief.previewMode.map(BriefPresentation.choice))
        Self.add(&rows, "Chords", brief.enableChordAnalysis.map { $0 ? "On" : "Off" })
        Self.add(&rows, "Text overlays", brief.allowTextOverlays.map { $0 ? "Allowed" : "Not allowed" })
        Self.add(&rows, "Genre cross", brief.allowGenreCrossPatterns.map { $0 ? "Allowed" : "Not allowed" })
        Self.add(&rows, "Director pattern", brief.directorPattern)
        return rows
    }

    private func budgetRows(_ brief: BriefData) -> [BriefRow] {
        var rows: [BriefRow] = []
        // The engine rejects a budget of 0, so 0 here can only mean the payload didn't carry one.
        Self.add(&rows, "Budget", brief.budgetEur > 0 ? Self.euro(brief.budgetEur) : nil)
        return rows
    }

    private func notesRows(_ brief: BriefData) -> [BriefRow] {
        var rows: [BriefRow] = []
        Self.addProse(&rows, "Notes", brief.notes)
        return rows
    }

    private static func add(_ rows: inout [BriefRow], _ label: String, _ value: String?) {
        guard let value = trimmed(value) else { return }
        rows.append(.value(label, value))
    }

    private static func addProse(_ rows: inout [BriefRow], _ label: String, _ value: String?) {
        guard let value = trimmed(value) else { return }
        rows.append(.prose(label, value))
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func euro(_ amount: Double) -> String {
        String(format: amount == amount.rounded() ? "€%.0f" : "€%.2f", amount)
    }

    private func briefRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ComponentSize.briefLabelWidth, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .reviewAcceptanceProbe("brief.row." + label, text: value)
    }

    private func editableTextRow(_ label: String, text: Binding<String>) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ComponentSize.briefLabelWidth, alignment: .leading)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .labelsHidden()
                .reviewAcceptanceProbe("brief.field." + label, text: text.wrappedValue)
        }
    }

    private func editableMenuRow(_ label: String, selection: Binding<String>, options: [String]) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ComponentSize.briefLabelWidth, alignment: .leading)
            Menu {
                ForEach(options, id: \.self) { option in
                    Button(BriefPresentation.choice(option)) { selection.wrappedValue = option }
                }
            } label: {
                HStack(spacing: AppTheme.Spacing.xxs) {
                    Text(menuDisplay(label, value: selection.wrappedValue))
                    Image(systemName: "chevron.up.chevron.down").interfaceFont(size: AppTheme.Typography.metadata)
                }
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            .menuStyle(.button).buttonStyle(.capsule(.secondary)).menuIndicator(.hidden)
            .accessibilityLabel(label + ", " + menuDisplay(label, value: selection.wrappedValue))
            .reviewAcceptanceProbe("brief.menu." + label, text: menuDisplay(label, value: selection.wrappedValue))
            Spacer(minLength: 0)
        }
    }

    private var missionDisplay: Binding<String> {
        Binding(get: {
            BriefPresentation.editingDisplay(drafts.editedMission, other: drafts.seededBrief?.missionOther)
        }, set: { value in
            drafts.editedMission = BriefPresentation.editedValue(value, original: drafts.seededBrief?.mission ?? "",
                other: drafts.seededBrief?.missionOther)
        })
    }

    private func menuDisplay(_ label: String, value: String) -> String {
        if label == "Aspect" {
            return BriefPresentation.choice(value, other: drafts.seededBrief?.aspectRatioOther, display: { $0 }) ?? "—"
        }
        return BriefPresentation.choice(value)
    }

    private func modelName(_ value: String?, other: String?) -> String? {
        BriefPresentation.choice(value, other: other) { id in
            let catalog = ModelCatalog.shared
            let imageID = FrameImageModel(rawValue: id).flatMap(BriefImageModelBinding.catalogModelID)
            let internalID = catalog.internalByLogical[id] ?? imageID ?? id
            if catalog.byId[internalID] != nil { return ModelRegistry.displayName(for: internalID) }
            if id == "per_shot" { return String(localized: "Choose per shot") }
            let identity = ModelKnowledgeStore.shared.identity(endpointID: internalID, displayName: nil, groupKey: nil)
            return [identity.familyName, identity.generation, identity.variantLabel].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func applyBriefEditsRow(_ command: String) -> some View {
        HStack {
            Spacer(minLength: 0)
            Button("Apply changes") {
                editor.agentService.send(controlTurn: Self.applyBriefTurn(command),
                    taskActivity: AgentTurnActivity(title: String(localized: "Apply brief changes"), phase: "brief"))
                editor.agentPanelVisible = true
            }
            .buttonStyle(.capsule(.prominent, size: .regular))
        }
    }

    private func seedBriefEdits(_ brief: BriefData?) {
        guard !drafts.isSeeded || drafts.seededBrief != brief else { return }
        guard !drafts.isSeeded || (drafts.seededBrief.map({ briefEditsCommand(against: $0) == nil }) ?? true) else { return }
        drafts.seededBrief = brief
        drafts.isSeeded = true
        guard let brief else {
            drafts.editedMission = ""; drafts.editedPlatform = ""; drafts.editedAspect = ""; drafts.editedMode = ""
            return
        }
        drafts.editedMission = brief.mission
        drafts.editedPlatform = brief.targetPlatform
        drafts.editedAspect = brief.aspectRatio
        drafts.editedMode = brief.projectMode
    }

    /// One structured command per changed field, folded into a single agent message — the visible,
    /// reviewable diff that replaces free-prose guessing. `nil` when nothing changed.
    private func briefEditsCommand(against brief: BriefData) -> String? {
        var clauses: [String] = []
        if drafts.editedMission != brief.mission { clauses.append("mission → \"\(drafts.editedMission)\"") }
        if drafts.editedPlatform != brief.targetPlatform { clauses.append("target_platform → \"\(drafts.editedPlatform)\"") }
        if drafts.editedAspect != brief.aspectRatio { clauses.append("aspect_ratio → \"\(drafts.editedAspect)\"") }
        if drafts.editedMode != brief.projectMode { clauses.append("project_mode → \"\(drafts.editedMode)\"") }
        guard !clauses.isEmpty else { return nil }
        return "Update the project brief: \(clauses.joined(separator: "; ")). Apply it via the brief phase and show the diff."
    }

    private func proseBlock(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(label.uppercased())
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .foregroundStyle(AppTheme.Text.mutedColor)
            ArtifactDocumentView(text: text)
        }
    }

    // MARK: - Treatment

    @ViewBuilder
    private func treatmentSection(_ proxy: ScrollViewProxy) -> some View {
        if editor.workspaceFocus != .production { sectionHeader("Treatment") }
        switch treatment {
        case .idle, .loading:
            ProgressView().controlSize(.small)
        case .failed(let error):
            CockpitStateView.error(error, title: "Couldn't load the treatment",
                                   subject: "the treatment") { Task { await loadTreatment() } }
        case .loaded(nil):
            if let work = editor.phaseWork(for: "treatment") {
                PhaseWorkingView(work: work)
            } else if let storyVariants {
                storyVariantCards(storyVariants)
                treatmentDraftRow
            } else {
                Text("No treatment yet.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                treatmentDraftRow
            }
        case .loaded(.some(let data)):
            let work = editor.phaseWork(for: "treatment")
            if let work { PhaseWorkingBanner(work: work) }
            treatmentBody(data, proxy: proxy)
            if work == nil {
                promptRow(
                    placeholder: "Revise the treatment…",
                    draft: $drafts.treatmentDraft,
                    phase: "treatment",
                    action: "Revise treatment",
                    command: { "Revise the treatment (a new version, never overwrite): \($0). Then present it for review." }
                )
            }
        }
    }

    private var treatmentDraftRow: some View {
        promptRow(
            placeholder: "Direction for the treatment (optional)…",
            draft: $drafts.treatmentDraft,
            allowEmpty: true,
            phase: "treatment",
            action: "Draft treatment",
            command: { note in
                note.isEmpty
                    ? "Draft the treatment from the brief and analysis, then present it for review."
                    : "Draft the treatment from the brief and analysis. Direction: \(note). Then present it for review."
            }
        )
    }

    private func treatmentBody(_ data: TreatmentData, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let failure = data.reviewFailure {
                Text(failure).interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.warningColor)
            }
            if let review = data.review, !review.findings.isEmpty {
                InspectorSection("\(review.findings.count) open points") {
                    ForEach(review.findings) { finding in
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            MarkdownText(text: finding.text)
                            ForEach(finding.passages) { passage in
                                Button("Go to \(passage.title)") { proxy.scrollTo(passage.blockID, anchor: .top) }
                                    .buttonStyle(InlineActionButtonStyle())
                                    .reviewAcceptanceProbe("treatment.finding.\(finding.id).\(passage.id)", text: passage.title)
                            }
                        }
                    }
                }
                .reviewAcceptanceProbe("treatment.open-points", text: review.findings.map(\.text).joined(separator: "\n"))
            }
            ArtifactDocumentView(text: data.bodyMarkdown, report: data.review, probePrefix: "treatment.document")
                .padding(AppTheme.Spacing.mdLg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline))
                .preference(key: TreatmentDocumentVersionKey.self, value: data.version)
                .reviewAcceptanceProbe("treatment.document", text: data.bodyMarkdown)
        }
    }

    private func storyVariantCards(_ variants: TreatmentVariants) -> some View {
        let dialog = editor.agentService.pendingDialog.flatMap { $0.workflowDecision == .treatmentVariant ? $0 : nil }
        return HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
            ForEach(variants.variants) { variant in
                storyVariantCard(variant, choice: dialog)
            }
        }
    }

    private func storyVariantCard(_ variant: TreatmentVariants.Variant, choice dialog: AgentDialog?) -> some View {
        let choosable = dialog != nil && editor.agentService.submittingDialogID == nil
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(variant.title)
                .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
            variantField("Logline", variant.logline)
            variantField("Approach", variant.approach)
            variantField("Song and lyrics", variant.songUse)
            variantField("Key images", variant.keyImages.map { "• " + $0 }.joined(separator: "\n"))
            Spacer(minLength: AppTheme.Spacing.none)
            if let dialog {
                Button("Choose") { choose(variant, in: dialog) }
                    .buttonStyle(.capsule(.secondary, size: .regular,
                        isSelected: editor.agentService.dialogChoiceSelections[TreatmentVariants.sectionID]?.contains(variant.id) == true))
                    .disabled(!choosable)
                    .reviewAcceptanceProbe("treatment.variant.choose." + variant.id, state: choosable)
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
        .reviewAcceptanceProbe("treatment.variant." + variant.id,
                               text: [variant.title, variant.logline, variant.approach].joined(separator: "\n"))
    }

    private func variantField(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(label.uppercased())
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .foregroundStyle(AppTheme.Text.mutedColor)
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func choose(_ variant: TreatmentVariants.Variant, in dialog: AgentDialog) {
        guard editor.agentService.pendingDialog?.id == dialog.id,
              editor.agentService.submittingDialogID == nil else { return }
        editor.agentService.dialogChoiceSelections[TreatmentVariants.sectionID] = [variant.id]
    }

    // MARK: - Shared bits

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            .tracking(AppTheme.Tracking.wide)
            .foregroundStyle(AppTheme.Text.mutedColor)
    }

    /// Assisted prose: the field sends a structured command; the agent (and the engine phase behind
    /// it) writes the artifact; the panel re-reads it — a draft is a suggestion, never a fait accompli.
    private func promptRow(
        placeholder: String,
        draft: Binding<String>,
        allowEmpty: Bool = false,
        phase: String,
        action: String,
        command: @escaping (String) -> String
    ) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            TextField(placeholder, text: draft)
                .reviewAcceptanceProbe("story.prose.input." + action, text: draft.wrappedValue)
                .textFieldStyle(.roundedBorder)
                .interfaceFont(size: AppTheme.Typography.ui)
                .onSubmit {
                    submit(
                        draft: draft,
                        allowEmpty: allowEmpty,
                        phase: phase,
                        action: action,
                        command: command
                    )
                }
            Button {
                submit(
                    draft: draft,
                    allowEmpty: allowEmpty,
                    phase: phase,
                    action: action,
                    command: command
                )
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .interfaceFont(size: AppTheme.Typography.section)
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .accessibilityLabel(action)
            .reviewAcceptanceProbe("story.prose.action." + action, state: allowEmpty || !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .disabled(!allowEmpty && draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submit(
        draft: Binding<String>,
        allowEmpty: Bool,
        phase: String,
        action: String,
        command: (String) -> String
    ) {
        let text = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmpty || !text.isEmpty else { return }
        let accepted = editor.agentService.send(
            controlTurn: Self.proseTurn(
                command: command(text),
                action: action,
                typedText: text
            ),
            // The phase this prose works on shows its working state while the AI writes it.
            taskActivity: AgentTurnActivity(title: action, phase: phase)
        )
        if accepted { draft.wrappedValue = "" }
        editor.agentPanelVisible = true
    }

    static func applyBriefTurn(_ command: String) -> AgentControlTurn {
        AgentControlTurn(
            command: command,
            selections: [.init(label: "Brief", values: ["Changes applied"])]
        )
    }

    static func proseTurn(
        command: String,
        action: String,
        typedText: String
    ) -> AgentControlTurn {
        AgentControlTurn(
            command: command,
            selections: typedText.isEmpty ? [.init(label: "Action", values: [action])] : [],
            typedText: typedText
        )
    }

    private func loadStoryVariants() {
        storyVariants = editor.workingRoot.flatMap { NativeCockpitReader.dataRoot(of: $0) }
            .flatMap { try? TreatmentVariants.load(dataRoot: $0) }
    }

    private func loadTreatment() async {
        guard let dir = editor.workingRoot else {
            treatment = .failed(.noProject)
            return
        }
        loadToken += 1
        let token = loadToken
        // Silent when already populated: a post-agent-turn refresh must not tear down the view
        // (killing field focus) just to show a spinner.
        if case .loaded = treatment {} else { treatment = .loading }
        let result = await CockpitDataService.treatment(projectDir: dir)
        guard token == loadToken else { return }
        loadStoryVariants()
        switch result {
        case .success(let data): treatment = .loaded(data)
        case .failure(let error): treatment = .failed(error)
        }
    }
}
