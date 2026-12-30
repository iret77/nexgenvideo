import NexGenEngine
import SwiftUI

@Observable final class ProductionRenderReviewDraft {
    var fingerprint: String?
    var inspected: Set<String> = []
    var findings: [RenderReviewV1.Finding] = []
    var note = ""
    var shotID = ""
    var category: SequenceReviewCategoryV1 = .stateAndProps
    var kind: RenderReviewV1.Finding.Kind = .unresolved

    var hasChanges: Bool { !inspected.isEmpty || !findings.isEmpty || !note.isEmpty }

    func reset(fingerprint: String) {
        self.fingerprint = fingerprint
        inspected = []; findings = []; note = ""; shotID = ""
    }
}

struct ProductionRenderReviewView: View {
    @Environment(EditorViewModel.self) private var editor
    @Bindable var draft: ProductionRenderReviewDraft
    @State private var snapshot: PipelineRenderReviewWriter.Snapshot?
    @State private var review: RenderReviewV1?
    @State private var reviewIsCurrent = false
    /// Subject names by file hash and the preceding shots' selected media, read with the snapshot they belong to.
    @State private var names: [String: String] = [:]
    @State private var predecessors: [String: RenderReviewPresentation.Predecessor] = [:]
    @State private var loadedHome: URL?
    @State private var loading = false
    @State private var handledRevision: Int?
    @State private var saving = false
    @State private var failure: String?
    @State private var generation = UUID()
    @State private var loadTask: Task<Void, Never>?
    @State private var accepting: RenderReviewV1.Finding?
    @State private var acceptanceReason = ""

    private var current: PipelineRenderReviewWriter.Snapshot? { loadedHome == editor.workingRoot ? snapshot : nil }
    private var stale: Bool { current.map { draft.hasChanges && draft.fingerprint != $0.fingerprint } ?? false }
    private var writable: Bool {
        guard !saving, !loading, !stale, editor.projectState?.nextPhaseName == "render_review",
              !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                header
                Text("Recording this inspection does not authorize generation costs.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                AgentReviewProgressView(readingInputs: loading)
                if loading { ProgressView(AgentReviewProgressView.readingInputsText) }
                if let current, let home = loadedHome, let root = DataRootResolver.dataRoot(of: home) {
                    if stale {
                        Text("The render inputs changed. Your notes are preserved; inspect the new inputs before recording another review.")
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                        Button("Discard review draft and reload") { draft.reset(fingerprint: current.fingerprint); Task { await load() } }
                            .buttonStyle(InlineActionButtonStyle()).disabled(saving)
                    }
                    let order = current.shots.map(\.shotID)
                    let rows = RenderReviewPresentation.rows(review: review, isCurrent: reviewIsCurrent, unsaved: draft.findings)
                    let cards = RenderReviewPresentation.cards(rows, order: order)
                    if let review {
                        recordedReview(review)
                    } else {
                        Text(RenderReviewPresentation.startHint(editor.renderReviewRun.state,
                            isResume: editor.renderReviewRun.proposal?.isResume == true))
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                    ForEach(cards[String?.none] ?? []) { row in
                        RenderReviewFindingRow(row: row, shots: "", writable: writable,
                            keep: { beginKeeping(row.finding) }, remove: { discard(row.finding) })
                    }
                    ForEach(Array(current.shots.enumerated()), id: \.element.shotID) { index, shot in
                        card(shot, number: index + 1, order: order, home: home, root: root, snapshot: current,
                            findings: cards[shot.shotID] ?? [],
                            elsewhere: RenderReviewPresentation.elsewhere(shot.shotID, rows: rows, order: order))
                    }
                    findingEditor(current)
                    recordAction(current)
                }
                if let failure {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                    Button("Reload render inputs") { Task { await load() } }.buttonStyle(InlineActionButtonStyle()).disabled(loading || saving)
                }
            }.padding(AppTheme.Spacing.lg).frame(maxWidth: .infinity, alignment: .leading)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision):\(saving)") {
            guard !saving, handledRevision != editor.engineStateRevision || loadedHome != editor.workingRoot else { return }
            let revision = editor.engineStateRevision
            await load()
            if !Task.isCancelled { handledRevision = revision }
        }
        .onDisappear { generation = UUID(); loadTask?.cancel() }
        .sheet(isPresented: Binding(get: { accepting != nil }, set: { if !$0 { accepting = nil } })) {
            if let finding = accepting {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    Text("Keep this creative decision").fontWeight(AppTheme.FontWeight.semibold)
                    Text(finding.message).textSelection(.enabled)
                    LabeledTextField(title: "Reason", prompt: "Why is this acceptable?", text: $acceptanceReason)
                        .textFieldStyle(.roundedBorder)
                    if let failure { Text(failure).foregroundStyle(AppTheme.Status.errorColor) }
                    HStack {
                        Button("Cancel") { accepting = nil }.keyboardShortcut(.cancelAction)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        Button("Record decision") { Task { await accept(finding) } }
                            .buttonStyle(.capsule(.prominent, size: .regular))
                            .disabled(!writable || acceptanceReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding(AppTheme.Spacing.lg).frame(width: AppTheme.Layout.productionDecisionReviewWidth)
            }
        }
        .reviewAcceptanceProbe("render-review.workspace", text: current?.fingerprint)
        // Recording refreshes the engine state before the reload; a gate waits until this revision's load is done.
        .reviewAcceptanceProbe("render-review.loaded", state: !loading && !saving, text: handledRevision.map(String.init))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text("Render Review")
                .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: AppTheme.Spacing.sm)
            if let current {
                Text("\(draft.inspected.intersection(current.shots.map(\.shotID)).count) of \(current.shots.count) inspected")
                    .foregroundStyle(AppTheme.Text.secondaryColor).monospacedDigit()
            }
        }
        .lineLimit(1)
    }

    private func card(_ shot: PipelineRenderReviewWriter.CapturedShot, number: Int, order: [String], home: URL, root: URL,
                      snapshot: PipelineRenderReviewWriter.Snapshot, findings: [RenderReviewPresentation.Row],
                      elsewhere: RenderReviewPresentation.Elsewhere?) -> some View {
        let planned = snapshot.projection.shots.first { $0.id == shot.shotID }
        let animatedStill = planned.flatMap { ShotDeliveryModeResolverV1.resolve($0) } == .timelineAnimatedStill
        return RenderReviewShotCard(shot: shot, number: number, order: order, home: home, root: root,
            inputs: RenderReviewPresentation.inputs(of: shot, animatedStill: animatedStill, names: names),
            predecessor: predecessors[shot.shotID], findings: findings, elsewhere: elsewhere,
            writable: writable, inspected: inspection(of: shot.shotID), keep: beginKeeping, remove: discard)
    }

    private func beginKeeping(_ finding: RenderReviewV1.Finding) {
        acceptanceReason = ""
        accepting = finding
    }

    private func discard(_ finding: RenderReviewV1.Finding) {
        draft.findings.removeAll { $0.id == finding.id }
    }

    private func inspection(of shotID: String) -> Binding<Bool> {
        Binding(get: { draft.inspected.contains(shotID) }, set: { inspected in
            if inspected { draft.inspected.insert(shotID) } else { draft.inspected.remove(shotID) }
        })
    }

    private func recordedReview(_ value: RenderReviewV1) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text(!reviewIsCurrent ? "Earlier review — inputs have changed" : value.reviewer.kind == .nativeUser ? "Recorded user inspection" : "Recorded model review")
            if let model = value.reviewer.modelID { Text(ModelRegistry.displayName(for: model)).foregroundStyle(AppTheme.Text.secondaryColor) }
            if value.findings.isEmpty { Text("No findings recorded.").foregroundStyle(AppTheme.Text.secondaryColor) }
        }
        .lineLimit(1)
    }

    private func recordUnavailableReason(_ value: PipelineRenderReviewWriter.Snapshot) -> String? {
        if editor.projectState?.nextPhaseName != "render_review" { return String(localized: "Reopen Render Review to record changes.") }
        if stale { return String(localized: "The render inputs changed.") }
        if !writable { return String(localized: "Wait for the current action to finish.") }
        if value.shots.isEmpty { return String(localized: "There are no shots to inspect.") }
        if draft.inspected != Set(value.shots.map(\.shotID)) { return String(localized: "Confirm every shot first.") }
        if !draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Add or clear the open finding first.") }
        return nil
    }

    private func recordAction(_ value: PipelineRenderReviewWriter.Snapshot) -> some View {
        let reason = recordUnavailableReason(value)
        // Only one primary action at a time: an AI review that waits for its start and the dock's Start come first.
        let prominent = review != nil && editor.renderReviewRun.state != .awaitingApproval
        return HStack(spacing: AppTheme.Spacing.md) {
            Spacer(minLength: AppTheme.Spacing.none)
            if let reason { Text(reason).foregroundStyle(AppTheme.Text.secondaryColor).accessibilityHidden(true) }
            Button(saving ? "Recording…" : "Record my inspection") { Task { await record(value) } }
                .buttonStyle(.capsule(prominent ? .prominent : .secondary, size: .regular))
                .disabled(reason != nil)
                .help(reason ?? "")
                .accessibilityHint(reason ?? "")
                .fixedSize()
                .reviewAcceptanceProbe("render-review.record-native", state: reason == nil)
        }
        .lineLimit(1)
    }

    private func findingEditor(_ snapshot: PipelineRenderReviewWriter.Snapshot) -> some View {
        DisclosureSection("Add a finding") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Picker("Shot", selection: $draft.shotID) {
                    Text("Choose shot").tag("")
                    ForEach(Array(snapshot.shots.enumerated()), id: \.element.shotID) { index, shot in Text("Shot \(index + 1)").tag(shot.shotID) }
                }
                Picker("Category", selection: $draft.category) {
                    ForEach(SequenceReviewCategoryV1.allCases, id: \.self) { category in Text(RenderReviewPresentation.label(category)).tag(category) }
                }
                Picker("Finding", selection: $draft.kind) {
                    ForEach([RenderReviewV1.Finding.Kind.unresolved, .semanticConcern, .creativeAdvice, .information], id: \.self) { kind in
                        Text(RenderReviewPresentation.label(kind)).tag(kind)
                    }
                }
                LabeledTextField(title: "Note", prompt: "Describe what needs attention", text: $draft.note)
                    .textFieldStyle(.roundedBorder)
                Button("Add finding") {
                    guard let shot = snapshot.shots.first(where: { $0.shotID == draft.shotID }) else { return }
                    draft.findings.append(.init(id: "finding-" + UUID().uuidString.lowercased(), kind: draft.kind,
                        category: draft.category, shotIDs: [shot.shotID], message: draft.note,
                        evidence: shot.review.evidence))
                    draft.note = ""
                }.buttonStyle(InlineActionButtonStyle())
                    .disabled(draft.shotID.isEmpty || draft.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(!writable)
        }
    }

    private func record(_ value: PipelineRenderReviewWriter.Snapshot) async {
        guard writable else { return }
        let home = editor.workingRoot, targetDraft = draft
        saving = true; defer { saving = false }
        do {
            let result = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: value, findings: targetDraft.findings, editor: editor)
            targetDraft.reset(fingerprint: value.fingerprint)
            guard home == editor.workingRoot else { return }
            review = result; reviewIsCurrent = true; failure = nil
            await editor.refreshEngineState()
        } catch { if home == editor.workingRoot { failure = error.localizedDescription } }
    }

    private func accept(_ finding: RenderReviewV1.Finding) async {
        guard writable, reviewIsCurrent, let review else { return }
        let home = editor.workingRoot
        saving = true; defer { saving = false }
        do {
            let result = try await PipelineRenderReviewWriter.acceptFinding(id: finding.id, reason: acceptanceReason,
                expectedFingerprint: PipelineRenderReviewWriter.fingerprint(review), editor: editor)
            guard home == editor.workingRoot else { return }
            self.review = result; reviewIsCurrent = true; accepting = nil; failure = nil
            await editor.refreshEngineState()
        } catch { if home == editor.workingRoot { failure = error.localizedDescription } }
    }

    private func load() async {
        let previous = loadTask
        previous?.cancel()
        let token = UUID(); generation = token
        let home = editor.workingRoot, targetDraft = draft
        loading = true; failure = nil
        if loadedHome != home { loadedHome = home; snapshot = nil; review = nil; accepting = nil }
        let shown = editor.projectState?.nextPhaseName == "render_review" ? snapshot : nil
        let task = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled, generation == token, editor.workingRoot == home,
                  let home, let root = DataRootResolver.dataRoot(of: home) else { return }
            do {
                // Preparing inputs holds a mutation lease; a state change that left the shown inputs current must not take it.
                let value: PipelineRenderReviewWriter.Snapshot
                if let shown, await PipelineRenderReviewWriter.isStillCurrent(shown, editor: editor) {
                    value = shown
                } else {
                    value = try await PipelineRenderReviewWriter.capture(editor: editor)
                }
                let stored = try await Task.detached(priority: .userInitiated) {
                    let review = try PipelineRenderReviewWriter.loadIfPresent(dataRoot: root)
                    let isCurrent = review.map { (try? PipelineRenderReviewWriter.requireCurrent($0, root, approval: false)) != nil } ?? false
                    let predecessors = Dictionary(value.shots.compactMap { shot in
                        shot.review.predecessor.map { (shot.shotID, RenderReviewPresentation.predecessor($0, dataRoot: root)) }
                    }, uniquingKeysWith: { first, _ in first })
                    return (review, isCurrent, RenderReviewPresentation.names(in: value.references, dataRoot: root), predecessors)
                }.value
                guard !Task.isCancelled, generation == token, editor.workingRoot == home else { return }
                snapshot = value; review = stored.0; reviewIsCurrent = stored.1; names = stored.2; predecessors = stored.3
                if !targetDraft.hasChanges { targetDraft.reset(fingerprint: value.fingerprint) }
            } catch {
                guard !Task.isCancelled, generation == token, editor.workingRoot == home else { return }
                snapshot = nil; review = nil; failure = error.localizedDescription
            }
        }
        loadTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if generation == token {
            loadTask = nil
            loading = false
        }
    }
}
