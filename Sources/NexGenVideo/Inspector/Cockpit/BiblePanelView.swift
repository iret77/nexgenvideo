import AppKit
import NexGenEngine
import SwiftUI

struct BiblePanelView: View {
    @Environment(\.projectPalette) private var palette
    @Environment(EditorViewModel.self) private var editor

    enum Section: String, CaseIterable, Hashable {
        case characters = "Characters"
        case ensembles = "Ensembles"
        case props = "Props"
        case locations = "Locations"
        case look = "Look"
        case references = "Shot references"
    }

    private enum LoadState: Equatable {
        case idle
        case loading(keepsSectionPicker: Bool)
        case loaded(BibleData?)
        case failed(CockpitError)
    }

    @State private var state: LoadState = .idle
    @State private var section: Section = .characters
    /// Guards against a stale reload result overwriting a newer one when the project changes mid-flight.
    @State private var loadToken = 0
    @State private var spatialLocation: BiblePanelSheetTarget?
    @State private var panoramaLocation: BiblePanelSheetTarget?
    @State private var assignedImageHashes: Set<String> = []

    private var sheetContext: BiblePanelSheetTarget.Context {
        .init(home: editor.workingRoot, projectID: editor.projectId, generation: editor.openWorkingCopyGeneration)
    }

    private var canOpenPanorama: Bool {
        sheetContext.isReady && editor.usesProductionPlanningV2
            && !editor.agentService.isStreaming && !editor.agentService.isComposerBlocked
    }

    private var canOpenSpatial: Bool {
        canOpenPanorama && editor.projectState?.nextPhaseName == "bible"
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            if showsSectionPicker { sectionPicker }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: sheetContext) {
            spatialLocation = nil; panoramaLocation = nil
            await load()
        }
        .onChange(of: editor.engineStateRevision) { _, _ in Task { await load(refreshing: true) } }
        .onChange(of: editor.usesProductionPlanningV2) { _, enabled in
            if !enabled {
                spatialLocation = nil; panoramaLocation = nil
                if section == .references { section = .characters }
            }
        }

        .sheet(isPresented: Binding(get: {
            editor.usesProductionPlanningV2 && spatialLocation?.isCurrent(sheetContext) == true
        }, set: { if !$0 { spatialLocation = nil } })) {
            if let target = spatialLocation, target.isCurrent(sheetContext), editor.usesProductionPlanningV2 {
                BibleSpatialViewSheet(home: target.home, locationID: target.locationID, generation: target.context.generation).environment(editor)
            }
        }
        .sheet(isPresented: Binding(get: {
            editor.usesProductionPlanningV2 && panoramaLocation?.isCurrent(sheetContext) == true
        }, set: { if !$0 { panoramaLocation = nil } })) {
            if let target = panoramaLocation, target.isCurrent(sheetContext), editor.usesProductionPlanningV2 {
                LocationPanoramaView(home: target.home, locationID: target.locationID).environment(editor)
            }
        }
    }

    private var showsSectionPicker: Bool {
        switch state {
        case .loaded(.some): true
        case .loaded(nil): !pendingOutputs.isEmpty
        case .loading(let keepsSectionPicker): keepsSectionPicker
        case .idle, .failed: false
        }
    }

    /// Shot references reads its own files, so a refresh keeps it with its unsaved choices, focus and scroll position.
    private var showsShotReferences: Bool {
        guard section == .references else { return false }
        return switch state {
        case .loaded(.some), .loading(keepsSectionPicker: true): true
        case .idle, .loading, .loaded, .failed: false
        }
    }

    @ViewBuilder
    private var content: some View {
        if showsShotReferences { ProductionObligationView() } else { stateContent }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch state {
        case .idle, .loading:
            centered { ProgressView().controlSize(.small) }
        case .failed(let error):
            CockpitStateView.error(error, title: "Couldn't load references",
                                   subject: "references",
                                   activePack: InstalledPack.named(editor.activePluginName),
                                   startProduction: { editor.startProduction() },
                                   isStarting: editor.productionStarting, hasProduction: editor.hasProductionPipeline) { Task { await load() } }
        case .loaded(nil):
            if !pendingOutputs.isEmpty {
                ScrollView { pendingSheets.padding(AppTheme.Spacing.lg) }
            } else if let work = editor.phaseWork(for: "bible") {
                PhaseWorkingView(work: work)
            } else {
                emptyState(
                    icon: "book.closed",
                    title: "No references yet",
                    message: "This project has no production references yet."
                )
            }
        case .loaded(.some(let bible)):
            loadedBody(bible)
        }
    }

    private func loadedBody(_ bible: BibleData) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                pendingSheets
                switch section {
                case .characters: entityList(bible.characters, kind: .character)
                case .ensembles: entityList(bible.ensembles, kind: .ensemble)
                case .props: entityList(bible.props, kind: .prop)
                case .locations: entityList(bible.locations, kind: .location)
                case .look: lookContent(bible.look)
                case .references: EmptyView()
                }
            }
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.vertical, AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sectionPicker: some View {
        // Six equal-width segments exceed the center column at the minimum window size.
        ViewThatFits(in: .horizontal) {
            sectionChoices.pickerStyle(.segmented)
            sectionChoices.pickerStyle(.menu)
        }
        .padding(.horizontal, AppTheme.Spacing.lg)
        .padding(.top, AppTheme.Spacing.md)
        .padding(.bottom, AppTheme.Spacing.sm)
    }

    private var sectionChoices: some View {
        Picker("Reference section", selection: $section) {
            ForEach(Section.allCases.filter { $0 != .references || editor.usesProductionPlanningV2 }, id: \.self) {
                let count = pendingOutputs(for: $0).count
                Text(count == 0 ? $0.rawValue : "\($0.rawValue) (\(count) pending)").tag($0)
            }
        }
        .reviewAcceptanceProbe("bible.section", text: pendingOutputs(for: section).isEmpty ? section.rawValue
            : "\(section.rawValue) (\(pendingOutputs(for: section).count) pending)")
        .labelsHidden()
    }

    private var pendingOutputs: [GeneratedImageQuestion.Output] {
        guard let question = editor.agentService.pendingDialog?.generatedImageQuestion ?? editor.generatedImageQuestion,
              question.projectKey == editor.projectId, question.outputs.allSatisfy({ $0.image.home == editor.workingRoot }),
              editor.projectState?.nextPhaseName == "bible" else { return [] }
        return question.outputs.filter { !assignedImageHashes.contains($0.image.sha256 ?? "") }
    }

    private func pendingOutputs(for section: Section) -> [GeneratedImageQuestion.Output] {
        let kind: GenerationSheetSubject.Kind?
        switch section {
        case .characters: kind = .character
        case .ensembles: kind = .ensemble
        case .props: kind = .prop
        case .locations: kind = .location
        default: return []
        }
        return pendingOutputs.filter { $0.subject?.kind == kind || $0.subject == nil }
    }

    private var pendingSheets: some View {
        PendingGeneratedSheetsView(outputs: pendingOutputs(for: section),
            waiting: editor.agentService.pendingDialog?.generatedImageQuestion != nil)
    }

    // MARK: - Entity list

    @ViewBuilder
    private func entityList<Entity: BiblePanelEntity & Identifiable>(_ entities: [Entity], kind: BibleEntityKind) -> some View {
        if entities.isEmpty, pendingOutputs(for: section).isEmpty {
            emptyState(
                icon: "tray",
                title: "None yet",
                message: "No \(section.rawValue.lowercased()) in References."
            )
        } else {
            ForEach(entities) { entity in
                let ref = BibleEntityRef(kind: kind, id: entity.id)
                let isInspected = editor.inspectedObject == .entity(ref)
                BibleEntityCard(entity: entity, projectDir: editor.workingRoot, presentation: .board, reference: ref)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                            .strokeBorder(
                                isInspected ? palette.accent.opacity(AppTheme.Opacity.medium) : AppTheme.Background.clearColor,
                                lineWidth: AppTheme.BorderWidth.medium
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
                if kind == .location, editor.usesProductionPlanningV2 {
                    Button("Panorama and camera views…") {
                        guard canOpenPanorama else { return }
                        panoramaLocation = .init(locationID: ref.id, context: sheetContext)
                    }
                        .buttonStyle(InlineActionButtonStyle())
                        .disabled(!canOpenPanorama)
                        .reviewAcceptanceProbe("bible.panorama.open.\(entity.id)", state: canOpenPanorama)
                    Button("Create camera view…") {
                        guard canOpenSpatial else { return }
                        spatialLocation = .init(locationID: ref.id, context: sheetContext)
                    }
                        .buttonStyle(InlineActionButtonStyle())
                        .disabled(!canOpenSpatial)
                        .help(ReferenceEditingGuidance.message(editor: editor, allowedPhases: ["bible"])
                            ?? (sheetContext.isReady ? "Render a saved location camera, inspect its geometry view and assign it to this location in References."
                                : "Wait for the project session to finish loading."))
                        .reviewAcceptanceProbe("bible.spatial.open.\(entity.id)", state: canOpenSpatial)
                }
            }
        }
    }

    // MARK: - Look

    @ViewBuilder
    private func lookContent(_ look: BibleLook) -> some View {
        if look.isEmpty {
            emptyState(
                icon: "paintpalette",
                title: "No look defined",
                message: "References has no look guide yet."
            )
        } else {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
                ForEach(look.fields, id: \.label) { field in
                    keyValueRow(key: field.label, value: field.value)
                }
            }
            .padding(AppTheme.Spacing.mdLg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .fill(AppTheme.Background.raisedColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(
                        editor.inspectedObject == .look
                            ? palette.accent.opacity(AppTheme.Opacity.medium)
                            : AppTheme.Border.subtleColor,
                        lineWidth: editor.inspectedObject == .look ? AppTheme.BorderWidth.medium : AppTheme.BorderWidth.hairline
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .onTapGesture {
                editor.inspectedObject = .look
                editor.revealInspector()
            }
            .reviewAcceptanceProbe("bible.look.select")
        }
    }

    private func keyValueRow(key: String, value: String) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Text(key)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ComponentSize.cockpitLabelWidth, alignment: .leading)
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - States

    private func emptyState(icon: String, title: String, message: String) -> some View {
        WorkspaceStateView(title: title, message: message, systemImage: icon) {}
    }

    private func centered<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { Spacer(); content(); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Load

    private func load(refreshing: Bool = false) async {
        loadToken += 1
        let token = loadToken, context = sheetContext
        guard let dir = editor.workingRoot else {
            state = .failed(.noProject)
            return
        }
        state = .loading(keepsSectionPicker: refreshing && showsSectionPicker)
        let result = await CockpitDataService.bible(projectDir: dir)
        guard !Task.isCancelled, token == loadToken, context == sheetContext else { return }
        switch result {
        case .success(let bible):
            let hashes = await Task.detached(priority: .utility) { () -> Set<String> in
                guard let bible, let root = DataRootResolver.dataRoot(of: dir) else { return [] }
                return Set(ProductionImage.bibleSheets(bible, home: dir, root: root).compactMap {
                    guard let bytes = try? ProjectReferenceImageLoader.bytes(projectHome: dir, path: $0.path) else { return nil }
                    return FileDigest.sha256(of: bytes)
                })
            }.value
            guard !Task.isCancelled, token == loadToken, context == sheetContext else { return }
            assignedImageHashes = hashes
            state = .loaded(bible)
        case .failure(let error): state = .failed(error)
        }
    }
}

// MARK: - Entity card

struct BibleEntityCard: View {
    let entity: any BiblePanelEntity
    let projectDir: URL?
    enum Presentation { case board, inspector }
    var presentation: Presentation = .inspector
    var reference: BibleEntityRef?
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            if let reference {
                let inspect = {
                    editor.inspectedObject = .entity(reference)
                    editor.revealInspector()
                }
                header
                    .contentShape(Rectangle())
                    .onTapGesture(perform: inspect)
                    .accessibilityAction(named: "Inspect \(entity.name)", inspect)
            } else {
                header
            }

            if !entity.sheets.isEmpty {
                labeledBlock(label: "REFERENCE SHEETS") { sheetGrid(entity.sheets) }
            }

            if presentation == .inspector, let ensemble = entity as? BibleEnsemble {
                membersRow(ensemble)
            }

            if presentation == .inspector, !entity.visualPrompt.trimmingCharacters(in: .whitespaces).isEmpty {
                labeledBlock(label: "VISUAL PROMPT") {
                    PromptTextBlock(text: entity.visualPrompt, subject: entity.id)
                }
            }

            if presentation == .inspector, !entity.attributes.isEmpty {
                labeledBlock(label: "ATTRIBUTES") {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        ForEach(entity.attributes) { attr in
                            if entity is BibleLocation, attr.key == StoryboardLocationMapping.attribute {
                                storyboardSettings(attr.value)
                            } else {
                                attributeRow(key: attr.key, value: attr.value)
                            }
                        }
                    }
                }
            }

            if presentation == .board {
                if let location = entity as? BibleLocation,
                   let settings = location.attributes.first(where: { $0.key == StoryboardLocationMapping.attribute }) {
                    storyboardSettings(settings.value)
                        .reviewAcceptanceProbe("bible.location-mapping." + location.id, text: settings.value)
                }
                if entity.sheets.isEmpty {
                    Text("No reference sheets")
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .fill(AppTheme.Background.raisedColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text(entity.name.isEmpty ? entity.id : entity.name)
                .interfaceFont(size: AppTheme.Typography.reading, weight: AppTheme.FontWeight.semibold)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Text(entity.id)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium, design: .monospaced)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .lineLimit(1)
                .background {
                    if presentation == .board, let reference {
                        AppTheme.Background.clearColor.reviewAcceptanceProbe("bible.entity.select." + reference.kind.rawValue + "." + reference.id)
                    }
                }
        }
    }

    @ViewBuilder
    private func membersRow(_ ensemble: BibleEnsemble) -> some View {
        let count = ensemble.memberCount
        let desc = ensemble.membersDescription.trimmingCharacters(in: .whitespaces)
        if count != nil || !desc.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                if let count {
                    Text("\(count) members")
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
                if !desc.isEmpty {
                    Text(desc)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func storyboardSettings(_ value: String) -> some View {
        let label = String(localized: "Storyboard settings")
        return labeledBlock(label: label) {
            Text(verbatim: value)
                .interfaceFont(size: AppTheme.Typography.metadata, design: .monospaced)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(label)
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
    }

    private func attributeRow(key: String, value: String) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Text(key)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .frame(width: AppTheme.ComponentSize.cockpitLabelWidth, alignment: .leading)
            Text(value)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func sheetGrid(_ sheets: [BibleSheet]) -> some View {
        if presentation == .inspector {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                sheetControls(sheets)
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.ComponentSize.sheetTileMinWidth),
                spacing: AppTheme.Spacing.sm)], alignment: .leading, spacing: AppTheme.Spacing.sm) {
                sheetControls(sheets)
            }
        }
    }

    @ViewBuilder
    private func sheetControls(_ sheets: [BibleSheet]) -> some View {
        ForEach(sheets) { sheet in
            if let projectDir, let reference,
               let root = DataRootResolver.dataRoot(of: projectDir) {
                let image = ProductionImage.bibleSheet(sheet, entity: entity, reference: reference, home: projectDir, root: root)
                let gallery = editor.bible.map { ProductionImage.bibleSheets($0, home: projectDir, root: root) } ?? []
                ProductionImageThumbnail(image: image, images: gallery.contains(where: { $0.id == image.id }) ? gallery : [image],
                    probe: (presentation == .inspector ? "bible.inspector.sheet." : "bible.sheet.")
                        + reference.kind.rawValue + "." + reference.id + "." + sheet.key,
                    fitsColumn: presentation == .inspector)
                    .id(sheet.path)
            } else {
                SheetThumbnailView(label: sheet.key, path: sheet.path, projectDir: projectDir)
            }
        }
    }

    private func labeledBlock<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .foregroundStyle(AppTheme.Text.mutedColor)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Sheet thumbnail

struct SheetThumbnailView: View {
    let label: String
    let path: String
    let projectDir: URL?
    var tileHeight: CGFloat = AppTheme.ComponentSize.sheetTileHeight
    var dataRoot: URL? = nil
    var expectedSHA256: String? = nil
    var fitsColumn = false
    var showsLabel = true
    var fitsHeight = false
    var imageSizeChanged: ((CGSize) -> Void)? = nil
    var helpText: String? = nil
    @State private var columnWidth: CGFloat = AppTheme.ComponentSize.sheetTileMinWidth
    @State private var aspect: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            ProjectReferenceImageView(projectHome: projectDir, path: path, compact: true, expectedSHA256: expectedSHA256,
                dataRoot: dataRoot, onImageLoaded: { size in
                    if size.height > 0 { aspect = size.width / size.height }
                    imageSizeChanged?(size)
                })
                .frame(height: fitsColumn ? min(AppTheme.Layout.inputPreviewMaxHeight, columnWidth / max(aspect, 0.01)) : tileHeight)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            if showsLabel {
                Text(label)
                    .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
            }
        }
        .frame(width: fitsHeight ? tileHeight * aspect : nil)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
        .help(helpText ?? label)
    }
}
