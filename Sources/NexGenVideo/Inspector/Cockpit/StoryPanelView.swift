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
    var editedMission = BriefPresentation.MissionDraft.own("")
    var editedPlatform = ""
    var editedAspect = ""
    var editedMode = ""
    var seededBrief: BriefData?
    var isSeeded = false
    private(set) var sentEdits: SentEdits?
    var playbackRange = PlaybackRangeDraft()
    /// The treatment document on screen; nil while the Treatment workspace is closed.
    var shownTreatment: ShownTreatment?
    /// The Script on screen; nil while the Script workspace is closed.
    var shownScript: ShownScript?

    /// The Brief fields the form edits, each on its own.
    struct BriefFields: Equatable {
        var mission = BriefPresentation.MissionDraft.own("")
        var platform = ""
        var aspect = ""
        var mode = ""

        /// These fields where they differ from `base`, and `current` everywhere else.
        func edits(since base: Self, on current: Self) -> Self {
            var merged = current
            if mission != base.mission { merged.mission = mission }
            if platform != base.platform { merged.platform = platform }
            if aspect != base.aspect { merged.aspect = aspect }
            if mode != base.mode { merged.mode = mode }
            return merged
        }
    }

    /// Brief edits the agent is applying. What it left out returns to the form when its turn ends.
    struct SentEdits: Equatable {
        let fields: BriefFields
        let base: BriefFields
    }

    var fields: BriefFields {
        get { BriefFields(mission: editedMission, platform: editedPlatform, aspect: editedAspect, mode: editedMode) }
        set {
            editedMission = newValue.mission; editedPlatform = newValue.platform
            editedAspect = newValue.aspect; editedMode = newValue.mode
        }
    }

    /// Moves the form to a newer Brief: untouched fields follow it, edited ones stay the user's.
    func rebase(onto brief: BriefData) {
        let current = BriefFields(brief)
        fields = isSeeded ? seededBrief.map { fields.edits(since: BriefFields($0), on: current) } ?? current : current
        seededBrief = brief
        isSeeded = true
    }

    /// Hands the form's edits to the agent. Fields of an earlier order that are not settled yet stay with them.
    func send(brief: BriefData) {
        rebase(onto: brief)
        let current = BriefFields(brief)
        sentEdits = SentEdits(fields: fields.edits(since: current, on: openSentFields(on: current) ?? current), base: current)
        discard(brief: brief)
    }

    func settleSentEdits(brief: BriefData?) {
        guard let brief, let open = openSentFields(on: BriefFields(brief)) else { return }
        sentEdits = nil
        rebase(onto: brief)
        // A newer edit in the form goes first.
        fields = fields.edits(since: BriefFields(brief), on: open)
    }

    /// The Brief with every sent field the agent has not written yet; nil when nothing was sent.
    private func openSentFields(on current: BriefFields) -> BriefFields? {
        sentEdits.map { current.edits(since: $0.base, on: $0.fields) }
    }

    /// Whether an edit the agent received is still missing in this Brief.
    func awaitsSentEdits(in brief: BriefData) -> Bool {
        let current = BriefFields(brief)
        return openSentFields(on: current).map { $0 != current } ?? false
    }

    struct ShownTreatment: Equatable {
        /// Nil until a treatment is read.
        let version: Int?
    }

    struct ShownScript: Equatable {
        /// Nil until a Script is read.
        let sha256: String?
    }
}

extension EditorViewModel {
    /// Approval counts for the document the user sees, not for a newer one that is still being read.
    func shownDocumentBlock(phase: String) -> String? {
        guard phase == "treatment" || phase == "script",
              let root = workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        if phase == "script" { return shownScriptBlock(dataRoot: root) }
        guard let shown = storyPanelDrafts.shownTreatment else { return nil }
        guard let versions = try? TreatmentStore.checkedVersions(dataRoot: root) else {
            return String(localized: "The treatment can't be read. Reload it, then approve.")
        }
        guard let current = versions.last, shown.version != current else { return nil }
        return String(localized: "A newer treatment is still opening. Read it, then approve.")
    }

    private func shownScriptBlock(dataRoot: URL) -> String? {
        guard let shown = storyPanelDrafts.shownScript,
              FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(ScriptV1.currentPath).path) else { return nil }
        guard let url = try? ProjectLocalFile.resolve(ScriptV1.currentPath, dataRoot: dataRoot),
              let current = try? FileDigest.sha256(of: url) else {
            return String(localized: "The Script can't be read. Reload it, then approve.")
        }
        return shown.sha256 == current ? nil : String(localized: "A newer Script is still opening. Read it, then approve.")
    }

    func requireShownDocument(phase: String) throws {
        if let block = shownDocumentBlock(phase: phase) { throw GateBlocked(block) }
    }

    /// What the user approves with this click. Reads the files before it compares the screen, so no change falls between the two.
    func reviewedContents(phase: String) throws -> [String: String] {
        guard let root = workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { throw NativeGateWriter.WriteError.notInitialized }
        let contents = Result { try PhaseArtifactReadState.contents(phase: phase, dataRoot: root) }
        try requireShownDocument(phase: phase)
        return try contents.mapError { GateBlocked(PhaseReadFailure($0).message) }.get()
    }
}


struct StoryPanelView: View {
    let document: CockpitTab
    @Bindable var drafts: StoryPanelDrafts
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var interfaceScale

    private enum TreatmentState: Equatable {
        case idle, loading
        case loaded(TreatmentData?)
        case failed(CockpitError)
    }

    @State private var treatment: TreatmentState = .idle
    @State private var storyVariants: TreatmentVariants?
    @State private var treatmentPath: PipelineAgentHarness.TreatmentCreationPath?
    @State private var treatmentPathError: String?
    @State private var treatmentPathReadError: CockpitError?
    @State private var expandedStoryVariants: Set<String> = []
    @State private var expandedBriefGroups: Set<String> = []
    @State private var materials = TreatmentMaterials()
    @State private var expandedTreatmentVersion: Int?
    @State private var loadToken = 0

    // Inline-editable structured Brief fields — seeded from `editor.brief` and diffed against it
    // to compose the Apply command (StoryPanelDrafts.command), so only changed fields are sent.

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
                ScrollView {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                        if document == .treatment { treatmentSection } else { briefSection }
                    }
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.vertical, AppTheme.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(document)
            }
        }
        .task(id: editor.projectURL) { await loadTreatment() }
        .onChange(of: editor.engineStateRevision) { _, _ in
            Task { await loadTreatment() }
        }
        .onChange(of: editor.agentService.pendingDialog?.id) { _, _ in loadStoryVariants() }
        .onChange(of: editor.brief, initial: true) { _, brief in seedBriefEdits(brief) }
        .onChange(of: shownTreatment, initial: true) { _, shown in drafts.shownTreatment = shown }
        .onDisappear { drafts.shownTreatment = nil }
    }

    private var shownTreatment: StoryPanelDrafts.ShownTreatment? {
        guard document == .treatment, editor.projectState != nil else { return nil }
        if case .loaded(let data) = treatment { return .init(version: data?.version) }
        return .init(version: nil)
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
            let message = "The saved Brief cannot be read. Use Repair to recover it before continuing."
            Label(message, systemImage: "exclamationmark.triangle")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .reviewAcceptanceProbe("production.phase.empty", text: message)
        } else if let brief = editor.brief {
            let groups = briefGroups(brief)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
                // What the video is and where it goes stay open; production detail and notes sit behind disclosure (#1339).
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: AppTheme.Spacing.lgXl) { briefColumns(groups) }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) { briefColumns(groups) }
                }
                let collapsed = groups.filter { Self.collapsedGroups.contains($0.id) }
                if !collapsed.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: AppTheme.Spacing.lgXl) { collapsedBriefGroups(collapsed) }
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) { collapsedBriefGroups(collapsed) }
                    }
                }
            }
            .padding(AppTheme.Spacing.mdLg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppTheme.Radius.md).fill(AppTheme.Background.raisedColor))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
            )
            if editor.declaredPluginBinding != nil { PatternRecommendationsView() }
        } else if let work = content.workWithoutResult {
            PhaseWorkingView(work: work)
        } else {
            let phase = editor.projectState?.phases.first { $0.phase == "brief" }
            let message = PhaseStartPresentation.emptyBrief(status: phase.map {
                editor.phasePresentation(of: $0, current: editor.projectState?.nextPhaseName)
            })
            Text(message)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .reviewAcceptanceProbe("production.phase.empty", text: message)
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

    private static let collapsedGroups: Set<String> = ["Production", "Notes"]
    private static let trailingGroups: Set<String> = ["Delivery", "Budget"]

    @ViewBuilder
    private func briefColumns(_ groups: [BriefGroup]) -> some View {
        let open = groups.filter { !Self.collapsedGroups.contains($0.id) }
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            ForEach(open.filter { !Self.trailingGroups.contains($0.id) }) { group in briefGroupView(group) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.mdLg) {
            ForEach(open.filter { Self.trailingGroups.contains($0.id) }) { group in briefGroupView(group) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The fixed ideal width decides between columns and a stack, so opening a group never moves the other one.
    private func collapsedBriefGroups(_ groups: [BriefGroup]) -> some View {
        ForEach(groups) { group in
            DisclosureSection(group.id, probe: "brief.\(group.id.lowercased()).open", isExpanded: briefGroupExpanded(group.id)) {
                briefGroupRows(group)
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .frame(idealWidth: AppTheme.ComponentSize.briefGroupMinWidth * interfaceScale, maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func briefGroupExpanded(_ id: String) -> Binding<Bool> {
        Binding(get: { expandedBriefGroups.contains(id) },
                set: { if $0 { expandedBriefGroups.insert(id) } else { expandedBriefGroups.remove(id) } })
    }

    private func briefGroupView(_ group: BriefGroup) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            sectionHeader(group.id)
            briefGroupRows(group)
        }
    }

    @ViewBuilder
    private func briefGroupRows(_ group: BriefGroup) -> some View {
        ForEach(group.rows) { row in
            if case .prose(let label, let text) = row, label == group.id {
                ArtifactDocumentView(text: text, probePrefix: "brief.notes")
            } else { briefRowView(row) }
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
        Self.add(&rows, "Extra footage", brief.cutHandlesMode.map(BriefPresentation.choice))
        return rows
    }

    private func productionRows(_ brief: BriefData) -> [BriefRow] {
        var rows: [BriefRow] = [.editableMenu("Mode", $drafts.editedMode, projectModeOptions)]
        func catalogName(_ value: String?) -> String? {
            value.map { value in
                let models = ImageModelConfig.allModels
                return BriefImageModelBinding.catalogMatch(value, in: models).model?.displayName
                    ?? BriefImageModelBinding.readableName(of: value, in: models)
            }
        }
        Self.add(&rows, "Frame images", modelName(brief.frameImageModel, other: catalogName(brief.frameImageModelOther)))
        Self.add(&rows, "Reference images", modelName(brief.bibleImageModel, other: catalogName(brief.bibleImageModelOther)))
        Self.add(&rows, "Resolution", brief.finalResolution)
        Self.add(&rows, "Text overlays", brief.allowTextOverlays.map { $0 ? "Allowed" : "Not allowed" })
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
            // Editable in place, shown in the same plain style as every other value.
            TextField(label, text: text)
                .textFieldStyle(.plain)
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
            BriefPresentation.missionDisplay(drafts.editedMission)
        }, set: { value in
            drafts.editedMission = BriefPresentation.editedMission(value, current: drafts.editedMission)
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
            return BriefImageModelBinding.readableName(of: internalID, in: [])
        }
    }

    private func seedBriefEdits(_ brief: BriefData?) {
        guard !drafts.isSeeded || drafts.seededBrief != brief else { return }
        guard let brief else {
            // A Brief that cannot be read for a moment does not take the user's edits along.
            guard !drafts.isSeeded || (drafts.seededBrief.map({ drafts.command(against: $0) == nil }) ?? true) else { return }
            drafts.seededBrief = nil
            drafts.isSeeded = true
            drafts.fields = .init()
            return
        }
        drafts.rebase(onto: brief)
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
    private var treatmentSection: some View {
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
            } else if let treatmentPathReadError {
                CockpitStateView.error(treatmentPathReadError, title: "Couldn't load the treatment",
                                       subject: "the treatment") { Task { await loadTreatment() } }
            } else if let storyVariants {
                storyVariantCards(storyVariants)
            } else {
                emptyTreatment
            }
        case .loaded(.some(let data)):
            let work = editor.phaseWork(for: "treatment")
            if let work { PhaseWorkingBanner(work: work) }
            treatmentBody(data)
        }
    }

    /// The recorded path stays visible until the first treatment exists, with the way to hand the writing to the AI.
    private var emptyTreatment: some View {
        let message = Self.emptyTreatmentText(treatmentPath)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(message)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .reviewAcceptanceProbe("treatment.path", text: message)
            if editor.projectState?.nextPhaseName == "treatment", treatmentPath != .agentProposal {
                Button("Let AI Write It", action: letAIWriteTreatment)
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .disabled(!canLetAIWriteTreatment)
                    .help(editor.agentService.newWorkBlockReason ?? "")
                    .reviewAcceptanceProbe("treatment.path.agent", state: canLetAIWriteTreatment)
            }
            if let treatmentPathError {
                Text(treatmentPathError)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
    }

    static func emptyTreatmentText(_ path: PipelineAgentHarness.TreatmentCreationPath?) -> String {
        switch path {
        case .agentProposal: String(localized: "No treatment yet. The AI writes it.")
        case .userSupplied: String(localized: "No treatment yet. You write it.")
        case .custom, nil: String(localized: "No treatment yet.")
        }
    }

    private var canLetAIWriteTreatment: Bool { editor.agentService.newWorkBlockReason == nil }

    private func letAIWriteTreatment() {
        do {
            try editor.pipelineAgentHarness.chooseAgentTreatment(editor: editor)
            treatmentPathError = nil
            loadStoryVariants()
            editor.continueProductionPhase("treatment")
        } catch { treatmentPathError = error.localizedDescription }
    }

    private func treatmentBody(_ data: TreatmentData) -> some View {
        let bibleCast = castImages
        return TreatmentSummaryView(data: data, materials: materials,
                                    cast: bibleCast.isEmpty ? materials.confirmedCast : bibleCast,
                                    expandedVersion: $expandedTreatmentVersion)
    }

    /// The character and ensemble sheets that already exist, one per member, named as in the Bible.
    private var castImages: [ProductionImage] {
        guard let bible = editor.bible, let home = editor.workingRoot,
              let root = NativeCockpitReader.dataRoot(of: home) else { return [] }
        let members: [(BibleEntityKind, any BiblePanelEntity)] =
            bible.characters.map { (BibleEntityKind.character, $0 as any BiblePanelEntity) }
            + bible.ensembles.map { (BibleEntityKind.ensemble, $0 as any BiblePanelEntity) }
        return members.compactMap { kind, entity in
            guard let sheet = entity.sheets.first else { return nil }
            let image = ProductionImage.bibleSheet(sheet, entity: entity, reference: .init(kind: kind, id: entity.id),
                                                   home: home, root: root)
            return ProductionImage(id: image.id, home: home, root: root, path: image.path,
                                   title: entity.name.isEmpty ? entity.id : entity.name, group: image.group, object: image.object)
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
            let expanded = expandedStoryVariants.contains(variant.id)
            ForEach(Array(TreatmentVariantCardLayout.fields(variant, expanded: expanded).enumerated()), id: \.offset) { _, field in
                variantCardField(field)
            }
            if TreatmentVariantCardLayout.hasMore(variant) {
                Button(PromptTextBlock.toggleTitle(expanded: expanded)) {
                    if expanded { expandedStoryVariants.remove(variant.id) } else { expandedStoryVariants.insert(variant.id) }
                }
                .buttonStyle(InlineActionButtonStyle())
            }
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

    @ViewBuilder
    private func variantCardField(_ field: TreatmentVariantCardLayout.Field) -> some View {
        switch field {
        case .logline(let logline):
            Text(logline)
                .interfaceFont(size: AppTheme.Typography.reading)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineSpacing(AppTheme.Typography.readingLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .keyImages(let images):
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                variantLabel("Key images")
                ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                    Text(image)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(image)
                }
            }
        case .approach(let approach, let lineLimit):
            variantField("Approach", approach, lineLimit: lineLimit)
        case .songUse(let songUse):
            variantField("Song and lyrics", songUse, lineLimit: nil)
        }
    }

    private func variantLabel(_ label: String) -> some View {
        Text(label.uppercased())
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            .tracking(AppTheme.Tracking.wide)
            .foregroundStyle(AppTheme.Text.mutedColor)
    }

    private func variantField(_ label: String, _ value: String, lineLimit: Int?) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            variantLabel(label)
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func choose(_ variant: TreatmentVariants.Variant, in dialog: AgentDialog) {
        guard editor.agentService.pendingDialog?.id == dialog.id,
              editor.agentService.submittingDialogID == nil else { return }
        editor.agentService.chooseDialogOption(variant.id, in: TreatmentVariants.sectionID)
    }

    // MARK: - Shared bits

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            .tracking(AppTheme.Tracking.wide)
            .foregroundStyle(AppTheme.Text.mutedColor)
            .accessibilityAddTraits(.isHeader)
    }

    /// Assisted prose: the field sends a structured command; the agent (and the engine phase behind
    /// it) writes the artifact; the panel re-reads it — a draft is a suggestion, never a fait accompli.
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
        let root = editor.workingRoot.flatMap { NativeCockpitReader.dataRoot(of: $0) }
        var loaded: TreatmentVariants?
        var path: PipelineAgentHarness.TreatmentCreationPath?
        treatmentPathReadError = nil
        if let root {
            do {
                loaded = try TreatmentVariants.load(dataRoot: root)
                path = try editor.pipelineAgentHarness.openTreatmentPath(dataRoot: root)
            } catch {
                // A read error never offers the choice of the author again.
                treatmentPathReadError = .decode(String(localized: "Couldn't read the story variants or who writes the treatment."))
            }
        }
        if loaded != storyVariants { expandedStoryVariants = [] }
        storyVariants = loaded
        treatmentPath = path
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
        if materials.home != dir { materials = TreatmentMaterials() }
        // The current version shows at once; song and images follow without holding it back.
        switch result {
        case .success(let data): treatment = .loaded(data)
        case .failure(let error): treatment = .failed(error)
        }
        guard (try? result.get()) != nil else { return }
        let loaded = await Task.detached(priority: .utility) { await TreatmentMaterials.load(home: dir) }.value
        guard token == loadToken else { return }
        materials = loaded
    }
}

/// The Treatment step: premise, song spine and section list, cast and look; the prose behind "Full treatment".
struct TreatmentSummaryView: View {
    let data: TreatmentData
    let materials: TreatmentMaterials
    let cast: [ProductionImage]
    @Binding var expandedVersion: Int?
    @State private var treatmentWidth: CGFloat = 0

    var body: some View {
        let summary = TreatmentSummary.make(treatment: data, sections: materials.analysis?.sections ?? [],
                                            designNotes: materials.designNotes)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            if let failure = data.reviewFailure {
                Text(failure).interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            if let premise = summary.premise {
                Text(premise)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: AppTheme.ComponentSize.treatmentReadingMaxWidth, alignment: .leading)
                    .reviewAcceptanceProbe("treatment.premise", text: premise)
            }
            if let analysis = materials.analysis, SongSpineView.shows(analysis) {
                SongSpineView(analysis: analysis, waveform: materials.waveform, probe: "treatment.spine")
            }
            treatmentColumns(data, summary: summary, cast: cast)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { treatmentWidth = $0 }
        .preference(key: TreatmentDocumentVersionKey.self, value: data.version)
        .reviewAcceptanceProbe("treatment.document", text: data.bodyMarkdown)
    }

    @ViewBuilder
    private func treatmentColumns(_ data: TreatmentData, summary: TreatmentSummary, cast: [ProductionImage]) -> some View {
        let hasMedia = !cast.isEmpty || summary.look != nil || !materials.lookImages.isEmpty
        let side = AppTheme.ComponentSize.treatmentMediaColumnWidth
        if hasMedia && treatmentWidth >= side + AppTheme.Spacing.xl + AppTheme.ComponentSize.treatmentStoryColumnMinWidth {
            HStack(alignment: .top, spacing: AppTheme.Spacing.xl) {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                    storyList(summary)
                    fullTreatment(data)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                mediaColumn(summary: summary, cast: cast).frame(width: side, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                storyList(summary)
                if hasMedia { mediaColumn(summary: summary, cast: cast) }
                fullTreatment(data)
            }
        }
    }

    @ViewBuilder
    private func storyList(_ summary: TreatmentSummary) -> some View {
        if !summary.rows.isEmpty {
            InspectorSection("Story") {
                StructureHierarchyList(
                    sections: summary.rows.map {
                        AnalysisSurfaceData.HierarchySection(id: $0.section.index, section: $0.section, segments: [])
                    },
                    beatLines: Dictionary(summary.rows.map { ($0.section.index, $0.beat ?? "") }, uniquingKeysWith: { first, _ in first }),
                    probePrefix: "treatment.section")
            }
        }
    }

    private func fullTreatment(_ data: TreatmentData) -> some View {
        DisclosureSection("Full treatment", probe: "treatment.full", isExpanded: Binding(
            get: { expandedVersion == data.version },
            set: { expandedVersion = $0 ? data.version : nil })) {
            MarkdownDocumentView(text: data.bodyMarkdown, lead: data.premise,
                                 report: data.review ?? TreatmentReviewData(),
                                 sections: materials.analysis?.sections ?? [], probePrefix: "treatment.document",
                                 stripsInternalMarkers: true)
        }
    }

    private func mediaColumn(summary: TreatmentSummary, cast: [ProductionImage]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            if !cast.isEmpty {
                InspectorSection("Cast") { thumbnailGrid(cast, showsLabels: true) }
            }
            if summary.look != nil || !materials.lookImages.isEmpty {
                InspectorSection("Look") {
                    if !materials.lookImages.isEmpty { thumbnailGrid(materials.lookImages, showsLabels: false) }
                    if let look = summary.look {
                        Text(look)
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .reviewAcceptanceProbe("treatment.look", text: look)
                    }
                }
            }
        }
    }

    private func thumbnailGrid(_ images: [ProductionImage], showsLabels: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.md, alignment: .top), count: 3),
                  alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(images) { image in
                ProductionImageThumbnail(image: image, images: images, backLabel: "Treatment",
                                         probe: "treatment.image." + image.id, fitsColumn: true, showsLabel: showsLabels)
            }
        }
    }
}

/// What the Treatment shows beside its text: the approved song analysis and the Production Design references.
struct TreatmentMaterials: Equatable, Sendable {
    var home: URL?
    var analysis: AnalysisSurfaceData?
    var waveform: [Float]?
    var lookImages: [ProductionImage] = []
    var designNotes: String?
    /// Character images the user confirmed before the Bible exists, one per identity.
    var confirmedCast: [ProductionImage] = []

    static func load(home: URL) async -> Self {
        var value = Self(home: home)
        guard let root = NativeCockpitReader.dataRoot(of: home) else { return value }
        value.confirmedCast = confirmedCharacters(home: home, root: root)
        if let verified = TreatmentDocumentReader.verifiedAnalysis(dataRoot: root) {
            value.analysis = verified.analysis
            value.waveform = await MediaVisualCache.loadOrGenerateWaveform(
                url: verified.source, expectedSourceSHA256: verified.analysis.songSHA256)
        }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.productionDesignFile).path),
              let url = try? ProjectLocalFile.resolve(PipelineLayout.productionDesignFile, dataRoot: root),
              let design = try? YAMLCoding.decode(ProductionDesign.self, from: url) else { return value }
        value.designNotes = design.visualMediumNotes
        let references = design.refs.enumerated().map { ("Reference \($0.offset + 1)", $0.element.path) }
            + (design.lightingAnchor.isEmpty ? [] : [("Lighting anchor", design.lightingAnchor)])
        value.lookImages = references.enumerated().map { index, reference in
            ProductionImage(id: "production-design.\(index)", home: home, root: root, path: reference.1,
                            title: reference.0, group: "production_design")
        }
        return value
    }

    private static func confirmedCharacters(home: URL, root: URL) -> [ProductionImage] {
        guard let manifest = try? ConfirmedIdentityAssetStoreV1.load(dataRoot: root) else { return [] }
        let current = manifest.entries.values
            .filter { $0.role == .character && (try? ConfirmedIdentityAssetStoreV1.isCurrent($0.path, dataRoot: root)) == true }
            .sorted { ($0.identityName, $0.path) < ($1.identityName, $1.path) }
        var seen = Set<String>()
        return current.compactMap { entry in
            guard seen.insert(entry.identitySlug).inserted else { return nil }
            return ProductionImage(id: "identity." + entry.identitySlug, home: home, root: root, path: entry.path,
                                   title: entry.identityName, group: "confirmed_identity", sha256: entry.sha256)
        }
    }
}

extension StoryPanelDrafts {
    func unappliedCommand(against brief: BriefData) -> String? {
        guard isSeeded, let seeded = seededBrief else { return nil }
        return Self.command(for: fields.edits(since: BriefFields(seeded), on: BriefFields(brief)), against: brief)
    }

    func command(against brief: BriefData) -> String? { Self.command(for: fields, against: brief) }

    private static func command(for fields: BriefFields, against brief: BriefData) -> String? {
        var clauses: [String] = []
        for edit in BriefPresentation.missionEdits(fields.mission, mission: brief.mission, other: brief.missionOther) {
            clauses.append("\(edit.field) → \"\(edit.value)\"")
        }
        if fields.platform != brief.targetPlatform { clauses.append("target_platform → \"\(fields.platform)\"") }
        if fields.aspect != brief.aspectRatio { clauses.append("aspect_ratio → \"\(fields.aspect)\"") }
        if fields.mode != brief.projectMode { clauses.append("project_mode → \"\(fields.mode)\"") }
        guard !clauses.isEmpty else { return nil }
        return "Update the project brief: \(clauses.joined(separator: "; ")). Apply it via the brief phase and show the diff."
    }

    func discard(brief: BriefData) {
        fields = BriefFields(brief)
        seededBrief = brief
    }
}

private extension StoryPanelDrafts.BriefFields {
    init(_ brief: BriefData) {
        self.init(mission: BriefPresentation.missionDraft(brief.mission, other: brief.missionOther),
            platform: brief.targetPlatform, aspect: brief.aspectRatio, mode: brief.projectMode)
    }
}

/// Treatment variant card fields in reading order: logline lead, key images, approach, then song use once expanded.
enum TreatmentVariantCardLayout {
    enum Field: Equatable {
        case logline(String)
        case keyImages([String])
        case approach(String, lineLimit: Int?)
        case songUse(String)
    }

    static func fields(_ variant: TreatmentVariants.Variant, expanded: Bool) -> [Field] {
        var fields: [Field] = []
        if !variant.logline.isEmpty { fields.append(.logline(variant.logline)) }
        let images = variant.keyImages.filter { !$0.isEmpty }
        if !images.isEmpty { fields.append(.keyImages(images)) }
        if !variant.approach.isEmpty {
            fields.append(.approach(variant.approach, lineLimit: PromptTextBlock.lineLimit(expanded: expanded)))
        }
        if expanded, let songUse = variant.songUse { fields.append(.songUse(songUse)) }
        return fields
    }

    static func hasMore(_ variant: TreatmentVariants.Variant) -> Bool {
        !variant.approach.isEmpty || variant.songUse != nil
    }
}
