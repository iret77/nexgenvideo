import AVKit
import Combine
import Observation
import NexGenEngine
import SwiftUI

struct ProductionSequenceReviewView: View {
    @Environment(EditorViewModel.self) private var editor
    private var expanded: Bool { get { draft.expanded } nonmutating set { draft.expanded = newValue } }
    private var snapshot: PipelineProductionSequenceReviewStore.Snapshot? { get { draft.snapshot } nonmutating set { draft.snapshot = newValue } }
    private var player: AVPlayer? { get { draft.player } nonmutating set { draft.player = newValue } }
    private var busy: Bool { get { draft.busy } nonmutating set { draft.busy = newValue } }
    private var busyLabel: String { get { draft.busyLabel } nonmutating set { draft.busyLabel = newValue } }
    private var operationID: UUID { get { draft.operationID } nonmutating set { draft.operationID = newValue } }
    private var persistedBlocking: Set<String> { get { draft.persistedBlocking } nonmutating set { draft.persistedBlocking = newValue } }
    private var resolutions: [String: String] { get { draft.resolutions } nonmutating set { draft.resolutions = newValue } }
    private var stale: Bool { get { draft.stale } nonmutating set { draft.stale = newValue } }
    private var message: String? { get { draft.message } nonmutating set { draft.message = newValue } }
    private var adjacent: Bool { get { draft.adjacent } nonmutating set { draft.adjacent = newValue } }
    private var whole: Bool { get { draft.whole } nonmutating set { draft.whole = newValue } }
    private var cut: Int { get { draft.cut } nonmutating set { draft.cut = newValue } }
    private var scope: SequenceReviewScopeV1 { get { draft.scope } nonmutating set { draft.scope = newValue } }
    private var category: SequenceReviewCategoryV1 { get { draft.category } nonmutating set { draft.category = newValue } }
    private var severity: SequenceReviewSeverityV1 { get { draft.severity } nonmutating set { draft.severity = newValue } }
    private var action: SequenceReviewActionV1 { get { draft.action } nonmutating set { draft.action = newValue } }
    private var selectedShots: Set<String> { get { draft.selectedShots } nonmutating set { draft.selectedShots = newValue } }
    private var start: Int { get { draft.start } nonmutating set { draft.start = newValue } }
    private var end: Int { get { draft.end } nonmutating set { draft.end = newValue } }
    private var observation: String { get { draft.observation } nonmutating set { draft.observation = newValue } }
    private var findings: [SequenceReviewFindingV1] { get { draft.findings } nonmutating set { draft.findings = newValue } }
    private var addingFinding: Bool { get { draft.addingFinding } nonmutating set { draft.addingFinding = newValue } }
    private var musicObservations: [String: CoverageDraft] { get { draft.musicObservations } nonmutating set { draft.musicObservations = newValue } }

    struct CoverageDraft {
        var visible = false
        var startFrame = 0
        var endFrame = 0
        var evidence = ""
    }

    @Observable @MainActor
    final class Draft {
        let id = UUID()
        var expanded = true
        var snapshot: PipelineProductionSequenceReviewStore.Snapshot?
        var player: AVPlayer?
        var busy = false
        var busyLabel = String(localized: "Preparing film review…")
        var operationID = UUID()
        var persistedBlocking: Set<String> = []
        var resolutions: [String: String] = [:]
        var stale = false
        var message: String?
        var adjacent = false
        var whole = false
        var cut = 0
        var scope = SequenceReviewScopeV1.wholePlayback
        var category = SequenceReviewCategoryV1.stateAndProps
        var severity = SequenceReviewSeverityV1.warning
        var action = SequenceReviewActionV1.localRepair
        var selectedShots: Set<String> = []
        var start = 0
        var end = 0
        var observation = ""
        var findings: [SequenceReviewFindingV1] = []
        /// The form for a new finding is open.
        var addingFinding = false
        var musicObservations: [String: CoverageDraft] = [:]
        var cuts: [ProductionCutChecksV1.Cut] = []
        var mirrors: [ProductionCutChecksV1.Mirror] = []
        /// Counts recorded reviews, so views that depend on the current review notice a new one.
        var recordings = 0
        var home: URL?
        var workingCopyKey: String?
        var generation: UUID?
        var revision = 0

        func clear() {
            player?.pause()
            expanded = true
            snapshot = nil
            player = nil
            busy = false
            busyLabel = String(localized: "Preparing film review…")
            operationID = UUID()
            persistedBlocking = []
            resolutions = [:]
            stale = false
            message = nil
            adjacent = false
            whole = false
            cut = 0
            scope = SequenceReviewScopeV1.wholePlayback
            category = SequenceReviewCategoryV1.stateAndProps
            severity = SequenceReviewSeverityV1.warning
            action = SequenceReviewActionV1.localRepair
            selectedShots = []
            start = 0
            end = 0
            observation = ""
            findings = []
            addingFinding = false
            musicObservations = [:]
            cuts = []
            mirrors = []
        }

        /// Whether the recorded review has to be read when the review appears. Everything written stays until the inputs
        /// are compared; only another project empties the draft.
        func appear(home: URL?, workingCopyKey: String?, generation: UUID?, revision: Int) -> Bool {
            if self.home != home || self.workingCopyKey != workingCopyKey || self.generation != generation {
                clear()
                self.home = home
                self.workingCopyKey = workingCopyKey
                self.generation = generation
                self.revision = revision
            }
            guard !busy, snapshot == nil || stale || self.revision != revision else { return false }
            stale = snapshot != nil
            return true
        }

        /// The recorded review of the current film replaces what was written about another film, never about the same one.
        func load(_ value: PipelineProductionSequenceReviewStore.Snapshot, review: ProductionSequenceReviewV2) {
            let isSameFilm = snapshot?.input == value.input
            snapshot = value
            stale = false
            persistedBlocking = Set(review.writtenFindings.filter { $0.severity == .blocking }.map(\.id))
            guard !isSameFilm else { return }
            adjacent = review.adjacentPairCompleted
            whole = review.wholePlaybackCompleted
            findings = review.writtenFindings
            cuts = value.cuts
            mirrors = value.mirrors
            resolutions = Dictionary(uniqueKeysWithValues: review.findingResolutions.map { ($0.findingID, $0.reason) })
            cut = value.cutFrames.first ?? 0
            closeFindingEditor()
            start = 0
            end = value.durationFrames
            musicObservations = Dictionary(uniqueKeysWithValues: review.musicCoverage.map {
                ($0.id, CoverageDraft(visible: $0.visible, startFrame: $0.startFrame, endFrame: $0.endFrame, evidence: $0.evidence))
            })
        }

        /// A new film starts undecided; for an identical input everything the reviewer wrote remains, and only the decisions
        /// are made again.
        func rebuild(_ value: PipelineProductionSequenceReviewStore.Snapshot, recorded: ProductionSequenceReviewV2?) {
            let isSameFilm = snapshot?.input == value.input
            snapshot = value
            stale = false
            adjacent = value.cutFrames.isEmpty
            whole = false
            let writtenCuts = isSameFilm ? cuts : []
            cuts = value.cuts.map { row in
                var row = row
                if let written = writtenCuts.first(where: { $0.cut == row.cut })?.observation, !written.isEmpty { row.observation = written }
                return row
            }
            mirrors = ProductionCutChecksV1.mirrors(value.mirrors, keeping: isSameFilm ? mirrors : [])
            let recordedFindings = recorded?.writtenFindings ?? []
            var retained = Dictionary(uniqueKeysWithValues: recordedFindings.map { ($0.id, $0) })
            if isSameFilm { for finding in findings where retained[finding.id] == nil { retained[finding.id] = finding } }
            findings = retained.values.sorted { $0.id < $1.id }
            persistedBlocking = Set(recordedFindings.filter { $0.severity == .blocking }.map(\.id))
            let writtenResolutions = isSameFilm ? resolutions.filter { !$0.value.isEmpty } : [:]
            resolutions = Dictionary(uniqueKeysWithValues: (recorded?.findingResolutions ?? []).map { ($0.findingID, $0.reason) })
                .merging(writtenResolutions) { _, written in written }
            let writtenCoverage = isSameFilm ? musicObservations : [:]
            musicObservations = Dictionary(uniqueKeysWithValues: value.input.musicRequirements.map {
                var coverage = writtenCoverage[$0.id] ?? CoverageDraft(endFrame: value.durationFrames)
                coverage.visible = false
                return ($0.id, coverage)
            })
            guard !isSameFilm else { return }
            cut = value.cutFrames.first ?? 0
            closeFindingEditor()
            start = 0
            end = value.durationFrames
        }

        func closeFindingEditor() {
            observation = ""
            selectedShots = []
            addingFinding = false
        }
    }

    private var draft: Draft { editor.productionSequenceReviewDraft }

    private var available: Bool {
        guard !busy, !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              draft.home == editor.workingRoot, draft.workingCopyKey == editor.openWorkingCopyKey,
              draft.generation == editor.openWorkingCopyGeneration,
              let root = snapshot?.dataRoot ?? editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    var body: some View {
        DisclosureSection(probe: "sequence.disclosure", isExpanded: Binding(get: { expanded }, set: { expanded = $0 })) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Text("Review the actual edited film, including its picture, transitions and sound. Changes to the cut, sources or output range require another review.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                if let snapshot {
                    NativeVideoPlayer(player: player)
                        .scrollViewportFittedHeight(AppTheme.Layout.reviewPlayerMaxHeight)
                        .reviewAcceptanceProbe("sequence.player")
                    Text("\(snapshot.durationFrames) frames · \(snapshot.cutFrames.count) picture boundaries · \(snapshot.input.references.count) bound sources and production records")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            playbackButtons
                            if !snapshot.cutFrames.isEmpty { boundaryPicker(snapshot); inspectButton(snapshot) }
                        }
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            playbackButtons
                            if !snapshot.cutFrames.isEmpty { boundaryPicker(snapshot); inspectButton(snapshot) }
                        }
                    }
                    if stale {
                        Text("The timeline changed. Build the current film to review or open findings.")
                            .foregroundStyle(AppTheme.Status.warningColor)
                    }
                    if let cutScope = snapshot.input.cutScope {
                        ProductionCutChecksView(shotIDs: snapshot.shotIDs, scope: cutScope,
                            cuts: Binding(get: { draft.cuts }, set: { draft.cuts = $0 }),
                            mirrors: Binding(get: { draft.mirrors }, set: { draft.mirrors = $0 }),
                            canOpenTimeline: available && !stale,
                            inspect: { cut = $0.cutFrame; inspectCut(snapshot) },
                            openTimeline: { openCut($0, snapshot: snapshot) })
                            .disabled(busy || stale)
                    } else {
                        Toggle("I reviewed every picture boundary and adjacent cut", isOn: Binding(get: { adjacent }, set: { adjacent = $0 }))
                            .disabled(busy || stale || snapshot.cutFrames.isEmpty)
                            .reviewAcceptanceProbe("sequence.adjacent", state: adjacent)
                    }
                    Toggle("I watched the complete film and checked its sound", isOn: Binding(get: { whole }, set: { whole = $0 }))
                        .disabled(busy || stale)
                        .reviewAcceptanceProbe("sequence.whole", state: whole)
                    musicCoverageEditor(snapshot)
                    if !findings.isEmpty { findingRows(snapshot) }
                    if addingFinding { findingEditor(snapshot) }
                    WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
                        if !addingFinding {
                            Button("Add finding…") { addingFinding = true }
                                .buttonStyle(.capsule(.secondary, size: .regular)).disabled(busy || stale)
                                .reviewAcceptanceProbe("sequence.finding.new", state: !busy && !stale)
                        }
                        Button("Record film review") { save(snapshot) }
                            .buttonStyle(.capsule(.prominent, size: .regular))
                            .disabled(!available || stale || !whole || !cutsComplete(snapshot) || !coverageComplete(snapshot))
                            .reviewAcceptanceProbe("sequence.record", state: available && !stale && whole && cutsComplete(snapshot) && coverageComplete(snapshot))
                    }
                }
                Button(snapshot == nil ? "Build review film" : "Rebuild review film") { build() }
                    .buttonStyle(InlineActionButtonStyle()).disabled(!available)
                    .reviewAcceptanceProbe(snapshot == nil ? "sequence.build" : "sequence.rebuild", state: available)
                if busy { ProgressView(busyLabel).controlSize(.small) }
                if let message {
                    Text(message).foregroundStyle(AppTheme.Text.secondaryColor)
                        .reviewAcceptanceProbe("sequence.message", text: message)
                }
            }
            .padding(.vertical, AppTheme.Spacing.sm)
        } label: {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text("Film review")
                Spacer(minLength: AppTheme.Spacing.sm)
                if !findings.isEmpty {
                    Text(findings.count == 1 ? String(localized: "1 finding") : String(localized: "\(findings.count) findings"))
                        .foregroundStyle(AppTheme.Text.mutedColor)
                }
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .task(id: draft.id) { await prepareDraft() }
        .onChange(of: editor.timelineRenderRevision) { _, _ in if snapshot != nil { stale = true } }
        .onDisappear { player?.pause() }
        .onChange(of: severity) { _, value in if value == .blocking && action == .accept { action = .localRepair } }
    }

    @ViewBuilder
    private func findingRows(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> some View {
        let edl = snapshot.input.edl, fps = edl.timebase.framesPerSecond
        let outputStart = (try? ProductionPlanAssemblyV1.frameIndex(for: edl.outputStartTicks, timebase: edl.timebase)).map { Int($0) } ?? 0
        let resolutions = self.resolutions, persisted = persistedBlocking
        let canOpen = available && !stale, idle = !busy
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ForEach(findings, id: \.id) { finding in
                let shots = SequenceFindingPresentation.shotNumbers(finding, shotIDs: snapshot.shotIDs,
                    picture: snapshot.input.picture, outputStart: outputStart)
                let weight = SequenceFindingPresentation.weight(finding, resolution: resolutions[finding.id])
                if finding.id != findings.first?.id { AppDivider() }
                ReviewFindingRow(line: finding.evidence,
                    place: SequenceFindingPresentation.place(finding, shotNumbers: shots, framesPerSecond: fps),
                    weight: weight, meaning: meaning(finding, weight: weight), needsDetails: weight == .blocking,
                    detailsProbe: "sequence.finding.details." + finding.id) {
                    ReviewFindingPicture(content: still(finding, snapshot: snapshot),
                        probe: "sequence.finding.picture." + finding.id)
                } action: {
                    Button("Open in timeline", systemImage: "arrow.right") { openFinding(finding, snapshot: snapshot) }
                        .buttonStyle(.capsule(.secondary, size: .regular)).disabled(!canOpen)
                        .reviewAcceptanceProbe("sequence.finding.open." + finding.id, state: canOpen)
                } details: {
                    Text("\(label(finding.category)) · \(label(finding.severity))")
                    Text("Recommended action: \(label(finding.recommendedAction))")
                    Text(SequenceFindingPresentation.range(finding, framesPerSecond: fps)).monospacedDigit()
                    if shots.count > 1 { Text(shots.map { String(localized: "Shot \($0)") }.joined(separator: ", ")) }
                    if finding.severity == .blocking {
                        TextField("Explain how this finding was resolved", text: Binding(get: { self.resolutions[finding.id] ?? "" },
                            set: { self.resolutions[finding.id] = $0 }), axis: .vertical)
                            .disabled(!idle)
                            .reviewAcceptanceProbe("sequence.finding.resolution." + finding.id, text: resolutions[finding.id] ?? "")
                    }
                    Button("Remove") { findings.removeAll { $0.id == finding.id }; self.resolutions[finding.id] = nil }
                        .buttonStyle(InlineActionButtonStyle()).disabled(!idle || persisted.contains(finding.id))
                }
            }
        }
    }

    private func still(_ finding: SequenceReviewFindingV1, snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> ProductionPictureContent {
        .picture(SequenceFindingPresentation.still(finding, reel: snapshot.reel, timebase: snapshot.input.edl.timebase,
            dataRoot: snapshot.dataRoot))
    }

    private func meaning(_ finding: SequenceReviewFindingV1, weight: RenderReviewPresentation.Row.Weight) -> String {
        switch weight {
        case .blocking: String(localized: "Blocks delivery until it is resolved")
        case .accepted: String(localized: "Resolved")
        case .note: label(finding.severity)
        }
    }

    private var playbackButtons: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Button("Play film") { player?.play() }
                .buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("sequence.play").disabled(busy)
            Button("Pause") { player?.pause() }.buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("sequence.pause").disabled(busy)
        }
    }

    static func boundaryTitle(_ frame: Int) -> String { "Frame " + String(frame) }
    static let reviewReadyMessage = "Review film ready. Observations apply to these exact picture and sound bytes."

    private func boundaryPicker(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> some View {
        LabeledContent("Picture boundary") {
            Picker("Picture boundary", selection: Binding(get: { cut }, set: { cut = $0 })) {
                ForEach(snapshot.cutFrames, id: \.self) { frame in Text(verbatim: Self.boundaryTitle(frame)).tag(frame) }
            }
            .labelsHidden()
            .reviewAcceptanceProbe("sequence.cut", text: String(cut))
        }
        .disabled(busy)
    }

    private func inspectButton(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> some View {
        Button("Inspect boundary") { inspectCut(snapshot) }.buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("sequence.inspect-boundary")
            .disabled(busy)
    }

    private func loadExisting() async {
        let operation = UUID(); operationID = operation; busyLabel = String(localized: "Loading film review…"); busy = true
        let revision = editor.timelineRenderRevision
        defer { if operationID == operation { busy = false } }
        do {
            guard let saved = try await PipelineProductionSequenceReviewStore.loadCurrent(editor: editor) else { return }
            guard operationID == operation, !Task.isCancelled, editor.workingRoot == saved.0.home,
                  let root = DataRootResolver.dataRoot(of: saved.0.home) else { return }
            let url = try await Task.detached { try ProjectLocalFile.requireHash(saved.0.reel.sha256, at: saved.0.reel.path, dataRoot: root) }.value
            guard operationID == operation, !Task.isCancelled, editor.workingRoot == saved.0.home else { return }
            guard editor.timelineRenderRevision == revision else {
                stale = true; message = "The cut changed while loading its review. Build the current film."
                return
            }
            draft.load(saved.0, review: saved.1)
            player = AVPlayer(url: url); draft.revision = editor.timelineRenderRevision
            message = hasBlockingFindings || hasBlockedCuts || saved.1.musicCoverage.contains { !$0.visible }
                ? "Current film review loaded. Blocking findings still prevent delivery."
                : "Current film review loaded. The unchanged cut remains reviewed."
        } catch { if operationID == operation { message = error.localizedDescription; stale = true } }
    }

    @ViewBuilder
    private func musicCoverageEditor(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> some View {
        if !snapshot.input.musicRequirements.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Text("Music and spatial performance review").fontWeight(AppTheme.FontWeight.semibold)
                Text("Inspect each requirement in this exact final film. Source-camera coverage does not prove visibility in the edited picture.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                ForEach(snapshot.input.musicRequirements) { requirement in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        Text(requirement.roleID).fontWeight(AppTheme.FontWeight.semibold)
                        ForEach(Array(requirement.checks.enumerated()), id: \.offset) { _, text in Text(text) }
                        Toggle("Visible and correct in the final film", isOn: coverageBinding(requirement.id, \.visible))
                            .reviewAcceptanceProbe("sequence.music.visible." + requirement.id,
                                state: musicObservations[requirement.id]?.visible ?? false)
                        TextField("Observed first frame", value: coverageBinding(requirement.id, \.startFrame), format: .number)
                            .reviewAcceptanceProbe("sequence.music.start." + requirement.id,
                                text: String(musicObservations[requirement.id]?.startFrame ?? 0))
                        TextField("Observed end frame", value: coverageBinding(requirement.id, \.endFrame), format: .number)
                            .reviewAcceptanceProbe("sequence.music.end." + requirement.id,
                                text: String(musicObservations[requirement.id]?.endFrame ?? 0))
                        LabeledTextField(title: "Visible evidence", prompt: "Describe the visible role, hands, body or mouth timing",
                            text: coverageBinding(requirement.id, \.evidence), probe: "sequence.music.evidence." + requirement.id)
                    }
                }
            }.disabled(busy || stale)
        }
    }

    private func coverageBinding<Value>(_ id: String, _ path: WritableKeyPath<CoverageDraft, Value>) -> Binding<Value> {
        Binding(get: { (musicObservations[id] ?? CoverageDraft())[keyPath: path] }, set: { value in
            var draft = musicObservations[id] ?? CoverageDraft()
            draft[keyPath: path] = value
            musicObservations[id] = draft
        })
    }

    private func coverageComplete(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> Bool {
        snapshot.input.musicRequirements.allSatisfy { requirement in
            guard let value = musicObservations[requirement.id], value.startFrame >= 0,
                  value.endFrame > value.startFrame, value.endFrame <= snapshot.durationFrames,
                  !value.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return !value.visible || Double(value.endFrame - value.startFrame) / snapshot.input.edl.timebase.framesPerSecond >= requirement.minimumContinuousSeconds
        }
    }

    private func cutsComplete(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> Bool {
        guard let scope = snapshot.input.cutScope else { return snapshot.cutFrames.isEmpty || adjacent }
        return draft.cuts.allSatisfy { $0.isDecided(plan: scope.plan) } && draft.mirrors.allSatisfy(\.isAnswered)
    }

    private func findingEditor(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Observed finding").fontWeight(AppTheme.FontWeight.semibold)
            LabeledContent("Scope") {
                Picker("Scope", selection: Binding(get: { scope }, set: { scope = $0 })) {
                    Text("Complete playback").tag(SequenceReviewScopeV1.wholePlayback)
                    Text("Adjacent cut").tag(SequenceReviewScopeV1.adjacentPair)
                }
                .labelsHidden()
                .reviewAcceptanceProbe("sequence.scope", text: scope.rawValue)
            }
            LabeledContent("Category") {
                Picker("Category", selection: Binding(get: { category }, set: { category = $0 })) {
                    ForEach(SequenceReviewCategoryV1.allCases, id: \.self) { category in Text(label(category)).tag(category) }
                }
                .labelsHidden()
                .reviewAcceptanceProbe("sequence.category", text: category.rawValue)
            }
            LabeledContent("Severity") {
                Picker("Severity", selection: Binding(get: { severity }, set: { severity = $0 })) {
                    ForEach([SequenceReviewSeverityV1.info, .warning, .blocking], id: \.self) { Text(label($0)).tag($0) }
                }
                .labelsHidden()
                .reviewAcceptanceProbe("sequence.severity", text: severity.rawValue)
            }
            LabeledContent("Recommended action") {
                Picker("Recommended action", selection: Binding(get: { action }, set: { action = $0 })) {
                    ForEach([SequenceReviewActionV1.accept, .localRepair, .reroll, .rescue, .rewind], id: \.self) { Text(label($0)).tag($0) }
                }
                .labelsHidden()
                .reviewAcceptanceProbe("sequence.action", text: action.rawValue)
            }
            Text("Affected planned shots (optional for editorial additions)")
            WrapLayout(spacing: AppTheme.Spacing.md) {
                ForEach(Array(snapshot.shotIDs.enumerated()), id: \.element) { index, id in
                    Toggle("Shot \(index + 1)", isOn: Binding(get: { selectedShots.contains(id) }, set: { active in
                        if active { selectedShots.insert(id) } else { selectedShots.remove(id) }
                    }))
                }
            }
            TextField("First frame in the review film", value: Binding(get: { start }, set: { start = $0 }), format: .number)
                .reviewAcceptanceProbe("sequence.start", text: String(start))
            TextField("End frame", value: Binding(get: { end }, set: { end = $0 }), format: .number)
                .reviewAcceptanceProbe("sequence.end", text: String(end))
            LabeledTextField(title: "Observation", prompt: "Describe what you observed",
                text: Binding(get: { observation }, set: { observation = $0 }), probe: "sequence.evidence")
            HStack(spacing: AppTheme.Spacing.sm) {
                Button("Add finding") {
                    findings.append(.init(id: UUID().uuidString.lowercased(), scope: scope, category: category,
                        severity: severity, shotIDs: snapshot.shotIDs.filter { selectedShots.contains($0) }, startFrame: start,
                        endFrame: end, evidence: observation.trimmingCharacters(in: .whitespacesAndNewlines), recommendedAction: action,
                        provenance: .init(kind: .nativeUser, reviewerID: "native-sequence-review")))
                    closeFindingEditor()
                }
                .buttonStyle(InlineActionButtonStyle())
                .disabled(!validFinding(snapshot) || busy || stale)
                .reviewAcceptanceProbe("sequence.add", state: validFinding(snapshot) && !busy && !stale)
                Button("Cancel") { closeFindingEditor() }
                    .buttonStyle(InlineActionButtonStyle())
                    .reviewAcceptanceProbe("sequence.finding.cancel")
            }
        }
        .disabled(busy || stale)
    }

    private func closeFindingEditor() {
        draft.closeFindingEditor()
    }

    private func validFinding(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) -> Bool {
        start >= 0 && end > start && end <= snapshot.durationFrames && !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (severity != .blocking || action != .accept)
            && (scope != .adjacentPair || snapshot.cutFrames.contains { start <= $0 && end > $0 })
    }

    private func inspectCut(_ snapshot: PipelineProductionSequenceReviewStore.Snapshot) {
        let fps = snapshot.input.edl.timebase.framesPerSecond
        let frame = max(0, cut - Int(fps.rounded(.up)))
        player?.seek(to: CMTime(seconds: Double(frame) / fps, preferredTimescale: Int32(snapshot.input.edl.timebase.ticksPerSecond)),
            toleranceBefore: .zero, toleranceAfter: .zero)
        scope = .adjacentPair; start = frame; end = min(snapshot.durationFrames, cut + Int(fps.rounded(.up)))
    }

    private func build() {
        guard available else { return }
        let operation = UUID(); operationID = operation
        let revision = editor.timelineRenderRevision
        player?.pause(); busyLabel = String(localized: "Preparing film review…"); busy = true; stale = true; message = nil
        Task {
            defer { if operationID == operation { busy = false } }
            do {
                let value = try await PipelineProductionSequenceReviewStore.capture(editor: editor)
                let recorded = try await PipelineProductionSequenceReviewStore.loadCurrent(editor: editor, matchingInputFingerprint: value.input.fingerprint, includingCutChecks: false)
                guard operationID == operation, editor.workingRoot == value.home,
                      let root = DataRootResolver.dataRoot(of: value.home) else { return }
                let url = try await Task.detached { try ProjectLocalFile.requireHash(value.reel.sha256, at: value.reel.path, dataRoot: root) }.value
                guard operationID == operation, editor.workingRoot == value.home else { return }
                guard editor.timelineRenderRevision == revision else {
                    stale = true; message = "The cut changed while building its review. Build the current film."
                    return
                }
                draft.rebuild(value, recorded: recorded?.1)
                player = AVPlayer(url: url); draft.revision = editor.timelineRenderRevision
                message = Self.reviewReadyMessage
            } catch { if operationID == operation { message = error.localizedDescription } }
        }
    }

    private func openFinding(_ finding: SequenceReviewFindingV1, snapshot: PipelineProductionSequenceReviewStore.Snapshot) {
        guard available, !stale else { return }
        let operation = UUID(); operationID = operation
        busy = true; busyLabel = String(localized: "Opening finding…"); message = nil; player?.pause()
        Task {
            defer { if operationID == operation { busy = false } }
            do { try await PipelineProductionSequenceReviewStore.openFinding(finding, snapshot: snapshot, editor: editor) }
            catch { if operationID == operation { message = error.localizedDescription } }
        }
    }

    private func openCut(_ cut: ProductionPictureCut, snapshot: PipelineProductionSequenceReviewStore.Snapshot) {
        let second = Int(snapshot.input.edl.timebase.framesPerSecond.rounded(.up))
        openFinding(.init(id: "cut-" + String(cut.cutFrame), scope: .adjacentPair, category: .actionAndTransition, severity: .info,
            shotIDs: [], startFrame: max(0, cut.cutFrame - second), endFrame: min(snapshot.durationFrames, cut.cutFrame + second),
            evidence: "", recommendedAction: .accept, provenance: .init(kind: .nativeUser, reviewerID: "native-sequence-review")),
            snapshot: snapshot)
    }

    private func save(_ value: PipelineProductionSequenceReviewStore.Snapshot) {
        guard available, !stale else { return }
        let operation = UUID(); operationID = operation
        busyLabel = String(localized: "Saving film review…"); busy = true; player?.pause(); message = nil
        let recordedFindings = findings
        let recordedResolutions = findings.filter { $0.severity == .blocking }.compactMap { finding -> ProductionSequenceReviewV2.FindingResolution? in
            guard let reason = resolutions[finding.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return nil }
            return .init(findingID: finding.id, reason: reason)
        }
        let coverage = value.input.musicRequirements.compactMap { requirement -> ProductionMusicCoverageObservationV2? in
            guard let draft = musicObservations[requirement.id] else { return nil }
            return .init(id: requirement.id, visible: draft.visible, startFrame: draft.startFrame,
                endFrame: draft.endFrame, evidence: draft.evidence.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let cuts = draft.cuts, mirrors = draft.mirrors
        Task {
            defer { if operationID == operation { busy = false } }
            do {
                try await PipelineProductionSequenceReviewStore.save(snapshot: value, adjacentPairCompleted: adjacent,
                    wholePlaybackCompleted: whole, findings: recordedFindings, musicCoverage: coverage,
                    findingResolutions: recordedResolutions, cuts: cuts, mirrors: mirrors, editor: editor)
                guard operationID == operation, editor.workingRoot == value.home else { return }
                persistedBlocking.formUnion(recordedFindings.filter { $0.severity == .blocking }.map(\.id))
                draft.recordings += 1
                message = hasBlockingFindings || hasBlockedCuts || coverage.contains { !$0.visible }
                    ? "Review recorded. Resolve the blocking findings before delivery."
                    : "Film review recorded for the current cut."
            } catch { if operationID == operation { message = error.localizedDescription } }
        }
    }

    private var hasBlockingFindings: Bool {
        findings.contains { SequenceFindingPresentation.weight($0, resolution: resolutions[$0.id]) == .blocking }
    }

    private var hasBlockedCuts: Bool {
        draft.cuts.contains { $0.verdict == .reject } || snapshot?.input.cutScope?.lostResults.isEmpty == false
    }

    private func prepareDraft() async {
        guard draft.appear(home: editor.workingRoot, workingCopyKey: editor.openWorkingCopyKey,
            generation: editor.openWorkingCopyGeneration, revision: editor.timelineRenderRevision) else { return }
        busy = true
        let identity = draft.id
        Task {
            guard draft.id == identity else { return }
            await loadExisting()
        }
    }

    private func label(_ severity: SequenceReviewSeverityV1) -> String {
        switch severity {
        case .info: String(localized: "Info")
        case .warning: String(localized: "Warning")
        case .blocking: String(localized: "Blocking")
        }
    }

    private func label(_ action: SequenceReviewActionV1) -> String {
        switch action {
        case .accept: String(localized: "Accept")
        case .localRepair: String(localized: "Local repair")
        case .reroll: String(localized: "Reroll")
        case .rescue: String(localized: "Rescue range")
        case .rewind: String(localized: "Rewind planning")
        }
    }

    private func label(_ category: SequenceReviewCategoryV1) -> String {
        switch category {
        case .identity: "Identity"
        case .stateAndProps: "State and props"
        case .geographyAndScreenDirection: "Geography and screen direction"
        case .actionAndTransition: "Action and transition"
        case .camera: "Camera"
        case .visualArtifact: "Visual artifacts"
        case .timingAndPacing: "Timing and pacing"
        case .audio: "Audio"
        }
    }
}
