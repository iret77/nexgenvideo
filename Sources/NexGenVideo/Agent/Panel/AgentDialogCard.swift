import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum AgentDialogFocusTarget: Hashable {
    case choice(String)
    case toggle(String)
    case custom(String)
    case direction
    case filePicker
    case primaryAction
}

/// Presenter-agnostic docked dialog card with explicit submit, complete, and cancel actions.
struct AgentDialogCard: View {
    let dialog: AgentDialog
    /// Seeds a section's initial selection (e.g. a mood chosen from a menu before the dialog opens).
    var preselected: [String: Set<String>] = [:]
    /// When bound (agent panel with canvas projection, #124), choice selection lives OUTSIDE the card
    /// so a click on a projected timeline range and a chip tap stay in sync. Nil ⇒ the card owns its
    /// own selection (Music-tab and any non-projected use — unchanged behavior).
    var externalSelections: Binding<[String: Set<String>]>? = nil
    var externalDraft: Binding<AgentDialogDraft>? = nil
    /// The active pack's brand accent, used to make a `fileIntake` well recognizably the pack's own
    /// (the upload step everything downstream depends on). Defaults to the host accent.
    var accent: Color = AppTheme.Accent.primary
    /// Media-library assets the user can pick from within a `fileIntake` card, in addition to drop and
    /// the native picker (#254 stage 2). The card filters these to the intake's accept types and routes
    /// a tap through the SAME `pickedFiles` path as drop/choose — no second import logic.
    var libraryAssets: [MediaAsset] = []
    /// A library asset assigned by an earlier workflow card must not be offered under another role.
    var libraryAssetRoles: [String: String] = [:]
    var libraryPickerState: MediaPickerState?
    var onRevealLibraryAsset: ((MediaAsset) -> Void)?
    var submissionError: String?
    var isSubmitting = false
    let onSubmit: (AgentDialogResult) -> Void
    let onComplete: () -> Void
    let onCancel: () -> Void

    @Environment(\.generationDecisionMaximumHeight) private var availableHeight
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var localChoiceSelections: [String: Set<String>] = [:]
    @State private var localDraft = AgentDialogDraft()
    @State private var isDropTargeted = false
    @State private var allModelsExpanded = false
    @State private var modelSearch = ""
    @State private var collapsedModelFamilies: Set<String> = []
    @State private var sourceOperationID = UUID()
    @FocusState private var focusedControl: AgentDialogFocusTarget?

    private var choiceSelections: [String: Set<String>] {
        get { externalSelections?.wrappedValue ?? localChoiceSelections }
        nonmutating set {
            if let externalSelections { externalSelections.wrappedValue = newValue }
            else { localChoiceSelections = newValue }
        }
    }

    private var draftBinding: Binding<AgentDialogDraft> { externalDraft ?? $localDraft }

    private var direction: String {
        get { draftBinding.wrappedValue.direction }
        nonmutating set { draftBinding.wrappedValue.direction = newValue }
    }

    private var toggleStates: [String: Bool] {
        get { draftBinding.wrappedValue.toggles }
        nonmutating set { draftBinding.wrappedValue.toggles = newValue }
    }

    private var customText: [String: String] {
        get { draftBinding.wrappedValue.customValues }
        nonmutating set { draftBinding.wrappedValue.customValues = newValue }
    }

    private var pickedFiles: [URL] {
        get { draftBinding.wrappedValue.fileURLs }
        nonmutating set { draftBinding.wrappedValue.fileURLs = newValue }
    }

    private var directionInput: Binding<String> {
        Binding(get: { direction }, set: { value in
            guard !isSubmitting else { return }
            var draft = draftBinding.wrappedValue
            guard value != draft.direction else { return }
            if dialog.purpose == .workflowIntake, dialog.fileIntake?.attachAs == "script" {
                sourceOperationID = UUID()
                draft.fileURLs = []
            }
            draft.direction = value
            draftBinding.wrappedValue = draft
        })
    }

    var body: some View {
        // In the dock a long title or footer grows the card instead of taking the answers' room; the dock scrolls to the rest.
        GenerationBatchDecisionLayout(
            maximumHeight: max(AppTheme.Spacing.none,
                (availableHeight ?? AppTheme.ComponentSize.agentDecisionMaxHeight * interfaceScale)
                    - AppTheme.Spacing.md - AppTheme.Spacing.md),
            minimumBodyHeight: AppTheme.ComponentSize.productionDecisionSummaryMinHeight * interfaceScale,
            spacing: AppTheme.Spacing.smMd,
            fillsMaximumHeight: availableHeight == nil,
            hasExplicitHeightLimit: availableHeight == nil
        ) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                header
                if let summary = dialog.generatedImageQuestion?.reviewSummary { imageStatus(summary, probe: "summary") }
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            SteadyWidthScrollView {
                decisionBody
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppTheme.Spacing.md)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let selected = dialog.generatedImageQuestion?.selectionSummary(choiceSelections[GeneratedImageQuestion.selectionKey] ?? []) {
                    imageStatus(selected, probe: "selected")
                }
                footerRow
            }
            .padding(.horizontal, AppTheme.Spacing.md)
        }
        .padding(.vertical, AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .fill(AppTheme.Background.raisedColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                .strokeBorder(isDropTargeted ? accent : frameTint.opacity(AppTheme.Opacity.medium),
                              lineWidth: isDropTargeted ? AppTheme.BorderWidth.medium : AppTheme.BorderWidth.thin)
        )
        .padding(.horizontal, AppTheme.Spacing.mdLg)
        // A file-intake dialog accepts a drop anywhere on the card (a big, forgiving target) — a leaf
        // drop, not shadowed by any parent .onDrop. Non-file dialogs take no drop (isTargeted nil).
        .onDrop(of: [.fileURL],
                isTargeted: dialog.fileIntake != nil ? $isDropTargeted : nil,
                perform: handleFileDrop)
        .onAppear {
            seedDefaults()
            requestInitialFocus()
        }
        // The answers of a withheld image question arrive while the card stays open.
        .onChange(of: dialog) { _, _ in seedDefaults() }
        .onDisappear { sourceOperationID = UUID() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(dialog.title)
    }

    private var decisionBody: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            if let intro = dialog.intro, Self.showsIntro(dialog) {
                Text(intro)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let submissionError {
                Text(submissionError)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.errorColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("agent.dialog.error", text: submissionError)
            }
            if let question = dialog.generatedImageQuestion {
                GeneratedImageQuestionStrip(question: question, selection: Binding(
                    get: { choiceSelections[GeneratedImageQuestion.selectionKey] ?? [] },
                    set: { choiceSelections[GeneratedImageQuestion.selectionKey] = $0 }), accent: accent)
                    .disabled(isSubmitting)
            }
            ForEach(Self.bodyParts(dialog.sections), id: \.self) { part in
                switch part {
                case .section(let id):
                    if let section = dialog.sections.first(where: { $0.id == id }) { sectionView(section) }
                case .allModels(let id):
                    allModelsSection(id)
                }
            }
            if let tf = dialog.textField {
                dialogField(
                    tf.placeholder,
                    text: directionInput,
                    focus: .direction,
                    lineLimit: tf.multiline ? 3...12 : 1...3
                )
                .disabled(isSubmitting)
            }
            if let intake = dialog.fileIntake {
                fileWell(intake)
            }
        }
    }

    /// One block of the card's answers, in the order they are shown.
    enum BodyPart: Hashable {
        case section(String)
        case allModels(String)
    }

    /// The full catalog comes last, so the other questions stay beside the shortlist while it is open.
    static func bodyParts(_ sections: [AgentDialog.Section]) -> [BodyPart] {
        sections.map { .section($0.id) } + sections.compactMap { section in
            guard case .modelChoice = section.kind else { return nil }
            return .allModels(section.id)
        }
    }

    /// Model rows carry the reason themselves; a card saved before they existed has it only in its intro.
    static func showsIntro(_ dialog: AgentDialog) -> Bool {
        !dialog.sections.contains { section in
            if case .modelChoice = section.kind { return true }
            return false
        }
    }

    private func modelChoiceSection(_ section: AgentDialog.Section, rows: [ModelChoiceRow], shortlistIDs: [String]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lgXl) {
            questionLabel(section)
                .reviewAcceptanceProbe("agent.model.heading", text: section.label)
            if !allModelsExpanded {
                ForEach(shortlistIDs.compactMap { id in rows.first { $0.id == id } }) { row in
                    modelChoiceRow(row, sectionID: section.id)
                }
            }
            if let row = Self.concealedSelection(rows, shortlistIDs: shortlistIDs, selected: choiceSelections[section.id] ?? [],
                isExpanded: allModelsExpanded, search: modelSearch, collapsedFamilies: collapsedModelFamilies) {
                modelChoiceRow(row, sectionID: section.id)
            }
        }
    }

    @ViewBuilder
    private func allModelsSection(_ sectionID: String) -> some View {
        if let section = dialog.sections.first(where: { $0.id == sectionID }), case .modelChoice(_, let rows, _) = section.kind {
            DisclosureSection("Show all models", probe: "agent.model.all", isExpanded: $allModelsExpanded) {
                ModelChoiceCatalog(rows: rows, sectionID: sectionID, selected: Binding(
                    get: { choiceSelections[sectionID] ?? [] },
                    set: { choiceSelections[sectionID] = $0 }
                ), search: $modelSearch, collapsedFamilies: $collapsedModelFamilies, isSubmitting: isSubmitting, focus: $focusedControl)
            }
        }
    }

    /// The chosen model when the list as shown leaves it out; the confirm button still applies it.
    static func concealedSelection(_ rows: [ModelChoiceRow], shortlistIDs: [String], selected: Set<String>, isExpanded: Bool,
                                   search: String, collapsedFamilies: Set<String>) -> ModelChoiceRow? {
        rows.first { row in
            guard selected.contains(row.id) else { return false }
            return isExpanded ? !row.matches(search) || collapsedFamilies.contains(row.family) : !shortlistIDs.contains(row.id)
        }
    }

    private func modelChoiceRow(_ row: ModelChoiceRow, sectionID: String) -> some View {
        ModelChoiceRowView(row: row, sectionID: sectionID, selected: Binding(
            get: { choiceSelections[sectionID] ?? [] },
            set: { choiceSelections[sectionID] = $0 }
        ), isSubmitting: isSubmitting, focus: $focusedControl)
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isSubmitting, let intake = dialog.fileIntake else { return false }
        let loaders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !loaders.isEmpty else { return false }
        let operationID = UUID()
        sourceOperationID = operationID
        for provider in loaders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in
                    guard !isSubmitting, sourceOperationID == operationID,
                          intake.accepts(url) else { return }
                    addPicked(url, intake, operationID: operationID)
                }
            }
        }
        return true
    }

    /// Stays outside the scrolling images, so the count and the choice are readable at any position.
    private func imageStatus(_ text: String, probe: String) -> some View {
        Text(text)
            .interfaceFont(size: AppTheme.Typography.ui)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .fixedSize(horizontal: false, vertical: true)
            .reviewAcceptanceProbe("agent.dialog.images." + probe, text: text)
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: dialog.symbol)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(frameTint)
            Text(dialog.title)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .background {
                    if WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested {
                        AppRelaunchClickProbe(identifier: "agent.dialog.title", acceptanceText: dialog.title)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
                }
            Spacer(minLength: AppTheme.Spacing.sm)
            if canDismiss {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Dismiss (Esc)")
                .background { acceptanceAction("cancel", enabled: true) }
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: AgentDialog.Section) -> some View {
        switch section.kind {
        case .choices(let options, let multiSelect):
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                questionLabel(section)
                if let plan = dialog.mediaOrganization, section.id == "organization" {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Button("Select All") { choiceSelections[section.id] = Set(plan.rows.map(\.id)) }
                            .reviewAcceptanceProbe("media.organization.select-all")
                            .disabled(choiceSelections[section.id]?.count == plan.rows.count)
                        Button("Select None") { choiceSelections[section.id] = [] }
                            .reviewAcceptanceProbe("media.organization.select-none")
                            .disabled(choiceSelections[section.id, default: []].isEmpty)
                    }
                    .buttonStyle(.capsule(.secondary, size: .small))
                    ForEach(plan.rows) { row in
                        Toggle(isOn: Binding(
                            get: { choiceSelections[section.id]?.contains(row.id) == true },
                            set: { selected in
                                if selected { choiceSelections[section.id, default: []].insert(row.id) }
                                else { choiceSelections[section.id, default: []].remove(row.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                                Text(row.before).foregroundStyle(AppTheme.Text.secondaryColor)
                                Text("→ " + row.after).foregroundStyle(AppTheme.Text.primaryColor)
                                Text(row.filename).foregroundStyle(AppTheme.Text.tertiaryColor)
                            }
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .focused($focusedControl, equals: .choice(section.id + ":" + row.id))
                        .reviewAcceptanceProbe("media.organization.choice." + row.id,
                            text: row.before + " → " + row.after)
                    }
                } else if let plan = dialog.captionRevision, section.id == "caption-revision" {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Button("Select All") { choiceSelections[section.id] = Set(plan.rows.map(\.id)) }
                            .reviewAcceptanceProbe("captions.revision.select-all")
                            .disabled(choiceSelections[section.id]?.count == plan.rows.count)
                        Button("Select None") { choiceSelections[section.id] = [] }
                            .reviewAcceptanceProbe("captions.revision.select-none")
                            .disabled(choiceSelections[section.id, default: []].isEmpty)
                    }
                    .buttonStyle(.capsule(.secondary, size: .small))
                    ForEach(plan.rows) { row in
                        Toggle(isOn: Binding(
                            get: { choiceSelections[section.id]?.contains(row.id) == true },
                            set: { selected in
                                if selected { choiceSelections[section.id, default: []].insert(row.id) }
                                else { choiceSelections[section.id, default: []].remove(row.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                                Text(row.timeRange).foregroundStyle(AppTheme.Text.tertiaryColor)
                                Text("Before: " + row.before).foregroundStyle(AppTheme.Text.secondaryColor)
                                Text("After: " + (row.after.isEmpty ? "Empty caption" : row.after)).foregroundStyle(AppTheme.Text.primaryColor)
                            }
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .focused($focusedControl, equals: .choice(section.id + ":" + row.id))
                        .reviewAcceptanceProbe("captions.revision.choice." + row.id,
                            text: row.timeRange + " · " + row.before + " → " + row.after)
                    }
                    if plan.speechContextRows.count > 1 {
                        ForEach(plan.speechContextRows) { row in captionImpact(row, prefix: "captions.revision.cut.") }
                    }
                    if !plan.captionImpactRows.isEmpty {
                        Text("Affected captions").interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        ForEach(plan.captionImpactRows) { row in captionImpact(row, prefix: "captions.revision.impact.") }
                    }
                } else if options.allSatisfy({ $0.mediaRef != nil }) {
                    MediaChoiceGrid(
                        options: options,
                        assets: libraryAssets,
                        selected: choiceSelections[section.id] ?? [],
                        multiSelect: multiSelect,
                        accent: accent,
                        focus: $focusedControl,
                        focusNamespace: section.id
                    ) { optionId in
                        toggleChoice(sectionId: section.id, optionId: optionId, multiSelect: multiSelect)
                    }
                } else {
                    ChoiceControls(options: options,
                                   selected: choiceSelections[section.id] ?? [],
                                   multiSelect: multiSelect,
                                   focus: $focusedControl,
                                   focusNamespace: section.id,
                                   onSet: { setChoice(sectionId: section.id, optionId: $0, isOn: $1) }) { optionId in
                        toggleChoice(sectionId: section.id, optionId: optionId, multiSelect: multiSelect)
                    }
                    .disabled(isSubmitting)
                }
                if section.allowsCustom {
                    dialogField(String(localized: "Other…"), text: customBinding(section.id), focus: .custom(section.id),
                                accessibilityTitle: String(localized: "Other answer: \(section.label)"))
                        .disabled(isSubmitting)
                }
            }
        case .text(let multiline, let offersProposals):
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                questionLabel(section)
                dialogField(String(localized: "Your answer"), text: customBinding(section.id), focus: .custom(section.id),
                            lineLimit: multiline ? 3...12 : 1...3, accessibilityTitle: section.label)
                if offersProposals {
                    ChoiceControls(options: section.kind.options ?? [],
                                   selected: choiceSelections[section.id] ?? [],
                                   multiSelect: false,
                                   focus: $focusedControl,
                                   focusNamespace: section.id,
                                   onSet: { setChoice(sectionId: section.id, optionId: $0, isOn: $1) }) { optionId in
                        toggleChoice(sectionId: section.id, optionId: optionId, multiSelect: false)
                    }
                }
            }
            .disabled(isSubmitting)
        case .modelChoice(_, let rows, let shortlistIDs):
            modelChoiceSection(section, rows: rows, shortlistIDs: shortlistIDs)
        case .toggle:
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(section.label)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { toggleStates[section.id] ?? false },
                    set: { toggleStates[section.id] = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .focused($focusedControl, equals: .toggle(section.id))
            }
        }
    }

    private func questionLabel(_ section: AgentDialog.Section) -> some View {
        Text(section.label)
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func customBinding(_ sectionID: String) -> Binding<String> {
        Binding(get: { customText[sectionID] ?? "" }, set: { value in
            customText[sectionID] = value
            if typingExcludesChoosing(sectionID), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                choiceSelections[sectionID] = nil
            }
        })
    }

    private func typingExcludesChoosing(_ sectionID: String) -> Bool {
        dialog.sections.contains { $0.id == sectionID && dialog.typingExcludesChoosing($0) }
    }

    /// The single text-input styling for a dialog card — reused by the free-text field, per-section
    /// "Other…" inputs, and the file-intake identity name, so every input field in the AI chat looks
    /// and behaves identically (one design, no one-offs).
    private func dialogField(
        _ placeholder: String,
        text: Binding<String>,
        focus: AgentDialogFocusTarget,
        lineLimit: ClosedRange<Int> = 1...3,
        accessibilityTitle: String? = nil
    ) -> some View {
        AgentDialogTextField(placeholder: placeholder, text: text, lines: lineLimit, accessibilityTitle: accessibilityTitle)
            .focused($focusedControl, equals: focus)
            .background {
                switch focus {
                case .direction:
                    AppTheme.Background.clearColor.reviewAcceptanceProbe("agent.dialog.direction", text: text.wrappedValue)
                case .custom(let sectionID):
                    AppTheme.Background.clearColor.reviewAcceptanceProbe("agent.dialog.custom." + sectionID, text: text.wrappedValue)
                default: EmptyView()
                }
            }
    }

    // MARK: - File intake

    @ViewBuilder
    private func fileWell(_ intake: AgentDialog.FileIntake) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if let namePrompt = intake.namePrompt {
                dialogField(namePrompt, text: draftBinding.direction, focus: .direction)
            }
            if pickedFiles.isEmpty {
                libraryPicker(intake)
                emptyFileWell(intake)
            } else {
                ForEach(pickedFiles, id: \.self) { pickedFileChip($0) }
                if intake.allowsMultiple {
                    chooseButton(intake, label: intake.addFileLabel ?? "Add another file…")
                    libraryPicker(intake)
                }
            }
        }
        .disabled(isSubmitting)
    }

    /// Library assets that fit this intake, offered for one-click picking before the drop well (#254
    /// stage 2) — so a song already loaded into the library is visible before disk import.
    /// Hidden once a single-select intake has its file. A pick routes through `addPicked`, the SAME
    /// path as drop/choose, so the answer lands in `pickedFiles` and flows out unchanged. Same picker
    /// component as the composer's Reference button.
    @ViewBuilder
    private func libraryPicker(_ intake: AgentDialog.FileIntake) -> some View {
        let picks = libraryAssets.filter {
            Self.isLibraryCandidate($0, intake: intake, assignedRoles: libraryAssetRoles)
                && !pickedFiles.contains($0.url)
        }
        if !picks.isEmpty, pickedFiles.isEmpty || intake.allowsMultiple {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("From your library".uppercased())
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .tracking(AppTheme.Tracking.wide)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                LibraryAssetPicker(
                    assets: picks,
                    showsSearch: picks.count > 1,
                    showsTypeTabs: Set(picks.map(\.type.rawValue)).count > 1,
                    state: libraryPickerState,
                    onReveal: onRevealLibraryAsset
                ) { addPicked($0.url, intake) }
            }
        }
    }

    @MainActor
    static func isLibraryCandidate(
        _ asset: MediaAsset,
        intake: AgentDialog.FileIntake,
        assignedRoles: [String: String]
    ) -> Bool {
        guard intake.accepts(asset.url) else { return false }
        guard let requestedRole = intake.attachAs,
              let assignedRole = assignedRoles[asset.id] else { return true }
        return assignedRole == requestedRole
    }

    /// Prominent, accent-tinted drop zone. Everything downstream in a pack workflow hangs on this one
    /// upload (the song / lyrics), so it reads as the card's primary action — the pack's accent color,
    /// a large glyph, a clear call to action, and a filled Choose button — not a quiet inline field.
    private func emptyFileWell(_ intake: AgentDialog.FileIntake) -> some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "arrow.down.doc.fill")
                .interfaceFont(size: AppTheme.Typography.title)
                .foregroundStyle(accent)
            Text(intake.prompt ?? "Drop a file here or choose one")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button { presentFilePanel(intake) } label: {
                Text("Choose…").fontWeight(AppTheme.FontWeight.semibold)
            }
            .buttonStyle(.capsule(.prominent, size: .regular))
            .focused($focusedControl, equals: .filePicker)
            .reviewAcceptanceProbe("agent.dialog.choose-file")
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(accent.opacity(isDropTargeted ? AppTheme.Opacity.muted : AppTheme.Opacity.faint))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(accent.opacity(isDropTargeted ? AppTheme.Opacity.opaque : AppTheme.Opacity.strong),
                              style: StrokeStyle(lineWidth: isDropTargeted ? AppTheme.BorderWidth.medium : AppTheme.BorderWidth.thin,
                                                 dash: [AppTheme.Spacing.xs]))
        )
        .animation(.easeInOut(duration: AppTheme.Anim.hover), value: isDropTargeted)
    }

    private func pickedFileChip(_ url: URL) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: fileSymbol(url))
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(accent)
            Text(Self.displayFilename(for: url, libraryAssets: libraryAssets))
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: AppTheme.Spacing.sm)
            Button {
                sourceOperationID = UUID()
                pickedFiles.removeAll { $0 == url }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(AppTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.muted))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    private func chooseButton(_ intake: AgentDialog.FileIntake, label: String) -> some View {
        Button(label) { presentFilePanel(intake) }
            .buttonStyle(.capsule(.secondary, size: .regular))
            .focused($focusedControl, equals: .filePicker)
    }

    private func presentFilePanel(_ intake: AgentDialog.FileIntake) {
        guard !isSubmitting else { return }
        let operationID = UUID()
        sourceOperationID = operationID
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = intake.allowsMultiple
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        let types = intake.allowedContentTypes
        if !types.isEmpty { panel.allowedContentTypes = types }
        panel.prompt = "Choose"
        if let prompt = intake.prompt { panel.message = prompt }
        guard panel.runModal() == .OK, !isSubmitting, sourceOperationID == operationID else { return }
        for url in panel.urls where intake.accepts(url) {
            addPicked(url, intake, operationID: operationID)
        }
    }

    private func addPicked(_ url: URL, _ intake: AgentDialog.FileIntake, operationID: UUID? = nil) {
        guard !isSubmitting else { return }
        if let operationID {
            guard sourceOperationID == operationID else { return }
        } else { sourceOperationID = UUID() }
        var draft = draftBinding.wrappedValue
        if dialog.purpose == .workflowIntake, intake.attachAs == "script" { draft.direction = "" }
        if intake.allowsMultiple {
            if !draft.fileURLs.contains(url) { draft.fileURLs.append(url) }
        } else {
            draft.fileURLs = [url]
        }
        draftBinding.wrappedValue = draft
    }

    @MainActor
    static func displayFilename(for url: URL, libraryAssets: [MediaAsset]) -> String {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        return libraryAssets.first {
            $0.url.standardizedFileURL.resolvingSymlinksInPath() == target
        }?.userFacingFilename ?? MediaFilename.display(
            originalFilename: nil,
            name: "",
            storageURL: url
        )
    }

    private func fileSymbol(_ url: URL) -> String {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return "doc" }
        if type.conforms(to: .audio) { return "music.note" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .text) { return "doc.plaintext" }
        return "doc"
    }

    private var footerRow: some View {
        WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
            if let cost = dialog.costHint {
                Text(cost)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
            if isSubmitting {
                ProgressView()
                    .controlSize(.small)
            } else if let missingAnswerText {
                Text(missingAnswerText)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .reviewAcceptanceProbe("agent.dialog.missing", text: missingAnswerText)
            }
            if let completionLabel = dialog.fileIntake?.completionLabel {
                if hasRepeatableDraft {
                    Button("Clear item", action: clearRepeatableDraft)
                        .buttonStyle(.capsule(.secondary, size: .regular))
                        .reviewAcceptanceProbe("agent.dialog.clear-item")
                        .disabled(isSubmitting)
                }
                Button(completionLabel, action: onComplete)
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .disabled(!canComplete)
                    .background { acceptanceAction("complete", enabled: canComplete) }
            }
            Button(imageConfirmLabel ?? dialog.confirmLabel) { submit() }
                .buttonStyle(.capsule(.prominent, size: .regular))
                .disabled(!canSubmit)
                .focused($focusedControl, equals: .primaryAction)
                .accessibilityHint(canSubmit ? "" : missingAnswerText ?? "Complete the required fields first")
                .background { acceptanceAction("confirm", enabled: canSubmit) }
        }
    }

    private func captionImpact(_ row: CaptionRevisionPlan.Row, prefix: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(row.timeRange).foregroundStyle(AppTheme.Text.tertiaryColor)
            Text("Before: " + row.before).foregroundStyle(AppTheme.Text.secondaryColor)
            Text("After: " + (row.after.isEmpty ? "No speech remains in this range" : row.after)).foregroundStyle(AppTheme.Text.primaryColor)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .fixedSize(horizontal: false, vertical: true)
        .reviewAcceptanceProbe(prefix + row.id, text: row.timeRange + " · " + row.before + " → " + row.after)
    }

    private func acceptanceAction(_ action: String, enabled: Bool) -> some View {
        PipelineAcceptanceProbe(id: "agent.dialog.\(action)", enabled: enabled)
    }

    /// When the dialog can be confirmed. No file intake ⇒ always (choices/text). With a file intake:
    /// if it also has a textField (paste-OR-upload, e.g. lyrics) a file OR non-empty text suffices;
    /// otherwise a file is required, plus the identity name when the intake asks for one.
    private var imageConfirmLabel: String? {
        guard let question = dialog.generatedImageQuestion else { return nil }
        let count = choiceSelections[GeneratedImageQuestion.selectionKey]?.count ?? 0
        return count == 0 ? String(localized: "Keep all \(question.outputs.count)") : String(localized: "Regenerate \(count) selected")
    }

    private var missingAnswerText: String? {
        let missing = dialog.missingAnswers(selections: choiceSelections, customValues: customText)
        return missing.isEmpty ? nil : String(localized: "Still needed: \(missing.joined(separator: ", "))")
    }

    private var canSubmit: Bool {
        if dialog.purpose == .mediaOrganization,
           choiceSelections["organization"]?.isEmpty != false { return false }
        if dialog.purpose == .captionRevision,
           choiceSelections["caption-revision"]?.isEmpty != false { return false }
        if let plan = dialog.modelChoice,
           (try? plan.decision(from: choiceSelections)) == nil { return false }
        return dialog.permitsSubmission(
            hasFiles: !pickedFiles.isEmpty,
            direction: direction,
            isSubmitting: isSubmitting,
            selections: choiceSelections,
            customValues: customText
        )
    }

    /// A question from the AI is the point of work and carries the "your turn" colour (#1344).
    private var frameTint: Color { Self.offersDismiss(dialog) ? accent : AppTheme.Status.warningColor }

    private var canDismiss: Bool {
        (Self.offersDismiss(dialog) || Self.offersExit(dialog, submissionError: submissionError)) && !isSubmitting && !hasRepeatableDraft
    }

    /// A question from the AI is the next step, not a notification: only a task the user started can be dismissed.
    static func offersDismiss(_ dialog: AgentDialog) -> Bool {
        // A model or image choice can go stale (models withdrawn, images moved offline); it keeps a way out.
        if dialog.generatedImageQuestion != nil || dialog.asksForImages { return true }
        return switch dialog.purpose {
        case .chatClarification, .storyDecision: false
        case .modelChoice: true
        case .workflowIntake: dialog.fileIntake?.required != true
        case .generationIntent, .mediaOrganization, .captionRevision: true
        }
    }

    /// A story answer that cannot be saved must not hold the user; the question stays open and comes back.
    static func offersExit(_ dialog: AgentDialog, submissionError: String?) -> Bool {
        dialog.purpose == .storyDecision && submissionError != nil
    }

    private var hasRepeatableDraft: Bool {
        dialog.hasRepeatableIntakeDraft(
            hasFiles: !pickedFiles.isEmpty,
            direction: direction
        )
    }

    private func clearRepeatableDraft() {
        guard !isSubmitting else { return }
        sourceOperationID = UUID()
        var draft = draftBinding.wrappedValue
        draft.direction = ""
        draft.fileURLs = []
        draftBinding.wrappedValue = draft
    }

    private var canComplete: Bool {
        dialog.permitsCompletion(
            hasFiles: !pickedFiles.isEmpty, direction: direction, isSubmitting: isSubmitting)
    }

    // MARK: - State

    private func seedDefaults() {
        for section in dialog.sections {
            if case .toggle(let defaultOn) = section.kind, toggleStates[section.id] == nil {
                toggleStates[section.id] = defaultOn
            }
        }
        for (sectionId, selection) in preselected where choiceSelections[sectionId] == nil {
            choiceSelections[sectionId] = selection
        }
    }

    private func requestInitialFocus() {
        let target = initialFocusTarget
        Task { @MainActor in
            await Task.yield()
            focusedControl = target
        }
    }

    private var initialFocusTarget: AgentDialogFocusTarget {
        if dialog.fileIntake?.namePrompt != nil { return .direction }
        for section in dialog.sections {
            switch section.kind {
            case .choices(let options, _):
                if let option = options.first {
                    return .choice("\(section.id):\(option.id)")
                }
            case .modelChoice(_, _, let shortlistIDs):
                if let id = shortlistIDs.first { return .choice("\(section.id):\(id)") }
            case .toggle:
                return .toggle(section.id)
            case .text:
                return .custom(section.id)
            }
        }
        if dialog.textField != nil { return .direction }
        if dialog.fileIntake != nil { return .filePicker }
        return .primaryAction
    }

    private func toggleChoice(sectionId: String, optionId: String, multiSelect: Bool) {
        let current = choiceSelections[sectionId] ?? []
        if multiSelect {
            setChoice(sectionId: sectionId, optionId: optionId, isOn: !current.contains(optionId))
        } else {
            applyChoices(current.contains(optionId) ? [] : [optionId], sectionId: sectionId)
        }
    }

    private func setChoice(sectionId: String, optionId: String, isOn: Bool) {
        applyChoices(Self.choices(choiceSelections[sectionId] ?? [], setting: optionId, to: isOn), sectionId: sectionId)
    }

    /// A checkbox reports the value it now shows; reporting it again changes nothing.
    static func choices(_ current: Set<String>, setting optionId: String, to isOn: Bool) -> Set<String> {
        isOn ? current.union([optionId]) : current.subtracting([optionId])
    }

    private func applyChoices(_ choices: Set<String>, sectionId: String) {
        choiceSelections[sectionId] = choices
        if !choices.isEmpty, typingExcludesChoosing(sectionId) { customText[sectionId] = nil }
    }

    private func submit() {
        guard canSubmit else { return }
        sourceOperationID = UUID()
        let choiceSelections = dialog.submittedSelections(self.choiceSelections, customValues: customText)
        var selectedLabels: [String: [String]] = [:]
        var selectedMediaFilenames: [String: [String: String]] = [:]
        for section in dialog.sections {
            if let options = section.kind.options {
                let picked = options.filter { (choiceSelections[section.id] ?? []).contains($0.id) }
                if !picked.isEmpty { selectedLabels[section.id] = picked.map(\.label) }
                let filenames = picked.reduce(into: [String: String]()) { names, option in
                    guard let mediaRef = option.mediaRef,
                          let asset = libraryAssets.first(where: { $0.id == mediaRef }) else { return }
                    names[option.id] = asset.userFacingFilename
                }
                if !filenames.isEmpty { selectedMediaFilenames[section.id] = filenames }
            }
        }
        let customs = customText
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }
        onSubmit(AgentDialogResult(
            selectedLabels: selectedLabels,
            toggles: toggleStates,
            direction: direction.trimmingCharacters(in: .whitespacesAndNewlines),
            customValues: customs,
            fileURLs: pickedFiles,
            selectedOptionIDs: choiceSelections,
            selectedMediaFilenames: selectedMediaFilenames
        ))
    }
}

private struct MediaChoiceGrid: View {
    let options: [AgentDialog.Choice]
    let assets: [MediaAsset]
    let selected: Set<String>
    let multiSelect: Bool
    var accent: Color = AppTheme.Accent.primary
    let focus: FocusState<AgentDialogFocusTarget?>.Binding
    let focusNamespace: String
    let onTap: (String) -> Void

    var body: some View {
        PictureGrid(minimum: AppTheme.ComponentSize.agentMediaChoiceMinWidth) {
            ForEach(options) { option in
                let asset = option.mediaRef.flatMap { ref in
                    assets.first(where: { $0.id == ref })
                }
                let filename = asset?.userFacingFilename ?? "Image unavailable"
                let isOn = selected.contains(option.id)
                Button {
                    onTap(option.id)
                } label: {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        ZStack {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                                .fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.muted))
                            if let thumbnail = asset?.thumbnail {
                                Image(nsImage: thumbnail)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                Image(systemName: "photo")
                                    .interfaceFont(size: AppTheme.Typography.title)
                                    .foregroundStyle(AppTheme.Text.mutedColor)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: AppTheme.ComponentSize.agentMediaChoiceThumbnailHeight)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: MediaChoiceMark.symbol(isOn: isOn, multiSelect: multiSelect))
                                .interfaceFont(size: AppTheme.Typography.ui)
                                .foregroundStyle(isOn ? accent : AppTheme.Text.secondaryColor)
                                .padding(AppTheme.Spacing.xs)
                                .accessibilityHidden(true)
                        }
                        Text(option.shortLabel)
                            .interfaceFont(
                                size: AppTheme.Typography.ui,
                                weight: isOn ? AppTheme.FontWeight.semibold : AppTheme.FontWeight.medium
                            )
                            .foregroundStyle(AppTheme.Text.primaryColor)
                            .lineLimit(1)
                        Text(filename)
                            .interfaceFont(size: AppTheme.Typography.metadata)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .modifier(ChoiceTileFrame(isOn: isOn, accent: accent))
                    .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
                }
                .buttonStyle(.plain)
                .reviewAcceptanceProbe("agent.dialog.choice.\(focusNamespace).\(option.id)", text: isOn ? "selected" : "unselected")
                .disabled(asset == nil)
                .focused(focus, equals: .choice("\(focusNamespace):\(option.id)"))
                .help("\(option.label) — \(filename)")
                .accessibilityLabel("\(option.shortLabel), \(filename)")
                .accessibilityValue(isOn ? "Selected" : "Not selected")
                .accessibilityHint(multiSelect ? "Choose any number of images" : "Choose one image")
            }
        }
    }
}

/// The frame of an image tile in a question; a chosen tile carries the accent.
struct ChoiceTileFrame: ViewModifier {
    let isOn: Bool
    let accent: Color

    func body(content: Content) -> some View {
        content
            .padding(AppTheme.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .fill(isOn ? accent.opacity(AppTheme.Opacity.faint) : AppTheme.Background.clearColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(isOn ? accent : AppTheme.Border.subtleColor,
                                  lineWidth: isOn ? AppTheme.BorderWidth.medium : AppTheme.BorderWidth.hairline)
                    .allowsHitTesting(false)
            )
    }
}

/// One image answer reads as a radio button, several as checkboxes, so a second click never replaces an answer unseen.
enum MediaChoiceMark {
    static func symbol(isOn: Bool, multiSelect: Bool) -> String {
        switch (multiSelect, isOn) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "square"
        case (false, true): "largecircle.fill.circle"
        case (false, false): "circle"
        }
    }
}

/// Exclusive answers are the shared capsule buttons; answers that combine are the shared checkboxes.
private struct ChoiceControls: View {
    let options: [AgentDialog.Choice]
    let selected: Set<String>
    let multiSelect: Bool
    let focus: FocusState<AgentDialogFocusTarget?>.Binding
    let focusNamespace: String
    let onSet: (String, Bool) -> Void
    let onTap: (String) -> Void

    var body: some View {
        WrapLayout(spacing: AppTheme.Spacing.sm) {
            ForEach(options) { option in
                control(option, isOn: selected.contains(option.id))
                    .focused(focus, equals: .choice("\(focusNamespace):\(option.id)"))
                    .help(option.label)
                    .accessibilityLabel(option.shortLabel)
                    .reviewAcceptanceProbe("agent.dialog.choice.\(focusNamespace).\(option.id)", text: isOnText(option))
            }
        }
    }

    private func isOnText(_ option: AgentDialog.Choice) -> String {
        selected.contains(option.id) ? "selected" : "unselected"
    }

    @ViewBuilder private func control(_ option: AgentDialog.Choice, isOn: Bool) -> some View {
        if multiSelect {
            Toggle(isOn: Binding(get: { isOn }, set: { onSet(option.id, $0) })) {
                label(option)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    // The gap between symbol and text belongs to the answer too.
                    .contentShape(Rectangle())
            }
            .toggleStyle(.checkbox)
        } else {
            Button { onTap(option.id) } label: { label(option) }
                .buttonStyle(.capsule(.secondary, size: .small, isSelected: isOn))
        }
    }

    private func label(_ option: AgentDialog.Choice) -> some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            if let symbol = option.symbol {
                Image(systemName: symbol)
            }
            Text(option.shortLabel)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: AppTheme.ComponentSize.agentChoiceChipMaxWidth)
        }
    }
}

/// The complete model list. Its own view, so it searches and sorts only while the section is open.
private struct ModelChoiceCatalog: View {
    let rows: [ModelChoiceRow]
    let sectionID: String
    @Binding var selected: Set<String>
    @Binding var search: String
    @Binding var collapsedFamilies: Set<String>
    let isSubmitting: Bool
    let focus: FocusState<AgentDialogFocusTarget?>.Binding

    var body: some View {
        let matching = rows.filter { $0.matches(search) }
        let families = Array(Set(matching.map(\.family))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            ModelSearchField(prompt: "Search models", text: $search)
                .reviewAcceptanceProbe("agent.model.search", text: search)
            if matching.isEmpty {
                Text("No matching models")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            ForEach(families, id: \.self) { family in
                DisclosureSection(family, probe: "agent.model.family." + family, isExpanded: Binding(
                    get: { !collapsedFamilies.contains(family) },
                    set: { if $0 { collapsedFamilies.remove(family) } else { collapsedFamilies.insert(family) } }
                )) {
                    ForEach(matching.filter { $0.family == family }) { row in
                        ModelChoiceRowView(row: row, sectionID: sectionID, selected: $selected, isSubmitting: isSubmitting, focus: focus)
                    }
                }
            }
        }
    }
}

private struct ModelChoiceRowView: View {
    let row: ModelChoiceRow
    let sectionID: String
    @Binding var selected: Set<String>
    let isSubmitting: Bool
    let focus: FocusState<AgentDialogFocusTarget?>.Binding

    var body: some View {
        let isSelected = selected.contains(row.id)
        SettingsRow(title: row.title, subtitle: row.subtitle, isEmbedded: true) {
            Button(isSelected ? "Selected" : "Select") { selected = [row.id] }
                .buttonStyle(CapsuleButtonStyle(isSelected: isSelected))
                .focused(focus, equals: .choice("\(sectionID):\(row.id)"))
                .disabled(isSubmitting)
                .accessibilityLabel(String(localized: "Select \(row.title)"))
                .accessibilityValue(isSelected ? Text("Selected") : Text("Not selected"))
                .reviewAcceptanceProbe("agent.dialog.choice.\(sectionID).\(row.id)", text: isSelected ? "selected" : "unselected")
        }
        .reviewAcceptanceProbe("agent.model.row." + row.id, text: row.title + "\n" + row.subtitle)
    }
}
