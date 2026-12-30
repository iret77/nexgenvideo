import NexGenEngine
import SwiftUI

struct ScriptPanelView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var review: ProductionPlanningPresentation.ScriptReview?
    @State private var failure: String?
    @State private var loading = false
    @State private var loadGeneration = UUID()
    @State private var editing: SceneEdit?
    @State private var expandedScenes: Set<String> = []
    @State private var fullScriptExpanded = false
    @State private var reviewHome: URL?

    private struct SceneEdit: Identifiable {
        let id = UUID()
        let script: ScriptV1
        let scene: ScriptV1.Scene
        let home: URL
    }

    private var editable: Bool {
        guard review != nil, editor.projectState?.nextPhaseName == "script",
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    private var editingGuidance: String {
        if review == nil, loading { return "Loading Script…" }
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
            return "Open a project to edit its Script."
        }
        if let phase = editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) {
            return "Wait for \(PhaseDisplay.label(phase)) to finish before editing the Script."
        }
        if editor.projectState?.phases.first(where: { $0.phase == "script" })?.approved == true {
            if editor.agentService.isComposerBlocked {
                return "The Script is approved. Respond to the pending decision below before requesting a revision."
            }
            if editor.agentService.isStreaming || editor.agentService.currentSpendRun != nil
                || editor.generationBatchCoordinator.activeBatchID != nil {
                return "The Script is approved. Wait for the current task to finish, then choose ‘Revise Script…’ below."
            }
            return "Choose ‘Revise Script…’ below to edit an approved scene."
        }
        if let next = editor.projectState?.nextPhaseName, next != "script" {
            return "Complete \(PhaseDisplay.label(next)) before editing the Script."
        }
        return "The workflow state is unavailable. Reopen this project to check whether Script editing is available."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                if loading, review == nil { ProgressView().controlSize(.small) }
                if let failure {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload Script") { Task { await load() } }.buttonStyle(InlineActionButtonStyle())
                } else if let review {
                    let script = review.script
                    if !editable {
                        Text(editingGuidance).foregroundStyle(AppTheme.Text.secondaryColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ScriptSummaryView(review: review, editable: editable, editingGuidance: editingGuidance,
                                      expandedScenes: $expandedScenes, fullScriptExpanded: $fullScriptExpanded) { scene in
                        if let home = editor.workingRoot { editing = .init(script: script, scene: scene, home: home) }
                    }
                } else if let work = editor.phaseWork(for: "script") {
                    PhaseWorkingView(work: work)
                } else if !loading {
                    CockpitStateView.empty(icon: "doc.text", title: "No Script yet",
                        message: "The Script turns the approved Treatment into scenes and actions for the Storyboard.")
                }
            }
            .interfaceFont(size: AppTheme.Typography.ui)
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .reviewAcceptanceProbe("script.workspace")
        .sheet(item: $editing) { item in ScriptSceneEditor(script: item.script, scene: item.scene, home: item.home).environment(editor) }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
        .onChange(of: [editor.workingRoot?.path, shownSHA256], initial: true) { _, _ in
            editor.storyPanelDrafts.shownScript = .init(sha256: shownSHA256)
        }
        .onDisappear { editor.storyPanelDrafts.shownScript = nil }
    }

    /// The Script file on screen, nil while none of this project is.
    private var shownSHA256: String? { reviewHome == editor.workingRoot ? review?.sha256 : nil }

    private func load() async {
        let home = editor.workingRoot
        let generation = UUID()
        loadGeneration = generation
        // The shown Script stays until the new one is read, so a refresh never takes a scene away under a click.
        if reviewHome != home { review = nil; expandedScenes = []; fullScriptExpanded = false }
        failure = nil; loading = true
        defer { if loadGeneration == generation { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home) else { review = nil; return }
        do {
            _ = try ProjectPackGate.requireLiveMutation(projectURL: home, declaredPack: editor.declaredPluginName,
                declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent(ScriptV1.currentPath).path) else { review = nil; return }
            let value = try await Task.detached(priority: .userInitiated) { try ProductionPlanningPresentation.scriptReview(dataRoot: root) }.value
            guard !Task.isCancelled, editor.workingRoot == home, loadGeneration == generation else { return }
            review = value
            reviewHome = home
        } catch {
            guard !Task.isCancelled, editor.workingRoot == home, loadGeneration == generation else { return }
            review = nil
            failure = error.localizedDescription
        }
    }
}

/// The Script step: one sentence of summary, the song spine, one card per scene with its song range and one line,
/// the actions behind a per-scene disclosure and the full summary behind "Full script".
struct ScriptSummaryView: View {
    let review: ProductionPlanningPresentation.ScriptReview
    let editable: Bool
    let editingGuidance: String
    @Binding var expandedScenes: Set<String>
    @Binding var fullScriptExpanded: Bool
    let edit: (ScriptV1.Scene) -> Void

    var body: some View {
        let script = review.script
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
            if let lead = TreatmentDisplayText.firstSentence(script.summary) {
                Text(lead)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(lead)
                    .frame(maxWidth: AppTheme.ComponentSize.treatmentReadingMaxWidth, alignment: .leading)
                    .reviewAcceptanceProbe("script.summary", text: lead)
            }
            if let analysis = review.analysis, SongSpineView.shows(analysis) {
                SongSpineView(analysis: analysis, probe: "script.spine")
            }
            if !script.scenes.isEmpty {
                InspectorSection("Scenes") {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                        ForEach(Array(script.scenes.enumerated()), id: \.element.id) { offset, scene in
                            sceneCard(scene, number: offset + 1)
                        }
                    }
                }
            }
            if !script.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DisclosureSection("Full script", probe: "script.full", isExpanded: $fullScriptExpanded) {
                    ScriptDocumentView(review: review, editable: editable, editingGuidance: editingGuidance, edit: edit)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sceneCard(_ scene: ScriptV1.Scene, number: Int) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                Text(verbatim: "\(number) · \(scene.title.trimmingCharacters(in: .whitespacesAndNewlines))")
                    .fontWeight(AppTheme.FontWeight.semibold)
                    .lineLimit(1)
                    .reviewAcceptanceProbe("script.scene.heading.\(scene.id)", text: scene.title)
                Spacer(minLength: AppTheme.Spacing.sm)
                if let span = review.sceneSpans[scene.id] {
                    Text(span)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .monospacedDigit()
                        .lineLimit(1)
                        .reviewAcceptanceProbe("script.scene.span.\(scene.id)", text: span)
                }
            }
            if let line = ScriptSceneSpan.line(for: scene) {
                Text(line)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(line)
                    .reviewAcceptanceProbe("script.scene.line.\(scene.id)", text: line)
            }
            HStack(alignment: .top, spacing: AppTheme.Spacing.lg) {
                DisclosureSection(LocalizedStringKey(actionCount(scene.events.count)), probe: "script.scene.actions.\(scene.id)",
                                  isExpanded: Binding(get: { expandedScenes.contains(scene.id) },
                                                      set: { if $0 { expandedScenes.insert(scene.id) } else { expandedScenes.remove(scene.id) } })) {
                    ScriptSceneBody(scene: scene, review: review, probePrefix: "script.scene", eventProbePrefix: "script.event.",
                                    showsSetting: true)
                }
                Button("Edit scene…") { edit(scene) }
                    .buttonStyle(InlineActionButtonStyle()).disabled(!editable)
                    .reviewAcceptanceProbe("script.scene.edit.\(scene.id)", state: editable)
                    .help(editable ? "Edit this scene and compare it with its previous wording." : editingGuidance)
            }
        }
        .padding(AppTheme.Spacing.lg)
        .background(AppTheme.Background.raisedColor)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
    }

    private func actionCount(_ count: Int) -> String {
        count == 1 ? "1 action" : "\(count) actions"
    }
}

/// A scene's full text: Function sentence, labelled parts, other notes and the numbered actions.
struct ScriptSceneBody: View {
    let scene: ScriptV1.Scene
    let review: ProductionPlanningPresentation.ScriptReview
    let probePrefix: String
    let eventProbePrefix: String
    var showsSetting = false

    var body: some View {
        let adaptation = ScriptAdaptation.parse(scene.adaptation)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            if showsSetting, let setting = adaptation.setting {
                Text(setting)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("\(probePrefix).setting.\(scene.id)", text: setting)
            }
            if let function = adaptation.function {
                Text(function)
                    .interfaceFont(size: AppTheme.Typography.reading)
                    .lineSpacing(AppTheme.Typography.readingLineSpacing)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .reviewAcceptanceProbe("\(probePrefix).function.\(scene.id)", text: function)
            }
            if !adaptation.parts.isEmpty {
                DocumentFacts(rows: adaptation.parts.enumerated().map { DocumentFact(id: $0.offset, label: $0.element.label,
                                                                                      value: $0.element.value) })
                    .reviewAcceptanceProbe("\(probePrefix).parts.\(scene.id)",
                                           text: adaptation.parts.map { "\($0.label): \(TreatmentDisplayText.inline($0.value))" }.joined(separator: "\n"))
            }
            if let remainder = adaptation.remainder {
                MarkdownText(text: remainder)
                    .reviewAcceptanceProbe("\(probePrefix).notes.\(scene.id)", text: remainder)
            }
            ForEach(Array(scene.events.enumerated()), id: \.element.id) { offset, event in
                DocumentNumberedRow(number: offset + 1) { eventContent(event) }
                    .reviewAcceptanceProbe(eventProbePrefix + event.id, text: Self.shownText(event))
            }
        }
    }

    /// An action's text as the row shows it, with its dialogue on the next line.
    static func shownText(_ event: ScriptV1.Event) -> String {
        [actionText(event), event.dialogue].compactMap { $0 }.joined(separator: "\n")
    }

    private static func actionText(_ event: ScriptV1.Event) -> String {
        TreatmentDisplayText.clean(event.action)
    }

    @ViewBuilder
    private func eventContent(_ event: ScriptV1.Event) -> some View {
        MarkdownText(text: Self.actionText(event))
        if let dialogue = event.dialogue {
            Text(dialogue).italic()
                .interfaceFont(size: AppTheme.Typography.reading)
                .lineSpacing(AppTheme.Typography.readingLineSpacing)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        DisclosureSection(accessibilityTitle: Text("Treatment and source references")) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Treatment").fontWeight(AppTheme.FontWeight.medium)
                ForEach(Array((review.treatmentExcerpts[event.id] ?? []).enumerated()), id: \.offset) { _, excerpt in
                    ArtifactDocumentView(text: excerpt, textColor: AppTheme.Text.tertiaryColor)
                }
                if let excerpts = review.sourceExcerpts[event.id], !excerpts.isEmpty {
                    Text("Original story").fontWeight(AppTheme.FontWeight.medium)
                    ForEach(Array(excerpts.enumerated()), id: \.offset) { _, excerpt in
                        ArtifactDocumentView(text: excerpt, textColor: AppTheme.Text.tertiaryColor)
                    }
                }
            }
            .foregroundStyle(AppTheme.Text.tertiaryColor)
        } label: {
            Text("Treatment and source references").foregroundStyle(AppTheme.Text.tertiaryColor)
        }
    }
}

/// The full Script typeset: summary lead, then one header block and body per scene.
struct ScriptDocumentView: View {
    let review: ProductionPlanningPresentation.ScriptReview
    let editable: Bool
    let editingGuidance: String
    let edit: (ScriptV1.Scene) -> Void

    var body: some View {
        let script = review.script
        let summary = TreatmentDisplayText.clean(script.summary).trimmingCharacters(in: .whitespacesAndNewlines)
        DocumentColumn {
            if !summary.isEmpty { DocumentOpening(text: summary, probePrefix: "script.document") }
            ForEach(Array(script.scenes.enumerated()), id: \.element.id) { offset, scene in
                if offset > 0 { AppDivider() }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    let sections = review.sceneSections[scene.id] ?? []
                    DocumentHeaderBlock(kicker: String(localized: "Scene \(offset + 1)"), sections: sections,
                                        title: scene.title.trimmingCharacters(in: .whitespacesAndNewlines),
                                        subtitle: ScriptAdaptation.parse(scene.adaptation).setting,
                                        rangeText: sections.isEmpty ? review.sceneSpans[scene.id] : nil,
                                        rangeProbe: "script.document.range.\(scene.id)",
                                        showsTrailing: true) {
                        Button("Edit scene…") { edit(scene) }
                            .buttonStyle(InlineActionButtonStyle()).disabled(!editable)
                            .reviewAcceptanceProbe("script.document.edit.\(scene.id)", state: editable)
                            .help(editable ? "Edit this scene and compare it with its previous wording." : editingGuidance)
                    }
                    .reviewAcceptanceProbe("script.document.scene.\(scene.id)", text: scene.title)
                    ScriptSceneBody(scene: scene, review: review, probePrefix: "script.document.scene",
                                    eventProbePrefix: "script.document.event.")
                }
            }
        }
    }
}
