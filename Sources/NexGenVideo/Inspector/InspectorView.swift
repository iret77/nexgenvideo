import AppKit
import SwiftUI

struct InspectorView: View {
    @Environment(EditorViewModel.self) var editor

    enum ClipTab: String, Hashable {
        case text = "Text"
        case video = "Video"
        case effects = "Adjust"
        case audio = "Audio"
        case ai = "AI Edit"
    }

    enum AssetTab: String, Hashable {
        case details = "Details"
        case ai = "AI Edit"
    }

    @State private var preferredTab: ClipTab = .video
    @State private var preferredAssetTab: AssetTab = .details
    @State private var contextualPromptDraft = ""
    @State private var entityEditTarget: String?
    @State private var entityEditName = ""
    @State private var entityEditPrompt = ""
    @State private var transformExpanded = true
    @State private var shotSourceModeMutationID: String?
    @State private var shotSourceModeAvailableID: String?
    @State var lutMutationID: UUID?
    @State var lutLoadError: String?
    @State var collapsedAdjustSections: Set<String> = ["Curves", "Color Wheels", "Hue Curves", "LUTs", "Effects"]
    @State var collapsedAdjustSubgroups: Set<String> = [
        "Detail", "Blur", "Motion Blur", "Vignette", "Film Grain", "Glow", "Chroma Key",
    ]

    var body: some View {
        let selectionContext = AgentTaskSelectionContext.capture(editor: editor)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            if editor.workspaceFocus != .media || !isMediaAssetInspected { breadcrumbHeader }
            if [.edit, .postproduction].contains(editor.workspaceFocus),
               let context = editor.selectedObjectRevisionTask,
               selectionContext.timelineRange != nil || selectionContext.source != nil
                || !editor.selectedClipIds.isEmpty {
                Button("Revise Selection…", systemImage: "pencil") { _ = editor.agentService.stageTask(context) }
                    .buttonStyle(.capsule(.secondary))
                    .disabled(editor.agentService.isStreaming || editor.agentService.isComposerBlocked)
                    .agentWorkOrderControl()
                    .reviewAcceptanceProbe("inspector.task.stage", state: !editor.agentService.isStreaming && !editor.agentService.isComposerBlocked,
                        text: context.title)
                    .padding(.horizontal, AppTheme.Spacing.lg).padding(.vertical, AppTheme.Spacing.sm)
            }
            Group {
                inspectorContent
            }
            .clipped()  // state views may never paint over the breadcrumb or pane edges
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: editor.selectedClipIds) { _, _ in
            if !editor.isMarqueeSelecting { resolvePreferredTab() }
            promoteSelection()
        }
        .onChange(of: editor.selectedMediaAssetIds) { _, _ in
            promoteSelection()
        }
        .onChange(of: editor.activePreviewTabId) { _, _ in
            promoteSelection()
        }
        .onChange(of: editor.isMarqueeSelecting) { _, selecting in
            if !selecting { resolvePreferredTab() }
            promoteSelection()
        }
        .onChange(of: editor.workingRoot) { _, _ in lutMutationID = nil; lutLoadError = nil }
        .onChange(of: editor.requestedLUTClipID, initial: true) { _, id in
            guard let id, editor.selectedClipIds == [id] else { return }
            preferredTab = .effects
            collapsedAdjustSections.remove("LUTs")
            editor.requestedLUTClipID = nil
        }
        .onChange(of: preferredTab) { _, newTab in
            if newTab != .video { editor.cropEditingActive = false }
        }
        .onAppear {
            if editor.workspaceFocus != .production { promoteSelection() }
        }
    }

    private var isMediaAssetInspected: Bool {
        if case .mediaAsset? = editor.inspectedObject { return true }
        return false
    }

    /// A multi-clip timeline selection — the one documented exception to the single-inspected-object
    /// rule. Batch editing across selected clips stays a first-class NLE feature.
    private var isMultiClipSelection: Bool {
        editor.activePreviewTab == .timeline
            && !editor.isMarqueeSelecting
            && editor.selectedClipIds.count > 1
    }

    @ViewBuilder
    private var inspectorContent: some View {
        if editor.isMarqueeSelecting {
            // The breadcrumb already shows the live count; no body echo.
            AppTheme.Background.clearColor.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isMultiClipSelection {
            clipInspectorContent()
        } else if let object = editor.inspectedObject {
            objectInspector(object)
        } else {
            emptyInspectorState
        }
    }

    @ViewBuilder
    private func objectInspector(_ object: InspectedObject) -> some View {
        switch object {
        case .clip:
            clipInspectorContent()
        case .mediaAsset(let id):
            if let asset = mediaAsset(id: id) {
                mediaAssetInspectorContent(asset)
            } else {
                emptyInspectorState
            }
        case .entity(let ref):
            if let entity = editor.bible?.entity(ref) {
                entityInspectorContent(entity)
            } else {
                cockpitObjectTeaser(object)
            }
        case .look:
            if let look = editor.bible?.look, !look.isEmpty {
                lookInspectorContent(look)
            } else {
                cockpitObjectTeaser(object)
            }
        case .shot(let id):
            if let shot = editor.shotlist?.shots.first(where: { $0.id == id }) {
                shotInspectorContent(shot)
            } else {
                cockpitObjectTeaser(object)
            }
        case .shotUse:
            cockpitObjectTeaser(object)
        case .projectReference(let id):
            if let image = editor.projectReferenceImage(id) {
                projectReferenceInspectorContent(image, id: id)
            } else {
                emptyInspectorState
            }
        }
    }

    private func projectReferenceInspectorContent(_ image: ProjectReferenceImage, id: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                metadataSection(title: "File") {
                    plainMetadataRow(label: "Type", value: ClipType.image.trackLabel)
                    plainMetadataRow(label: "Filename", value: image.name, stacked: true)
                    plainMetadataRow(label: "Project Path", value: image.path, stacked: true)
                    if let sha256 = image.expectedSHA256 {
                        plainMetadataRow(label: "Source SHA-256", value: sha256, stacked: true)
                    }
                }
                if editor.usesProductionPlanningV2 { ProductionObjectLinksView(target: .media(id)) }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Entity / Look / Shot inspectors (read-only; editing lives in Phase C)

    private func entityInspectorContent(_ entity: any BiblePanelEntity) -> some View {
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                BibleEntityCard(entity: entity, projectDir: editor.workingRoot,
                    reference: BibleEntityRef(kind: entityKind(of: entity), id: entity.id))
                HStack(spacing: AppTheme.Spacing.sm) {
                    Button("Edit…") {
                        entityEditName = entity.name
                        entityEditPrompt = entity.visualPrompt
                        entityEditTarget = entity.id
                    }
                    .buttonStyle(.capsule(.secondary))
                    .popover(isPresented: Binding(
                        get: { entityEditTarget == entity.id },
                        set: { if !$0 { entityEditTarget = nil } }
                    )) {
                        entityEditForm(entity)
                    }
                    scopedThreadButton
                }
                ledgerSection(for: .entity(BibleEntityRef(kind: entityKind(of: entity), id: entity.id)))
                usageSection(of: entity)
                contextualPromptField(placeholder: "Change \(entity.name)…")
                openInProjectLink(.bible)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: editor.productionInspectorSheetPath, initial: true) { _, path in
            if let path { scroll.scrollTo(path, anchor: .top) }
        }
        }
    }

    private func lookInspectorContent(_ look: BibleLook) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                Text("Review the look guide in References. Saved decisions appear below.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                ledgerSection(for: .look)
                openInProjectLink(.bible)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func shotInspectorContent(_ shot: ShotSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                metadataSection(title: "Shot") {
                    plainMetadataRow(label: "ID", value: shot.id)
                    if let section = shot.section?.trimmingCharacters(in: .whitespaces), !section.isEmpty {
                        plainMetadataRow(label: "Section", value: section)
                    }
                    if !shot.type.isEmpty { plainMetadataRow(label: "Type", value: shot.type) }
                    if let framing = shot.framing, !framing.isEmpty {
                        plainMetadataRow(label: "Framing", value: framing)
                    }
                    if !shot.mood.isEmpty { plainMetadataRow(label: "Mood", value: shot.mood) }
                    if shot.durationS > 0 {
                        plainMetadataRow(label: "Duration", value: String(format: "%.1fs", shot.durationS))
                    }
                    shotSourceModeRow(shot)
                }
                if !shot.summaryText.isEmpty {
                    metadataSection(title: "Description") {
                        Text(shot.summaryText)
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                if !shot.visualPrompt.trimmingCharacters(in: .whitespaces).isEmpty {
                    metadataSection(title: "Visual Prompt") {
                        Text(shot.visualPrompt)
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                ledgerSection(for: .shot(shot.id))
                shotProvenanceSections(shot.id)
                scopedThreadButton
                contextualPromptField(placeholder: "Change this shot…")
                openInProjectLink(.shotlist)
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .reviewAcceptanceProbe("inspector.shot." + shot.id, text: shot.id)
    }

    private func shotSourceModeRow(_ shot: ShotSummary) -> some View {
        let current = shot.sourceModeTag
        return HStack(spacing: AppTheme.Spacing.sm) {
            Text("Source")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize()
            Spacer()
            Menu {
                ForEach(SourceModeTag.allCases) { option in
                    let supported = option == .imported
                        && current != .imported
                        && shotSourceModeMutationID == nil
                        && shotSourceModeAvailableID == shot.id
                    Button {
                        shotSourceModeMutationID = shot.id
                        Task {
                            _ = await editor.setShotSourceMode(
                                shotId: shot.id,
                                to: option.engineMode
                            )
                            shotSourceModeMutationID = nil
                        }
                    } label: {
                        Label(option.label, systemImage: option.symbol)
                    }
                    .disabled(!supported)
                    .help(supported
                        ? "Switch to Imported and rebuild this shot's execution plan."
                        : sourceModeHelp(option: option, current: current))
                }
            } label: {
                HStack(spacing: AppTheme.Spacing.xxs) {
                    Image(systemName: current.symbol)
                        .interfaceFont(
                            size: AppTheme.Typography.metadata,
                            weight: AppTheme.FontWeight.medium
                        )
                    Text(current.label)
                        .interfaceFont(
                            size: AppTheme.Typography.ui,
                            weight: AppTheme.FontWeight.medium
                        )
                }
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize()
            }
            .menuStyle(.borderlessButton)
            .tint(AppTheme.Text.secondaryColor)
            .fixedSize()
        }
        .interfaceControlHeight()
        .task(id: "\(shot.id)|\(shot.sourceMode)|\(editor.pipelinePhaseRunCoordinator.hasRunningJobs)") {
            shotSourceModeAvailableID = nil
            if await editor.canSetShotSourceMode(
                shotId: shot.id,
                to: .imported
            ), !Task.isCancelled {
                shotSourceModeAvailableID = shot.id
            }
        }
    }

    private func sourceModeHelp(
        option: SourceModeTag,
        current: SourceModeTag
    ) -> String {
        if option == current {
            return "This is the current source."
        }
        if option == .imported {
            return "Ask the assistant to resolve this shot's execution dependencies."
        }
        return "Ask the assistant to re-plan this source change."
    }

    /// Shot↔entity provenance: which shots use this entity (click → inspect the shot).
    @ViewBuilder
    private func usageSection(of entity: any BiblePanelEntity) -> some View {
        let graph = objectGraph
        let ref = BibleEntityRef(kind: entityKind(of: entity), id: entity.id)
        let shots = graph.usage(of: ref)
        if !shots.isEmpty {
            metadataSection(title: "Used in shots") {
                chipRow(shots.map { (graph.shotLabel($0) ?? $0, InspectedObject.shot($0)) }, usage: true)
            }
        }
    }

    /// Shot provenance: entities the shot uses + timeline clips that realize it.
    @ViewBuilder
    private func shotProvenanceSections(_ shotID: String) -> some View {
        let graph = objectGraph
        let entities = graph.entities(usedBy: shotID)
        if !entities.isEmpty {
            metadataSection(title: "Uses") {
                chipRow(entities.map { (graph.entityName($0) ?? $0.id, InspectedObject.entity($0)) })
            }
        }
        let clips = graph.clips(realizing: shotID)
        if !clips.isEmpty {
            metadataSection(title: "On timeline") {
                chipRow(clips.map { clipID in
                    let label = [graph.clipTrackLabels[clipID], graph.clipName(clipID)]
                        .compactMap(\.self).joined(separator: " · ")
                    return (label.isEmpty ? "Clip" : label, InspectedObject.clip(clipID))
                })
            }
        }
    }

    /// A wrapping row of navigable object chips (label → inspect target).
    private func chipRow(_ items: [(String, InspectedObject)], usage: Bool = false) -> some View {
        WrapLayout(spacing: AppTheme.Spacing.xs) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Button {
                    if case .clip(let id) = item.1 { editor.selectedClipIds = [id] }
                    editor.inspectedObject = item.1
                } label: {
                    Text(item.0)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.capsule(.secondary))
                .background {
                    if usage, case .shot(let id) = item.1 {
                        AppTheme.Background.clearColor.reviewAcceptanceProbe("inspector.usage.shot." + id, text: item.0)
                    }
                }
            }
        }
    }

    /// The Intent Ledger on the object: tags always visible, locks marked — the object is the unit
    /// of memory (docs/UI_UX_CONCEPT.md §5). Read-only; the agent writes via its ledger tools.
    @ViewBuilder
    private func ledgerSection(for object: InspectedObject) -> some View {
        let attributes = editor.ledger?.attributes(for: object) ?? []
        if !attributes.isEmpty {
            metadataSection(title: "Intent") {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    ForEach(attributes, id: \.key) { entry in
                        IntentLedgerAttributeView(object: object, key: entry.key, attribute: entry.attribute)
                    }
                }
            }
        }
    }

    private func entityKind(of entity: any BiblePanelEntity) -> BibleEntityKind {
        switch entity {
        case is BibleEnsemble: .ensemble
        case is BibleProp: .prop
        case is BibleLocation: .location
        default: .character
        }
    }

    private var scopedThreadButton: some View {
        Button("Revise Object…", systemImage: "pencil") {
            guard let task = editor.selectedObjectRevisionTask else { return }
            _ = editor.agentService.stageTask(task)
        }
        .buttonStyle(.capsule(.secondary))
        .disabled(editor.selectedObjectRevisionTask == nil || editor.agentService.isStreaming
            || editor.agentService.isComposerBlocked)
        .help("Prepare an object-specific revision task")
    }

    /// Structured Bible editing: the form composes ONE precise agent command — the bible phase
    /// tooling stays the single writer, so schema/sheet invariants hold.
    private func entityEditForm(_ entity: any BiblePanelEntity) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            Text("Edit \(entity.name)")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            TextField("Name", text: $entityEditName)
                .textFieldStyle(.roundedBorder)
                .interfaceFont(size: AppTheme.Typography.ui)
            LabeledTextField(title: "Visual prompt", prompt: "Describe how it should look", text: $entityEditPrompt, lines: 3...6)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Apply via Agent") { applyEntityEdit(entity) }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .disabled(editor.agentService.isStreaming || editor.agentService.isComposerBlocked)
                    .agentWorkOrderControl()
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(width: AppTheme.ComponentSize.inspectorPopoverWidth)
    }

    private func applyEntityEdit(_ entity: any BiblePanelEntity) {
        var changes: [String] = []
        func diff(_ field: String, new: String, old: String, clearable: Bool) {
            let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != old.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            if trimmed.isEmpty {
                // An emptied field is an explicit decision, not a no-op (names must stay non-empty).
                if clearable { changes.append("clear \(field)") }
            } else {
                changes.append("\(field) → \u{201C}\(trimmed)\u{201D}")
            }
        }
        diff("name", new: entityEditName, old: entity.name, clearable: false)
        diff("visual_prompt", new: entityEditPrompt, old: entity.visualPrompt, clearable: true)
        guard !changes.isEmpty else { entityEditTarget = nil; return }
        let kind = entityKind(of: entity).rawValue
        let accepted = editor.agentService.send(controlTurn: AgentControlTurn(
            command: "Update the Bible \(kind) \u{201C}\(entity.id)\u{201D}: "
                + changes.joined(separator: "; ")
                + ". Apply it through the bible tooling (keep schema + sheets consistent) and confirm the diff.",
            selections: [.init(label: "Object", values: [entity.name]), .init(label: "Changes", values: changes)]
        ))
        if accepted { entityEditTarget = nil }
        editor.agentPanelVisible = true
    }

    private func openInProjectLink(_ tab: CockpitTab) -> some View {
        Button("Open in Project", systemImage: "arrow.right") {
            editor.revealCockpit(tab)
        }
        .buttonStyle(.capsule(.secondary))
    }

    // MARK: - Contextual one-shot prose (ladder rung 3 — docs/UI_UX_CONCEPT.md §4)

    private func contextualPromptField(placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if let hint = AgentTaskSelectionContext.capture(editor: editor).label {
                ScopeChip(text: hint).reviewAcceptanceProbe("inspector.task.scope", text: hint)
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                TextField(placeholder, text: $contextualPromptDraft)
                    .textFieldStyle(.roundedBorder)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .onSubmit(sendContextualPrompt)
                Button {
                    sendContextualPrompt()
                } label: {
                    Label("Run Task", systemImage: "arrow.up")
                        .interfaceFont(size: AppTheme.Typography.ui)
                }
                .buttonStyle(.inlineAction())
                .disabled(contextualPromptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || editor.agentService.isStreaming || editor.agentService.isComposerBlocked
                    || editor.selectedObjectRevisionTask == nil)
                .agentWorkOrderControl()
            }
        }
    }

    private func sendContextualPrompt() {
        let text = contextualPromptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let task = editor.selectedObjectRevisionTask else { return }
        let accepted = editor.agentService.sendWorkOrder(task, direction: text, mentions: [])
        if accepted { contextualPromptDraft = "" }
        editor.agentPanelVisible = true
    }

    /// Promote the current timeline/media selection to the app-global inspected object. A single clip or
    /// asset promotes; a marquee/multi/empty selection clears only a clip/asset object — a cockpit object
    /// (entity/shot/look) is left intact, since it was focused from the Project surface, not from here.
    private func promoteSelection() {
        if let object = editor.selectionInspectedObject {
            editor.inspectedObject = object
            return
        }
        // Selection cleared: keep a cockpit object (entity/shot/look), drop a clip/asset object.
        guard let current = editor.inspectedObject else { return }
        switch current {
        case .clip, .mediaAsset, .projectReference:
            editor.inspectedObject = nil
        case .entity, .look, .shot, .shotUse:
            break
        }
    }

    private func mediaAsset(id: String) -> MediaAsset? {
        editor.mediaAssets.first { $0.id == id }
    }

    // MARK: - Breadcrumb header

    /// The read model over everything inspectable: engine snapshots (Bible entities, shots) plus the
    /// app-owned timeline and media — so breadcrumbs resolve real names (`Character › Mara`).
    private var objectGraph: ObjectGraph {
        var names: [String: String] = [:]
        var paths: [String: String] = [:]
        for asset in editor.mediaAssets {
            names[asset.id] = asset.libraryDisplayName
            paths[asset.id] = asset.url.path
        }
        if case .projectReference(let id) = editor.inspectedObject, let image = editor.projectReferenceImage(id) {
            names[id] = image.name
        }
        return ObjectGraph.from(
            bible: editor.bible,
            shotlist: editor.shotlist,
            timeline: editor.timeline,
            assetNames: names,
            assetPaths: paths
        )
    }

    private var currentBreadcrumb: ObjectBreadcrumb {
        if editor.isMarqueeSelecting {
            return ObjectBreadcrumb(segments: [.init(label: "\(editor.selectedClipIds.count) selected", object: nil)])
        }
        if isMultiClipSelection {
            return ObjectBreadcrumb(segments: [.init(label: "\(editor.selectedClipIds.count) clips", object: nil)])
        }
        if let object = editor.inspectedObject {
            return objectGraph.breadcrumb(for: object)
        }
        return ObjectBreadcrumb(segments: [])
    }

    /// A plain label, not a control bar: the breadcrumb *describes* the inspected object (context),
    /// it doesn't navigate — so it wears no raised band and no border (docs/UI_UX_CONCEPT.md §3).
    @ViewBuilder
    private var breadcrumbHeader: some View {
        let crumb = currentBreadcrumb
        if !crumb.segments.isEmpty {
            HStack(spacing: AppTheme.Spacing.xxs) {
                ForEach(Array(crumb.segments.enumerated()), id: \.offset) { index, segment in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                            .foregroundStyle(AppTheme.Text.mutedColor)
                    }
                    let isLast = index == crumb.segments.count - 1
                    let label = Text(segment.label)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: isLast ? .semibold : .regular)
                        .foregroundStyle(isLast ? AppTheme.Text.primaryColor : AppTheme.Text.tertiaryColor)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    // Parent segments that resolve to an object navigate to it — the graph's payoff.
                    if !isLast, let target = segment.object {
                        Button { editor.inspectedObject = target } label: { label }
                            .buttonStyle(.plain)
                    } else {
                        label
                    }
                }
                Spacer(minLength: 0)
            }
            .background {
                if WorkspaceUIAcceptance.isRequested {
                    AppRelaunchClickProbe(identifier: "inspector.breadcrumb", acceptanceText: crumb.flatText)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.top, AppTheme.Spacing.smMd)
            .padding(.bottom, AppTheme.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyInspectorState: some View {
        WorkspaceStateView(message: "Select a clip or asset to inspect it", systemImage: "cursorarrow.rays") {}
    }

    /// Entity/shot/look objects are worked on in the Project cockpit; the Inspector offers the jump.
    /// (Dedicated entity/shot inspectors are Phase B.)
    private func cockpitObjectTeaser(_ object: InspectedObject) -> some View {
        let target: CockpitTab = switch object {
        case .shot, .shotUse: .shotlist
        default: .bible
        }
        return VStack(spacing: AppTheme.Spacing.smMd) {
            Spacer()
            Text(currentBreadcrumb.flatText)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .multilineTextAlignment(.center)
            Button("Open in Project", systemImage: "arrow.right") {
                editor.revealCockpit(target)
            }
            .buttonStyle(.capsule(.secondary))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppTheme.Spacing.lg)
    }


    private func resolvePreferredTab() {
        let isSingleText = selectedVisualClips.count + selectedAudioClips.count == 1
            && selectedVisualClip?.mediaType == .text
        if isSingleText {
            preferredTab = .text
        } else if preferredTab == .text {
            preferredTab = .video
        }
        editor.cropEditingActive = false
    }

    // MARK: - Metadata rows (shared by the clip/asset inspectors)

    private func metadataSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            InspectorSectionHeading(title: title)
            VStack(spacing: AppTheme.Spacing.sm) {
                content()
            }
        }
    }

    private func plainMetadataRow(
        label: String,
        value: String,
        valueHelp: String? = nil,
        stacked: Bool = false
    ) -> some View {
        InspectorFormRow(label: label, stacked: stacked) {
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .multilineTextAlignment(.trailing)
                .lineLimit(stacked ? 3 : nil)
                .truncationMode(stacked ? .middle : .tail)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(valueHelp ?? value)
        }
        .frame(minHeight: AppTheme.IconSize.md)
    }

    // MARK: - Clip Inspector

    private var availableTabs: [ClipTab] {
        let visuals = selectedVisualClips
        let audios = selectedAudioClips
        let nonText = nonTextVisualClips
        let isSingle = visuals.count + audios.count == 1
        let isSingleText = isSingle && visuals.first?.mediaType == .text

        var tabs: [ClipTab] = []
        if isSingleText { tabs.append(.text) }
        if !nonText.isEmpty {
            tabs.append(.video)
            tabs.append(.effects)
        }
        if !audios.isEmpty { tabs.append(.audio) }
        if aiEditEligible { tabs.append(.ai) }
        return tabs
    }

    /// True when the selection resolves to a single AI-editable visual clip.
    /// A linked video+audio pair counts as one
    private var aiEditEligible: Bool {
        let visuals = selectedVisualClips
        let audios = selectedAudioClips
        guard visuals.count == 1, resolvedClipAsset != nil else { return false }
        if audios.isEmpty { return true }
        let partners = Set(editor.linkedPartnerIds(of: visuals[0].id))
        return audios.allSatisfy { partners.contains($0.id) }
    }

    /// Tab the view actually renders (preferred if valid, else first available).
    private var activeTab: ClipTab? {
        let tabs = availableTabs
        return tabs.contains(preferredTab) ? preferredTab : tabs.first
    }

    /// The visual-or-image MediaAsset backing the currently selected visual clip.
    private var resolvedClipAsset: MediaAsset? {
        guard let clip = selectedVisualClip, clip.mediaType.isVisual else { return nil }
        return editor.mediaAssets.first { $0.id == clip.mediaRef }
    }

    var nonTextVisualClips: [Clip] {
        selectedVisualClips.filter { $0.mediaType != .text }
    }

    @ViewBuilder
    private func clipInspectorContent() -> some View {
        let tabs = availableTabs
        VStack(spacing: AppTheme.Spacing.none) {
            if tabs.count > 1 {
                tabBar(tabs)
            }
            Group {
                if activeTab == .ai, let asset = resolvedClipAsset {
                    AIEditTab(asset: asset, clipId: selectedVisualClip?.id)
                } else if activeTab == .effects {
                    ScrollView { effectsTabContent() }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                            switch activeTab {
                            case .text:
                                if let v = selectedVisualClip, v.mediaType == .text { TextTab(clip: v) }
                            case .video:
                                videoTabContent()
                            case .audio:
                                audioTabContent()
                            case .effects, .ai, .none:
                                EmptyView()
                            }
                            if !selectedVisualClips.isEmpty {
                                InspectorSection("Compositing") {
                                    InspectorRow(icon: "square.on.square", label: "Blend Mode") {
                                        ClipBlendModePicker(clips: selectedVisualClips)
                                    }
                                }
                            }
                            if editor.selectedClipIds.count == 1,
                               let clip = editor.selectedClipIds.first.flatMap({ editor.clipFor(id: $0) }),
                               let source = editor.mediaAssets.first(where: { $0.id == clip.mediaRef }) {
                                AssetProvenanceSection(asset: source)
                            }
                        }
                        .padding(AppTheme.Spacing.lg)
                    }
                }
            }
            if activeTab == .video || activeTab == .audio || activeTab == .effects {
                keyframesToggleBar(
                    enabled: activeTab != .audio
                        ? nonTextVisualClips.count == 1
                        : selectedAudioClips.count == 1
                )
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.vertical, AppTheme.Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .background(AppTheme.Background.surfaceColor)
            }
        }
    }

    private func tabBar(_ tabs: [ClipTab]) -> some View {
        genericTabBar(titles: tabs.map(\.rawValue), selected: activeTab?.rawValue) { title in
            if let tab = tabs.first(where: { $0.rawValue == title }) { preferredTab = tab }
        }
    }

    private func assetTabBar(_ tabs: [AssetTab]) -> some View {
        genericTabBar(titles: tabs.map(\.rawValue), selected: preferredAssetTab.rawValue) { title in
            if let tab = tabs.first(where: { $0.rawValue == title }) { preferredAssetTab = tab }
        }
    }

    private func genericTabBar(
        titles: [String], selected: String?,
        raisedBackground: Bool = false,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        SegmentedTabBar(
            titles: titles, selected: selected,
            raisedBackground: raisedBackground,
            accentedTitles: [ClipTab.ai.rawValue],
            acceptanceProbePrefix: "inspector.tab",
            onSelect: onSelect
        )
    }

    @ViewBuilder
    private func videoTabContent() -> some View {
        let clips = nonTextVisualClips
        let single = clips.count == 1 ? clips.first : nil
        let kfVisible = single != nil && editor.keyframesPanelVisible

        InspectorKeyframesContent(isPresented: kfVisible) {
            if kfVisible {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    transformSection(clips: clips)
                    speedSection(clips: clips + selectedAudioClips)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                transformSection(clips: clips)
                speedSection(clips: clips + selectedAudioClips)
            }
        } keyframes: {
            if let clip = single {
                KeyframesPanel(clip: clip)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .inspectorKeyframeAccessoryColumn(single != nil)
    }

    func keyframesToggleBar(enabled: Bool) -> some View {
        let on = editor.keyframesPanelVisible
        return HStack {
            Spacer()
            Button {
                editor.keyframesPanelVisible.toggle()
            } label: {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Image(systemName: on ? "diamond.fill" : "diamond")
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    Text("Keyframes")
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                }
            }
            .buttonStyle(.capsule(.secondary, isSelected: on))
            .disabled(!enabled)
            .help(enabled ? (on ? "Hide keyframe timeline" : "Show keyframe timeline") : "Select a single clip to enable")
            .background {
                AppRelaunchClickProbe(
                    identifier: "inspector.keyframes",
                    acceptanceState: on
                )
            }
        }
    }

    @ViewBuilder
    func speedSection(clips: [Clip]) -> some View {
        if !clips.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                sectionTitleLabel(title: "Playback")
                propertyRow(label: "Speed") {
                    ScrubbableNumberField(
                        value: sharedClipValue(clips) { $0.speed },
                        range: 0.25...4.0,
                        format: "%.2f",
                        valueSuffix: "x",
                        accessibilityName: "Speed",
                        dragSensitivity: 0.01,
                        fieldWidth: AppTheme.ComponentSize.scrubFieldStandard,
                        onChanged: { newVal in
                            for c in clips { editor.applyClipSpeed(clipId: c.id, newSpeed: newVal) }
                        }
                    ) { newVal in
                        editor.commitClipSpeed(ids: clips.map(\.id), newSpeed: newVal)
                    }
                }
            }
        }
    }

    func commitToClips(_ clips: [Clip], actionName: String, _ commit: (Clip) -> Void) {
        editor.undoManager?.beginUndoGrouping()
        for c in clips { commit(c) }
        editor.undoManager?.setActionName(actionName)
        editor.undoManager?.endUndoGrouping()
    }

    // MARK: - Transform Section

    @ViewBuilder
    private func transformSection(clips: [Clip]) -> some View {
        let single = clips.count == 1 ? clips.first : nil
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            transformHeader(clips: clips)
                .frame(height: AppTheme.Timeline.keyframeHeaderHeight, alignment: .leading)
            if transformExpanded {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    animatableRow(label: "Position", clipId: single?.id, property: .position) {
                        InspectorPositionFields(clips: clips)
                    }
                    animatableRow(label: "Scale", clipId: single?.id, property: .scale) {
                        scaleScrubField(clips: clips)
                    }
                    animatableRow(label: "Rotation", clipId: single?.id, property: .rotation) {
                        rotationScrubField(clips: clips)
                    }
                    animatableRow(label: "Opacity", clipId: single?.id, property: .opacity) {
                        opacityScrubField(clips: clips)
                    }
                    cropRow(single: single)
                    flipRow(clips: clips)
                }
                .padding(.leading, sectionContentIndent)
            }
        }
    }

    /// Property row with an optional keyframe stamp button after the value field.
    @ViewBuilder
    func animatableRow<Fields: View>(
        label: String,
        clipId: String?,
        property: AnimatableProperty,
        @ViewBuilder fields: @escaping () -> Fields
    ) -> some View {
        InspectorAnimatableFormRow(label: label, showsAccessory: clipId != nil) {
            fields()
        } accessory: {
            if let clipId {
                keyframeControls(clipId: clipId, property: property)
            }
        }
    }

    private func keyframeControls(clipId: String, property: AnimatableProperty) -> some View {
        let frame = editor.activeFrame
        let inRange = editor.clipFor(id: clipId)?.contains(timelineFrame: frame) ?? false
        let onKeyframe = editor.hasKeyframe(clipId: clipId, property: property, at: frame)
        let prev = editor.previousKeyframeFrame(clipId: clipId, property: property, before: frame)
        let next = editor.nextKeyframeFrame(clipId: clipId, property: property, after: frame)
        return HStack(spacing: AppTheme.Spacing.none) {
            keyframeNavButton(systemName: "chevron.left", help: "Go to previous keyframe", enabled: prev != nil) {
                if let f = prev { editor.seekToFrame(f) }
            }
            .reviewAcceptanceProbe("editing.keyframe." + property.rawValue + ".previous", state: prev != nil)
            Button {
                if onKeyframe {
                    editor.removeKeyframe(clipId: clipId, property: property, at: frame)
                } else {
                    editor.stampKeyframe(clipId: clipId, property: property, frame: frame)
                }
            } label: {
                Image(systemName: onKeyframe ? "diamond.fill" : "diamond")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
            }
            .buttonStyle(ToolbarIconButtonStyle(isSelected: onKeyframe))
            .disabled(!inRange)
            .reviewAcceptanceProbe("editing.keyframe." + property.rawValue + ".stamp", state: inRange)
            .accessibilityLabel(onKeyframe ? "Remove keyframe" : "Add keyframe")
            .help(!inRange ? "Move playhead inside the clip"
                  : onKeyframe ? "Remove keyframe at playhead"
                  : "Add keyframe at playhead")
            keyframeNavButton(systemName: "chevron.right", help: "Go to next keyframe", enabled: next != nil) {
                if let f = next { editor.seekToFrame(f) }
            }
            .reviewAcceptanceProbe("editing.keyframe." + property.rawValue + ".next", state: next != nil)
        }
    }

    func keyframeNavButton(
        systemName: String,
        help: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
        }
        .buttonStyle(ToolbarIconButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(help)
        .help(help)
    }

    /// Rows sit flush-left under their uppercase section header.
    var sectionContentIndent: CGFloat { 0 }

    private func transformHeader(clips: [Clip]) -> some View {
        collapsibleHeader(
            title: "Transform",
            expanded: transformExpanded,
            onToggle: { transformExpanded.toggle() },
            resetHelp: transformExpanded ? "Reset transform" : nil,
            onReset: transformExpanded ? {
                commitToClips(clips, actionName: "Reset Transform") { c in
                    editor.commitClipProperty(clipId: c.id) {
                        $0.transform = Transform()
                        $0.opacity = 1
                        $0.opacityTrack = nil
                        $0.positionTrack = nil
                        $0.scaleTrack = nil
                        $0.rotationTrack = nil
                        $0.resetFades()
                    }
                }
            } : nil
        )
    }

    @ViewBuilder
    private func scaleScrubField(clips: [Clip]) -> some View {
        ScrubbableNumberField(
            value: sharedClipValue(clips) { $0.sizeAt(frame: editor.activeFrame).width },
            range: 0.01...(.infinity),
            displayMultiplier: 100,
            format: "%.0f",
            valueSuffix: "%",
            accessibilityName: "Scale",
            fieldWidth: AppTheme.ComponentSize.scrubFieldStandard,
            onChanged: { newVal in
                for c in clips { editor.applyScale(clipId: c.id, newScale: newVal) }
            }
        ) { newVal in
            editor.undoManager?.beginUndoGrouping()
            for c in clips { editor.commitScale(clipId: c.id, newScale: newVal) }
            editor.undoManager?.setActionName("Change Scale")
            editor.undoManager?.endUndoGrouping()
        }
    }

    @ViewBuilder
    private func rotationScrubField(clips: [Clip]) -> some View {
        ScrubbableNumberField(
            value: sharedClipValue(clips) { $0.rotationAt(frame: editor.activeFrame) },
            range: -3600...3600,
            displayMultiplier: 1,
            format: "%.0f",
            valueSuffix: "°",
            accessibilityName: "Rotation",
            fieldWidth: AppTheme.ComponentSize.scrubFieldStandard,
            onChanged: { newVal in
                for c in clips { editor.applyRotation(clipId: c.id, valueDeg: newVal) }
            }
        ) { newVal in
            editor.undoManager?.beginUndoGrouping()
            for c in clips { editor.commitRotation(clipId: c.id, valueDeg: newVal) }
            editor.undoManager?.setActionName("Change Rotation")
            editor.undoManager?.endUndoGrouping()
        }
    }

    @ViewBuilder
    private func opacityScrubField(clips: [Clip]) -> some View {
        ScrubbableNumberField(
            value: sharedClipValue(clips) { $0.rawOpacityAt(frame: editor.activeFrame) },
            range: 0...1,
            displayMultiplier: 100,
            format: "%.0f",
            valueSuffix: "%",
            accessibilityName: "Opacity",
            fieldWidth: AppTheme.ComponentSize.scrubFieldStandard,
            onChanged: { newVal in
                for c in clips { editor.applyOpacity(clipId: c.id, value: newVal) }
            }
        ) { newVal in
            editor.undoManager?.beginUndoGrouping()
            for c in clips { editor.commitOpacity(clipId: c.id, value: newVal) }
            editor.undoManager?.setActionName("Change Opacity")
            editor.undoManager?.endUndoGrouping()
        }
    }

    // MARK: - Section helpers

    private func collapsibleHeader(
        title: String,
        expanded: Bool,
        onToggle: @escaping () -> Void,
        resetHelp: String? = nil,
        onReset: (() -> Void)? = nil
    ) -> some View {
        InspectorSectionHeading(title: title, expanded: expanded, onToggle: onToggle) {
            if let onReset {
                resetButton(onReset: onReset, help: resetHelp)
            }
        }
    }

    func sectionTitleLabel(title: String) -> some View {
        InspectorSectionLabel(title: title)
    }

    func resetButton(onReset: @escaping () -> Void, help: String?) -> some View {
        Button(action: onReset) {
            Image(systemName: "arrow.counterclockwise")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.IconSize.md, height: AppTheme.IconSize.md)
                .hoverHighlight()
        }
        .buttonStyle(.plain)
        .help(help ?? "Reset")
        .accessibilityLabel(help ?? "Reset")
        .reviewAcceptanceProbe("inspector.reset." + (help ?? "Reset"))
    }

    func propertyRow<Trailing: View>(
        label: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        InspectorFormRow(label: label, trailing: trailing)
    }

    // MARK: - Flip

    @ViewBuilder
    private func flipRow(clips: [Clip]) -> some View {
        let activeH = clips.first?.transform.flipHorizontal ?? false
        let activeV = clips.first?.transform.flipVertical ?? false
        propertyRow(label: "Flip") {
            HStack(spacing: AppTheme.Spacing.xs) {
                iconToggleButton(
                    systemName: "arrow.left.and.right",
                    isOn: activeH,
                    help: activeH ? "Remove horizontal flip" : "Flip horizontally"
                ) {
                    let newValue = !activeH
                    commitToClips(clips, actionName: "Flip Horizontal") { c in
                        editor.commitClipProperty(clipId: c.id) { $0.transform.flipHorizontal = newValue }
                    }
                }
                iconToggleButton(
                    systemName: "arrow.up.and.down",
                    isOn: activeV,
                    help: activeV ? "Remove vertical flip" : "Flip vertically"
                ) {
                    let newValue = !activeV
                    commitToClips(clips, actionName: "Flip Vertical") { c in
                        editor.commitClipProperty(clipId: c.id) { $0.transform.flipVertical = newValue }
                    }
                }
            }
        }
        .frame(minHeight: AppTheme.Timeline.keyframeRowHeight)
    }

    private func iconToggleButton(
        systemName: String,
        isOn: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
        }
        .buttonStyle(ToolbarIconButtonStyle(isSelected: isOn))
        .accessibilityLabel(help)
        .help(help)
        .reviewAcceptanceProbe("inspector.transform." + systemName, text: isOn ? "on" : "off")
    }

    // MARK: - Crop

    @ViewBuilder
    private func cropRow(single: Clip?) -> some View {
        let editing = editor.cropEditingActive && single != nil
        let disabled = single == nil
        InspectorAnimatableFormRow(label: "Crop", showsAccessory: single != nil) {
            InspectorAdaptiveControlPair(spacing: AppTheme.Spacing.sm) {
                iconToggleButton(
                    systemName: "crop",
                    isOn: editing,
                    help: disabled ? "Crop applies to one clip at a time"
                          : editing ? "Stop editing crop on canvas"
                          : "Edit crop on canvas"
                ) {
                    editor.cropEditingActive.toggle()
                }
                .disabled(disabled)
                .reviewAcceptanceProbe("inspector.crop.edit", state: !disabled, text: editing ? "editing" : "idle")
            } second: {
                cropMenu(single: single)
            }
        } accessory: {
            if let cid = single?.id {
                keyframeControls(clipId: cid, property: .crop)
            }
        }
    }

    @ViewBuilder
    private func cropMenu(single: Clip?) -> some View {
        let active = editor.cropAspectLock
        Menu {
            ForEach(CropAspectLock.allCases, id: \.self) { preset in
                Button {
                    if let clip = single { applyCropPreset(preset, on: clip) }
                } label: {
                    if preset == active {
                        Label(preset.label, systemImage: "checkmark")
                    } else {
                        Text(preset.label)
                    }
                }
            }
        } label: {
            InspectorCropAspectLabel(label: active.label)
        }
        .menuStyle(.borderlessButton)
        .tint(AppTheme.Text.secondaryColor)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(single == nil)
        .help("Choose a crop aspect")
    }

    private func applyCropPreset(_ preset: CropAspectLock, on clip: Clip) {
        editor.cropAspectLock = preset
        switch preset {
        case .free:
            // Don't mutate crop; user keeps current shape and drags freely.
            break
        case .original:
            editor.commitCrop(clipId: clip.id, newCrop: Crop())
        default:
            guard let target = preset.pixelAspect else { return }
            editor.commitCrop(clipId: clip.id, newCrop: editor.cropFittingAspect(for: clip, targetPixelAspect: target))
        }
    }

    // MARK: - Media Asset Inspector

    private func mediaAssetInspectorContent(_ asset: MediaAsset) -> some View {
        VStack(spacing: AppTheme.Spacing.none) {
            if editor.workspaceFocus != .edit || !asset.type.isPlaceable {
                Self.assetIdentityHeader(asset, editor: editor)
                    .padding(.horizontal, AppTheme.Spacing.lg)
                    .padding(.vertical, AppTheme.Spacing.md)
            }
            if asset.type.isVisual {
                assetTabBar([.details, .ai])
                if preferredAssetTab == .ai {
                    AIEditTab(asset: asset)
                } else {
                    assetDetailsContent(asset)
                }
            } else {
                assetDetailsContent(asset)
            }
        }
    }

    @ViewBuilder
    private func assetDetailsContent(_ asset: MediaAsset) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                if editor.workspaceFocus == .edit, asset.type.isPlaceable {
                    SourceRangeInspector(asset: asset)
                }

                if editor.workspaceFocus == .media {
                    if asset.type == .image { MediaInspectorImagePreview(asset: asset) }
                    AssetProvenanceSection(asset: asset, mediaDetails: true)
                } else {
                    fileSection(asset)
                    AssetProvenanceSection(asset: asset)
                }

                if editor.workspaceFocus != .media, let origin = asset.origin {
                    metadataSection(title: "Source") {
                        plainMetadataRow(label: "Derived From", value: origin.sourceFilename)
                        plainMetadataRow(label: "Audio Track", value: origin.audioTrackLabel)
                    }
                }

                if editor.workspaceFocus != .media, let gen = asset.generationInput {
                    if GenerationReferencesStrip.hasResolvableReferences(gen, in: editor.mediaAssets) {
                        metadataSection(title: "References") {
                            GenerationReferencesStrip(generationInput: gen)
                        }
                    }

                    metadataSection(title: "Generation Parameters") {
                        if !gen.aspectRatio.isEmpty {
                            plainMetadataRow(label: "Aspect Ratio", value: gen.aspectRatio)
                        }
                        if let resolution = gen.resolution {
                            plainMetadataRow(label: "Resolution", value: resolution)
                        }
                        if gen.duration > 0 {
                            plainMetadataRow(label: "Duration", value: formatDuration(Double(gen.duration)))
                        }
                    }

                    if !gen.prompt.isEmpty {
                        promptSection(prompt: gen.prompt)
                    }
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(editor.workspaceFocus == .media ? asset.id : nil)
    }

    @ViewBuilder
    private func fileSection(_ asset: MediaAsset) -> some View {
        metadataSection(title: "File") {
            plainMetadataRow(label: "Type", value: asset.type.trackLabel)
            plainMetadataRow(label: "Filename", value: asset.userFacingFilename, stacked: true)
            if asset.type != .audio, let width = asset.sourceWidth, let height = asset.sourceHeight {
                plainMetadataRow(label: "Dimensions", value: "\(width) × \(height)")
            }
            if asset.duration > 0 && asset.type != .image {
                plainMetadataRow(label: "Duration", value: formatDuration(asset.duration))
            }
            if let fileSize = fileSize(for: asset.url) {
                plainMetadataRow(label: "Size", value: fileSize)
            }
            if editor.isMediaOffline(asset.id) {
                Button("Relink…", systemImage: "link") { editor.presentRelinkPanel(for: asset) }
                    .buttonStyle(.inlineAction())
                    .disabled(asset.isGenerating)
                    .background { Self.assetAcceptanceProbe(asset, part: "relink", enabled: !asset.isGenerating) }
            }
            Button("Reveal in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([asset.url])
            }
            .buttonStyle(.inlineAction())
            .disabled(editor.isMediaOffline(asset.id) || asset.isGenerating)
            .background { Self.assetAcceptanceProbe(asset, part: "reveal", enabled: !editor.isMediaOffline(asset.id) && !asset.isGenerating) }
        }
    }

    static func assetIdentityHeader(_ asset: MediaAsset, editor: EditorViewModel) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(asset.libraryDisplayName)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if editor.workspaceFocus != .media, asset.libraryDisplayName != asset.userFacingFilename {
                Text(asset.userFacingFilename)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if editor.workspaceFocus == .media {
                WrapLayout(spacing: AppTheme.Spacing.sm) {
                    Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }
                        .buttonStyle(.capsule(.secondary, size: .small))
                        .disabled(editor.isMediaOffline(asset.id) || asset.isGenerating)
                        .background { Self.assetAcceptanceProbe(asset, part: "reveal", enabled: !editor.isMediaOffline(asset.id) && !asset.isGenerating) }
                    if let context = editor.selectedObjectRevisionTask {
                        Button("Revise Selection…", systemImage: "pencil") { _ = editor.agentService.stageTask(context) }
                            .buttonStyle(.capsule(.secondary, size: .small))
                            .disabled(editor.agentService.isStreaming || editor.agentService.isComposerBlocked)
                            .reviewAcceptanceProbe("inspector.task.stage", state: !editor.agentService.isStreaming && !editor.agentService.isComposerBlocked,
                                text: context.title)
                    }
                    if editor.isMediaOffline(asset.id) {
                        Button("Relink…", systemImage: "link") { editor.presentRelinkPanel(for: asset) }
                            .buttonStyle(.capsule(.secondary, size: .small)).disabled(asset.isGenerating)
                            .background { Self.assetAcceptanceProbe(asset, part: "relink", enabled: !asset.isGenerating) }
                    }
                }
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(asset.type.trackLabel)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                if asset.generationInput != nil { aiBadge }
                if editor.isMediaOffline(asset.id) {
                    Label("Offline", systemImage: "exclamationmark.triangle")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                Spacer(minLength: AppTheme.Spacing.none)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Self.assetAcceptanceProbe(asset, part: "identity", enabled: editor.isMediaOffline(asset.id)) }
    }

    @ViewBuilder
    private static func assetAcceptanceProbe(_ asset: MediaAsset, part: String, enabled: Bool) -> some View {
        if WorkspaceUIAcceptance.isRequested {
            AppRelaunchClickProbe(identifier: "asset.\(asset.id).\(part)", acceptanceState: enabled,
                acceptanceText: asset.libraryDisplayName)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
        }
    }

    private static var aiBadge: some View {
        Text("AI")
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.bold)
            .tracking(AppTheme.Tracking.wide)
            .foregroundStyle(AppTheme.aiGradient)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xxs)
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.muted), lineWidth: AppTheme.BorderWidth.hairline)
            )
    }

    private func promptSection(prompt: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text("PROMPT")
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                    .tracking(AppTheme.Tracking.wide)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                Spacer()
                PromptCopyButton(text: prompt)
            }
            Text(prompt)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metadataRow(_ icon: String, label: String, value: String) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: icon)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .frame(width: AppTheme.IconSize.xs)
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            Spacer()
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }


    // MARK: - Helpers

    private var selectedVisualClips: [Clip] {
        guard !editor.selectedClipIds.isEmpty else { return [] }
        var out: [Clip] = []
        for track in editor.timeline.tracks {
            for clip in track.clips where editor.selectedClipIds.contains(clip.id) && clip.mediaType.isVisual {
                out.append(clip)
            }
        }
        return out
    }

    var selectedAudioClips: [Clip] {
        guard !editor.selectedClipIds.isEmpty else { return [] }
        var out: [Clip] = []
        for track in editor.timeline.tracks {
            for clip in track.clips where editor.selectedClipIds.contains(clip.id) && clip.mediaType == .audio {
                out.append(clip)
            }
        }
        return out
    }

    private var selectedVisualClip: Clip? { selectedVisualClips.first }
    private var selectedAudioClip: Clip? { selectedAudioClips.first }

    private func fileSize(for url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int64 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}

func sharedClipValue<T: Equatable>(_ clips: [Clip], _ extract: (Clip) -> T) -> T? {
    guard let first = clips.first else { return nil }
    let v = extract(first)
    for c in clips.dropFirst() where extract(c) != v { return nil }
    return v
}

// MARK: - Volume Scale

/// Maps a linear amplitude multiplier to dB for the volume slider.
/// Below the floor we snap to true 0 (hard mute) and render "-∞ dB".
enum VolumeScale {
    static let floorDb: Double = -60
    static let ceilingDb: Double = 15

    static func dbFromLinear(_ linear: Double) -> Double {
        guard linear > 0 else { return floorDb }
        return min(ceilingDb, max(floorDb, 20 * log10(linear)))
    }

    static func linearFromDb(_ db: Double) -> Double {
        guard db > floorDb else { return 0 }
        return pow(10, min(db, ceilingDb) / 20)
    }
}

struct PromptCopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(action: copy) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(copied ? AppTheme.Text.primaryColor : AppTheme.Text.mutedColor)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(copied ? "Copied" : "Copy prompt")
    }

    private func copy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            copied = false
        }
    }
}
