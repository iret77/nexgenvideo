import AVFoundation
import NexGenEngine
import SwiftUI

@Observable final class PlaybackRangeDraft {
    var kind: PlaybackRangeV1.Kind = .fullSong
    var start = ""
    var end = ""
    var baseline: PipelinePlaybackRangeWriter.Snapshot?

    var hasChanges: Bool {
        guard let baseline else { return false }
        return kind != baseline.kind || start != ProductionTimeEntry.seconds(baseline.startTicks, timebase: baseline.timebase)
            || end != ProductionTimeEntry.seconds(baseline.startTicks + baseline.durationTicks, timebase: baseline.timebase)
    }

    func seed(_ value: PipelinePlaybackRangeWriter.Snapshot) {
        baseline = value; kind = value.kind
        start = ProductionTimeEntry.seconds(value.startTicks, timebase: value.timebase)
        end = ProductionTimeEntry.seconds(value.startTicks + value.durationTicks, timebase: value.timebase)
    }
}

struct PlaybackRangeView: View {
    @Environment(EditorViewModel.self) private var editor
    @Bindable var draft: PlaybackRangeDraft
    @State private var snapshot: PipelinePlaybackRangeWriter.Snapshot?
    @State private var snapshotHome: URL?
    @State private var loading = false
    @State private var saving = false
    @State private var failure: String?
    @State private var actionFailure: String?
    @State private var generation = UUID()
    @State private var audio = PlaybackRangeAudioController()

    private var current: PipelinePlaybackRangeWriter.Snapshot? {
        snapshotHome == editor.workingRoot ? snapshot : nil
    }

    private var displayedFailure: String? { failure ?? actionFailure }

    private var dataRoot: URL? { editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) } }

    private var lockReason: String? {
        _ = editor.pipelinePhaseExecution.snapshot
        return PlaybackRangeLock.reason(
            nextPhase: editor.projectState?.nextPhaseName,
            runningPhase: dataRoot.flatMap { editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: $0) },
            agentTaskPhase: editor.agentService.currentTaskPhase,
            blocker: editor.agentService.composerBlocker)
    }

    private var editable: Bool { !loading && !saving && dataRoot != nil && lockReason == nil }

    private var staleDraft: Bool {
        guard let current, let baseline = draft.baseline else { return false }
        return draft.hasChanges && baseline.fingerprint != current.fingerprint
    }

    @State private var song: BriefSongFacts?

    private var fallbackTitle: String {
        let anchor = editor.mediaManifest.songAnchorAssetId
        let name = anchor.flatMap { id in editor.mediaAssets.first { $0.id == id }?.userFacingFilename }
        return name.map { ($0 as NSString).deletingPathExtension } ?? String(localized: "Song")
    }

    /// Brief's song header (#1339): the waveform across the card, the song's chips, and the range controls on the chip line.
    var body: some View {
        SongHeaderCard(title: song?.title ?? fallbackTitle, subtitle: song?.artist, samples: song?.samples,
                       layout: .fullWidth(duration: song?.duration)) {
            chipLine
        } footer: {
            rangeDetails
        }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision):\(saving)") {
            if snapshotHome != editor.workingRoot {
                snapshot = nil; snapshotHome = editor.workingRoot; failure = nil; actionFailure = nil; audio.stop()
            }
            if !saving { await load() }
        }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision):\(editor.mediaManifest.songAnchorAssetId ?? "")") {
            await loadSong()
        }
        .onChange(of: draft.hasChanges) { _, changed in
            if !changed, let current, draft.baseline?.fingerprint != current.fingerprint { draft.seed(current) }
        }
        .onChange(of: draft.kind) { _, _ in audio.stop() }
        .onChange(of: draft.start) { _, _ in audio.stop() }
        .onChange(of: draft.end) { _, _ in audio.stop() }
        .onDisappear { generation = UUID(); audio.stop() }
    }

    private var chipLine: some View {
        WrapLayout(spacing: AppTheme.Spacing.sm, trailingLastItem: true) {
            if let duration = song?.duration {
                ValueChip(PackSurfaceFormat.mmss(duration), systemImage: "clock", label: String(localized: "Duration"))
            }
            if let tempo = song?.tempo {
                ValueChip(String(localized: "\(Int(tempo.rounded())) BPM"), systemImage: "metronome", label: String(localized: "Tempo"))
            }
            if let problem = song?.problem {
                ValueChip(problem.chipText, label: String(localized: "Problem")) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppTheme.Status.errorColor)
                }
                Text(problem.consequence)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Review") { editor.revealReviewSurface(for: "analysis") }
                    .buttonStyle(.inlineAction(.neutral))
                    .reviewAcceptanceProbe("playback-range.problem.review", text: problem.chipText)
            }
            if let current { rangeControls(current) }
        }
    }

    private func rangeControls(_ current: PipelinePlaybackRangeWriter.Snapshot) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Picker("Range", selection: $draft.kind) {
                Text("Full song").tag(PlaybackRangeV1.Kind.fullSong)
                Text("Excerpt").tag(PlaybackRangeV1.Kind.excerpt)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(!editable)
            .reviewAcceptanceProbe("playback-range.kind", state: editable, text: draft.kind == .fullSong ? "Full song" : "Excerpt")
            if audio.preparing { ProgressView().controlSize(.small) }
            if audio.playing {
                Text(PackSurfaceFormat.mmss(current.timebase.seconds(for: audio.positionTicks)))
                    .monospacedDigit().foregroundStyle(AppTheme.Text.secondaryColor)
            }
            Button(audio.playing || audio.preparing ? "Stop preview" : "Preview range") {
                if audio.playing || audio.preparing { audio.stop() }
                else { Task { await preview(current) } }
            }.buttonStyle(.capsule(.secondary, size: .regular))
                .reviewAcceptanceProbe("playback-range.preview")
                .disabled(saving || loading || (!audio.playing && !audio.preparing && inputFailure(current) != nil))
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .reviewAcceptanceProbe("playback-range.saved", text: savedDescription(current))
    }

    @ViewBuilder
    private var rangeDetails: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if loading { ProgressView("Reading track…").controlSize(.small) }
            if let current {
                if draft.kind == .excerpt && (editable || draft.hasChanges) {
                    HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                        LabeledContent("Start (s)") {
                            TextField("Start", text: $draft.start).textFieldStyle(.roundedBorder)
                                .reviewAcceptanceProbe("playback-range.start", state: editable, text: draft.start)
                        }
                        LabeledContent("End (s)") {
                            TextField("End", text: $draft.end).textFieldStyle(.roundedBorder)
                                .reviewAcceptanceProbe("playback-range.end", state: editable, text: draft.end)
                        }
                    }.disabled(!editable)
                }
                if let validation = inputFailure(current) {
                    Text(validation).foregroundStyle(AppTheme.Status.errorColor)
                }
                if staleDraft {
                    Text("The saved range changed. Choose Discard range edits to use the current saved range before editing again.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                if draft.hasChanges || current.requiresSelectionConfirmation {
                    WrapLayout(spacing: AppTheme.Spacing.sm) {
                        Button(saving ? "Applying…" : "Apply range") { Task { await save() } }
                            .buttonStyle(.capsule(.prominent, size: .regular))
                            .disabled(!editable || staleDraft || inputFailure(current) != nil)
                            .reviewAcceptanceProbe("playback-range.apply", state: editable && !staleDraft && inputFailure(current) == nil)
                        if draft.hasChanges {
                            Button("Discard range edits") { audio.stop(); draft.seed(current); failure = nil; actionFailure = nil }
                                .buttonStyle(.capsule(.secondary, size: .regular)).disabled(loading || saving)
                        }
                    }
                }
                if current.requiresSelectionConfirmation || current.kind == .excerpt {
                    Text(savedDescription(current)).foregroundStyle(AppTheme.Text.secondaryColor)
                }
                if !saving, !loading, let lockReason {
                    Text(lockReason)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .reviewAcceptanceProbe("playback-range.lock", text: lockReason)
                }
            } else if !loading && displayedFailure == nil {
                Text("Approve Audio Analysis to choose the song range in Brief.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            if let displayedFailure { Text(displayedFailure).foregroundStyle(AppTheme.Status.errorColor) }
            if let failure = audio.failure { Text(failure).foregroundStyle(AppTheme.Status.errorColor) }
            if displayedFailure != nil {
                Button("Reload range") { actionFailure = nil; Task { await load() } }
                    .buttonStyle(.capsule(.secondary, size: .regular)).disabled(loading || saving)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
    }

    private func loadSong() async {
        let home = editor.workingRoot
        guard let home else { song = nil; return }
        let loaded = await Task.detached(priority: .utility) { () -> BriefSongFacts? in
            guard let root = DataRootResolver.dataRoot(of: home) else { return nil }
            let songs = AudioProjectLayout.songFiles(dataRoot: root)
            guard songs.count == 1, let url = songs.first else { return nil }
            return await BriefSongFacts.load(song: url, analysis: AnalysisSurfaceData.loadVerified(dataRoot: root))
        }.value
        guard !Task.isCancelled, editor.workingRoot == home else { return }
        song = loaded
    }

    private func proposed(_ value: PipelinePlaybackRangeWriter.Snapshot) throws -> (start: Int64, end: Int64) {
        guard draft.baseline != nil else { return (value.startTicks, value.startTicks + value.durationTicks) }
        if draft.kind == .fullSong { return (0, value.audioDurationTicks) }
        let start = try ProductionTimeEntry.ticks(draft.start, timebase: value.timebase)
        let end = try ProductionTimeEntry.ticks(draft.end, timebase: value.timebase)
        guard end > start, end <= value.audioDurationTicks else {
            throw ToolError("Choose an end after the start and within the track's duration.")
        }
        return (start, end)
    }

    private func inputFailure(_ value: PipelinePlaybackRangeWriter.Snapshot) -> String? {
        do { _ = try proposed(value); return nil } catch { return error.localizedDescription }
    }

    private func savedDescription(_ value: PipelinePlaybackRangeWriter.Snapshot) -> String {
        if value.requiresSelectionConfirmation {
            return "The track, analysis or frame rate changed. Choose the range and apply it again."
        }
        return Self.savedRange(value.kind, start: value.timebase.seconds(for: value.startTicks),
            end: value.timebase.seconds(for: value.startTicks + value.durationTicks))
    }

    static func savedRange(_ kind: PlaybackRangeV1.Kind, start: Double, end: Double) -> String {
        kind == .fullSong ? "Saved: full song · \(PackSurfaceFormat.mmss(end))"
            : "Saved: excerpt · \(PackSurfaceFormat.position(start))–\(PackSurfaceFormat.position(end))"
    }

    private func preview(_ value: PipelinePlaybackRangeWriter.Snapshot) async {
        guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }), snapshotHome == editor.workingRoot else { return }
        do {
            let range = try proposed(value)
            await audio.play(audio: value.audio, timebase: value.timebase, startTicks: range.start, endTicks: range.end, dataRoot: root)
        } catch { actionFailure = error.localizedDescription }
    }

    private func save() async {
        guard editable, !staleDraft, let current else { return }
        let home = editor.workingRoot
        let targetDraft = draft
        audio.stop(); failure = nil; actionFailure = nil; saving = true
        defer { saving = false }
        do {
            let range = try proposed(current)
            let result: PipelinePlaybackRangeWriter.Snapshot
            if draft.kind == .fullSong {
                result = try await PipelinePlaybackRangeWriter.selectFullSong(expectedFingerprint: current.fingerprint, editor: editor)
            } else {
                result = try await PipelinePlaybackRangeWriter.selectExcerpt(startTicks: range.start, durationTicks: range.end - range.start,
                    expectedFingerprint: current.fingerprint, editor: editor)
            }
            guard editor.workingRoot == home else { return }
            targetDraft.seed(result)
            snapshot = result; snapshotHome = home; failure = nil
            await editor.refreshEngineState()
        } catch {
            guard editor.workingRoot == home else { return }
            actionFailure = error.localizedDescription
        }
    }

    private func load() async {
        let token = UUID(); generation = token
        let home = editor.workingRoot
        let targetDraft = draft
        audio.stop(); loading = true
        if snapshotHome != home { snapshot = nil; snapshotHome = home }
        defer { if generation == token { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home) else { return }
        do {
            let value: PipelinePlaybackRangeWriter.Snapshot?
            if editor.projectState?.nextPhaseName == "brief" {
                value = try await PipelinePlaybackRangeWriter.capture(editor: editor)
            } else {
                let pack = editor.declaredPluginBinding
                let core = editor.declaredProductionContract
                value = try await Task.detached(priority: .userInitiated) {
                    guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: pack,
                        expectedProductionContract: core), workflow.packID == "musicvideo" else {
                        throw ToolError("The project's Music Video workflow is unavailable.")
                    }
                    let path = root.appendingPathComponent(PlaybackRangeV1.currentPath)
                    guard FileManager.default.fileExists(atPath: path.path) else { return nil as PipelinePlaybackRangeWriter.Snapshot? }
                    let range = try PlanningWriterIO.read(PlaybackRangeV1.self, at: PlaybackRangeV1.currentPath, dataRoot: root)
                    try PipelinePlaybackRangeWriter.requireCanonicalCurrent(range, dataRoot: root, workflowID: workflow.contractID)
                    guard let audio = range.header.inputs.first(where: { $0.role == "musicvideo.track" }) else {
                        throw ToolError("The selected track is missing from the saved range.")
                    }
                    let fingerprint = try FileDigest.sha256(of: Data(contentsOf: ProjectLocalFile.resolve(PlaybackRangeV1.currentPath, dataRoot: root)))
                    return PipelinePlaybackRangeWriter.Snapshot(projectID: range.header.projectID, workflowID: workflow.contractID,
                        analysis: range.analysis, audio: audio, timebase: range.timebase, audioDurationTicks: range.audioDurationTicks,
                        kind: range.kind, startTicks: range.startTicks, durationTicks: range.durationTicks,
                        fingerprint: fingerprint, selectionReceipt: range.selectionReceipt)
                }.value
            }
            guard !Task.isCancelled, editor.workingRoot == home, generation == token else { return }
            if let value, !targetDraft.hasChanges { targetDraft.seed(value) }
            snapshot = value; snapshotHome = home; failure = nil
        } catch {
            guard !Task.isCancelled, editor.workingRoot == home, generation == token else { return }
            snapshot = nil; failure = error.localizedDescription
        }
    }
}

/// What the Brief's song header shows about the track: its name, waveform and measured values.
struct BriefSongFacts: Equatable, Sendable {
    let title: String?
    let artist: String?
    let samples: [Float]?
    let duration: Double?
    let tempo: Double?
    let problem: AnalysisHeaderProblem?

    /// `analysis` is the verified analysis of `song`, or nil.
    static func load(song: URL, analysis: AnalysisSurfaceData?) async -> BriefSongFacts {
        let asset = AVURLAsset(url: song)
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        let seconds = (try? await asset.load(.duration))?.seconds
        let samples = await MediaVisualCache.loadOrGenerateWaveform(url: song, expectedSourceSHA256: analysis?.songSHA256)
        return BriefSongFacts(
            title: await text(metadata, .commonIdentifierTitle),
            artist: await text(metadata, .commonIdentifierArtist),
            samples: samples,
            duration: analysis?.durationS ?? seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            tempo: analysis.flatMap { $0.hasBeatGrid && $0.perceivedBpm.isFinite && $0.perceivedBpm > 0 ? $0.perceivedBpm : nil },
            problem: analysis.flatMap {
                AnalysisHeaderProblem.resolve(hasBeatGrid: $0.hasBeatGrid, canonicalStructure: $0.hasCanonicalStructure,
                    needsReview: $0.requiresStructureReview, reducedEvidence: !$0.failedStageDiagnostics.isEmpty)
            })
    }

    private static func text(_ metadata: [AVMetadataItem], _ identifier: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first,
              let value = (try? await item.load(.stringValue)) ?? nil else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
