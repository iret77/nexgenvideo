import AppKit
import BpyRuntimeProtocol
import NexGenEngine
import SwiftUI

struct BibleSpatialViewSheet: View {
    let home: URL
    let locationID: String
    let generation: UUID?
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var location: Location?
    @State private var bibleSHA256 = ""
    @State private var scenes: [SpatialSceneHead] = []
    @State private var sceneID: UUID?
    @State private var scene: SpatialSceneRevision?
    @State private var cameraID: String?
    @State private var viewID = ""
    @State private var purpose = ""
    @State private var loading = true
    @State private var listRequest = UUID()
    @State private var operation: Task<Void, Never>?
    @State private var readLifetime = BpyOperationCancellation()
    @State private var saving = false
    @State private var prepared: PipelineSpatialDerivationWriter.PreparedBibleView?
    @State private var image: NSImage?
    @State private var failure: String?
    @State private var notice: String?
    @State private var inspecting = false
    @State private var previewSHA256 = ""

    private var currentSession: Bool {
        generation != nil && editor.workingRoot == home && editor.openWorkingCopyGeneration == generation
    }

    private var active: Bool {
        guard currentSession, editor.projectState?.nextPhaseName == "bible",
              !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let root = DataRootResolver.dataRoot(of: home) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil && !loading && operation == nil && !saving
    }
    private var selected: SpatialSceneHead? { scenes.first { $0.id == sceneID } }
    private var canChooseScene: Bool { active && location != nil && !scenes.isEmpty }
    private var canChooseCamera: Bool { canChooseScene && selected?.matches(scene) == true && scene?.snapshot.cameras.isEmpty == false }
    private var ready: Bool {
        canChooseCamera && scene?.snapshot.cameras.contains(where: { $0.id == cameraID }) == true && !bibleSHA256.isEmpty
            && viewID.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) != nil
            && !purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            Text("Location view · \(location?.name ?? "References")")
                .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    if loading { ProgressView("Reading locations…") }
                    if !currentSession {
                        Text("This project session changed. Close this view and open the current location again.").foregroundStyle(AppTheme.Text.secondaryColor)
                    } else if let reason = ReferenceEditingGuidance.message(editor: editor, allowedPhases: ["bible"], blocksDuringPhaseJob: true) {
                        Text(reason).foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                    if let prepared, let image {
                        Text(prepared.purpose).textSelection(.enabled)
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .frame(height: AppTheme.Layout.productionAssetPreviewHeight).frame(maxWidth: .infinity)
                            .accessibilityLabel("Rendered location view")
                            .reviewAcceptanceProbe("bible.spatial.image", text: previewSHA256)
                        Button("Inspect image") { inspecting = true }.buttonStyle(InlineActionButtonStyle())
                            .reviewAcceptanceProbe("bible.spatial.inspect")
                        Text("Rendered from the selected saved location camera. Confirm this geometry view for References.")
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                        Button("Change view…") { self.prepared = nil; self.image = nil }.buttonStyle(InlineActionButtonStyle()).disabled(!active)
                            .reviewAcceptanceProbe("bible.spatial.change", state: active)
                    } else {
                        Text("Render a saved location camera, inspect the result, then assign it to a reference view.")
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                        // The probe covers only the pop-up a user presses, not the row with its label.
                        LabeledContent("Location geometry") {
                            Picker("Location geometry", selection: $sceneID) {
                                Text("Choose location").tag(UUID?.none)
                                ForEach(scenes) { Text($0.name).tag(Optional($0.id)) }
                            }.labelsHidden()
                                .reviewAcceptanceProbe("bible.spatial.locations", state: !loading && location != nil, text: scenes.map(\.selectionIdentity).joined(separator: "\n"))
                                .reviewAcceptanceProbe("bible.spatial.scene", state: canChooseScene, text: sceneID?.uuidString ?? "")
                        }.disabled(!canChooseScene)
                        LabeledContent("Camera") {
                            Picker("Camera", selection: $cameraID) {
                                Text("Choose camera").tag(String?.none)
                                ForEach(scene?.snapshot.cameras ?? []) { Text($0.name).tag(Optional($0.id)) }
                            }.labelsHidden()
                                .reviewAcceptanceProbe("bible.spatial.cameras", text: scene?.snapshot.cameras.map(\.id).joined(separator: "\n"))
                                .reviewAcceptanceProbe("bible.spatial.camera", state: canChooseCamera, text: cameraID ?? "")
                        }.disabled(!canChooseCamera)
                        if let location, !location.sheets.isEmpty {
                            Menu("Use an existing reference view") {
                                ForEach(location.sheets.keys.sorted(), id: \.self) { key in
                                    Button(key.replacingOccurrences(of: "_", with: " ").capitalized) {
                                        viewID = key; purpose = location.viewPurpose[key] ?? ""
                                    }
                                }
                            }.disabled(!active)
                        }
                        TextField("View identifier", text: $viewID).reviewAcceptanceProbe("bible.spatial.view-id", text: viewID)
                            .disabled(!active)
                        Text("Use a short identifier such as entrance_wide; letters, numbers, underscores and hyphens.")
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                        LabeledTextField(title: "View purpose", prompt: "What this view must show", text: $purpose,
                            probe: "bible.spatial.purpose").disabled(!active)
                        Button("Render preview") { render() }.buttonStyle(InlineActionButtonStyle()).disabled(!ready)
                            .reviewAcceptanceProbe("bible.spatial.render", state: ready)
                    }
                    if location?.sheets[viewID] != nil {
                        Text("Confirming replaces this view's assignment. The previous image stays in the project history.")
                            .foregroundStyle(AppTheme.Status.warningColor)
                    }
                    if scenes.isEmpty && !loading && failure == nil && location != nil {
                        Text("Create location geometry and a camera in Production Design first.").foregroundStyle(AppTheme.Text.secondaryColor)
                        Button("Open Production Design", systemImage: "arrow.right") { editor.revealCockpit(.productionDesign); close() }.buttonStyle(InlineActionButtonStyle())
                    }
                    if saving { ProgressView("Saving reference assignment…") }
                    else if operation != nil { ProgressView("Rendering location view…") }
                    if let notice {
                        Text(notice).foregroundStyle(AppTheme.Text.secondaryColor)
                            .reviewAcceptanceProbe("bible.spatial.cancelled", text: notice)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                            .reviewAcceptanceProbe("bible.spatial.failure", text: failure)
                        Button("Reload references and locations") {
                            prepared = nil; image = nil; previewSHA256 = ""; scene = nil; sceneID = nil; cameraID = nil
                            Task { await load() }
                        }.buttonStyle(InlineActionButtonStyle()).disabled(!active)
                            .reviewAcceptanceProbe("bible.spatial.reload", state: active)
                    }
                }
            }
            HStack {
                Button(operation != nil && !saving ? "Cancel render" : "Cancel") {
                    if let operation { operation.cancel() } else { close() }
                }.buttonStyle(InlineActionButtonStyle()).keyboardShortcut(.cancelAction).disabled(saving)
                    .reviewAcceptanceProbe("bible.spatial.cancel", state: !saving)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Assign reference view") { confirm() }.buttonStyle(.capsule(.prominent, size: .regular))
                    .disabled(!active || prepared == nil || image == nil)
                    .reviewAcceptanceProbe("bible.spatial.assign", state: active && prepared != nil && image != nil)
            }
        }
        .padding(AppTheme.Spacing.lg).interfaceFont(size: AppTheme.Typography.ui)
        .frame(width: AppTheme.Layout.productionDecisionReviewWidth, height: AppTheme.Layout.productionDecisionReviewHeight)
        .reviewAcceptanceProbe("bible.spatial.sheet")
        .task { await load() }.task(id: sceneID) { await loadScene() }
        .interactiveDismissDisabled(operation != nil || saving)
        .onDisappear { operation?.cancel(); readLifetime.cancel() }
        .onChange(of: editor.workingRoot) { _, value in if value != home { close() } }
        .onChange(of: editor.openWorkingCopyGeneration) { _, value in if value != generation { close() } }
        .sheet(isPresented: $inspecting) {
            if let full = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ProductionImageInspectionView(image: full, title: prepared?.purpose ?? "Location view")
            }
        }
    }

    private func close() {
        SpatialSheetClose.close(render: operation, reads: readLifetime) { dismiss() }
    }

    private func load() async {
        let request = UUID()
        listRequest = request; loading = true
        location = nil; bibleSHA256 = ""; scenes = []; sceneID = nil; scene = nil; cameraID = nil
        defer { if listRequest == request { loading = false } }
        guard currentSession else { return }
        guard let root = DataRootResolver.dataRoot(of: home) else {
            failure = "This project session is unavailable. Close this view and reopen the project."
            return
        }
        failure = nil; notice = nil
        let cancellation = BpyOperationCancellation()
        cancellation.follow(readLifetime)
        do {
            let value = try await PipelineSpatialDerivationWriter.background(cancellation: cancellation, dataRoot: root) {
                let bible = try YAMLArtifactStore(dataRoot: root).load(Bible.self, at: PipelineLayout.bibleFile)
                try PipelineSpatialSceneAuthority.requireCurrent(dataRoot: root)
                return (bible.locations.first { $0.id == locationID }, try FileDigest.sha256(of: ProjectLocalFile.resolve(PipelineLayout.bibleFile, dataRoot: root)),
                    try SpatialSceneStore.index(in: root).scenes)
            }
            guard !Task.isCancelled, !readLifetime.isCancelled, currentSession, listRequest == request else { return }
            guard let currentLocation = value.0 else {
                throw ToolError("This location is no longer in References. Close this view and select a current location.")
            }
            location = currentLocation; bibleSHA256 = value.1; scenes = value.2
        } catch { if !Task.isCancelled, !readLifetime.isCancelled, currentSession, listRequest == request { failure = error.localizedDescription } }
    }

    private func loadScene() async {
        let request = listRequest
        scene = nil; cameraID = nil
        guard currentSession, let selected, let root = DataRootResolver.dataRoot(of: home) else { return }
        failure = nil
        let cancellation = BpyOperationCancellation()
        cancellation.follow(readLifetime)
        do {
            let value = try await PipelineSpatialDerivationWriter.background(cancellation: cancellation, dataRoot: root) {
                try SpatialSceneStore.load(selected, in: root)
            }
            guard !Task.isCancelled, !readLifetime.isCancelled, currentSession, listRequest == request, self.selected == selected else { return }
            scene = value; failure = nil
        } catch {
            if !Task.isCancelled, !readLifetime.isCancelled, currentSession, listRequest == request, self.selected == selected {
                failure = error.localizedDescription
            }
        }
    }

    private func render() {
        guard ready, let selected = scenes.first(where: { $0.id == sceneID }), let cameraID else { return }
        let viewID = viewID, purpose = purpose, expected = bibleSHA256
        failure = nil; notice = nil
        operation = Task {
            defer { operation = nil }
            do {
                let result = try await PipelineSpatialDerivationWriter.prepareBibleView(locationID: locationID, viewID: viewID,
                    purpose: purpose, scene: selected, cameraID: cameraID, expectedBibleSHA256: expected, editor: editor)
                guard currentSession else { return }
                guard !Task.isCancelled else {
                    failure = nil; notice = "The render was cancelled. References were not changed."
                    return
                }
                guard let decoded = NSImage(data: result.imageData) else { throw GateBlocked("The rendered view could not be displayed. Render the preview again.") }
                prepared = result; image = decoded; previewSHA256 = FileDigest.sha256(of: result.imageData)
            } catch {
                guard currentSession else { return }
                if Task.isCancelled {
                    failure = nil; notice = "The render was cancelled. References were not changed."
                } else if error is CancellationError || (error as? BpyAdmissionFailure) == .cancelled {
                    failure = "The location or project changed. Reload references and locations before rendering again."
                } else { failure = error.localizedDescription }
            }
        }
    }

    private func confirm() {
        guard active, let prepared else { return }
        saving = true; failure = nil; notice = nil
        operation = Task {
            defer { saving = false; operation = nil }
            do {
                try Task.checkCancellation()
                guard currentSession else { return }
                try await PipelineSpatialDerivationWriter.confirmBibleView(prepared, editor: editor)
                if currentSession { dismiss() }
            } catch is CancellationError { }
            catch { if currentSession { failure = error.localizedDescription } }
        }
    }
}
