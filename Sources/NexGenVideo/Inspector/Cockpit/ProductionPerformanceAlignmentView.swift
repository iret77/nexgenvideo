import AVKit
import NexGenEngine
import SwiftUI

struct ProductionPerformanceAlignmentView: View {
    let canWrite: Bool
    var maxTileHeight: CGFloat = .infinity
    @Environment(EditorViewModel.self) private var editor
    @State private var items: [Item] = []
    @State private var selected: Item?
    @State private var loading = false
    @State private var failure: String?
    @State private var generation = UUID()

    private struct Item: Identifiable, Sendable {
        let home: URL
        let id: String
        let number: Int
        let ready: Bool
        let confirmed: Bool
        let detail: String?
        /// The bound video, take or footage, at the exact start of its phrase.
        let still: VideoStill.Request?
    }

    private struct Reason: Identifiable {
        let shots: String
        let text: String
        var id: String { text }
    }

    /// Why shots cannot be reviewed yet; shots with the same reason share one line.
    private var reasons: [Reason] {
        var order: [String] = []
        for detail in items.compactMap(\.detail) where !order.contains(detail) { order.append(detail) }
        return order.map { text in
            Reason(shots: items.filter { $0.detail == text }.map { "Shot \($0.number)" }.joined(separator: ", "), text: text)
        }
    }

    private var canOpen: Bool {
        guard !loading, !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            if !items.isEmpty || failure != nil {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    Text("Performance alignment")
                        .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                    Text("Review each performance shot with its original song phrase. Changing the selected take or range requires a new confirmation.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                    FilmTileGrid { ForEach(items) { tile($0) } }
                    ForEach(reasons) { reason in
                        Text("\(reason.shots): \(reason.text)").foregroundStyle(AppTheme.Text.secondaryColor)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                        Button("Reload alignment") { Task { await load() } }
                            .buttonStyle(InlineActionButtonStyle()).disabled(loading)
                    }
                }
                .sheet(item: $selected, onDismiss: { Task { await load() } }) { item in
                    ProductionPerformanceAlignmentSheet(home: item.home, shotID: item.id, number: item.number, canWrite: canWrite)
                        .environment(editor)
                }
            }
        }
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") { await load() }
    }

    private func tile(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            VideoStillTile(title: "Shot \(item.number)", still: item.still, length: .hidden, mark: item.confirmed ? .chosen : nil,
                details: [item.confirmed ? String(localized: "Alignment confirmed") : String(localized: "Alignment needs review")],
                maxHeight: maxTileHeight, probe: "performance.alignment.still.\(item.id)")
                .reviewAcceptanceProbe("performance.alignment.status.\(item.id)", state: item.confirmed)
            Button(canWrite ? "Review alignment" : "Inspect alignment") { selected = item }
                .buttonStyle(InlineActionButtonStyle())
                .disabled(!canOpen || !item.ready)
                .help(item.detail ?? "")
                .accessibilityLabel("\(canWrite ? "Review alignment" : "Inspect alignment"), Shot \(item.number)")
                .accessibilityHint(item.detail ?? "")
                .padding(.horizontal, AppTheme.Spacing.xs)
                .reviewAcceptanceProbe("performance.alignment.open.\(item.id)", state: canOpen && item.ready)
        }
    }

    private func load() async {
        let token = UUID(); generation = token
        let home = editor.workingRoot
        loading = true
        defer { if token == generation { loading = false } }
        guard let home, let root = DataRootResolver.dataRoot(of: home), editor.usesProductionPlanningV2 else { items = []; failure = nil; return }
        do {
            let values = try await Task.detached(priority: .userInitiated) {
                let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
                guard projection.executionPlan.extensionReferences.contains(where: { $0.id == MusicvideoProductionExtensionV2.artifactID }) else { return [Item]() }
                let music = try MusicvideoProductionExtensionStoreV2.requireCurrent(projection: projection, dataRoot: root)
                let ids = Set(music.performanceSegments.flatMap { $0.draft.shotIDs })
                return projection.shots.enumerated().filter { ids.contains($0.element.id) }.map { number, shot in
                    do {
                        guard let binding = try PipelineProductionPerformanceAlignment.candidate(shotID: shot.id, projection: projection, dataRoot: root) else {
                            throw GateBlocked("The performance phrase changed. Reload the current shot before reviewing its alignment.")
                        }
                        let current = (try? PipelineProductionPerformanceAlignment.requireCurrent(shotID: shot.id,
                            projection: projection, dataRoot: root)) != nil
                        return Item(home: home, id: shot.id, number: number + 1, ready: true, confirmed: current, detail: nil,
                            still: .init(dataRoot: root, path: binding.video.path, sha256: binding.video.sha256,
                                startValue: binding.videoStart.value, startTimescale: binding.videoStart.timescale))
                    } catch {
                        return Item(home: home, id: shot.id, number: number + 1, ready: false, confirmed: false,
                            detail: error.localizedDescription, still: nil)
                    }
                }
            }.value
            guard !Task.isCancelled, token == generation, editor.workingRoot == home else { return }
            items = values; failure = nil
        } catch {
            guard !Task.isCancelled, token == generation, editor.workingRoot == home else { return }
            items = []; failure = error.localizedDescription
        }
    }
}

private struct ProductionPerformanceAlignmentSheet: View {
    let home: URL
    let shotID: String
    let number: Int
    let canWrite: Bool
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: PipelineProductionPerformanceAlignment.Snapshot?
    @State private var player: AVPlayer?
    @State private var operation: Task<Void, Never>?
    @State private var watchedAndListened = false
    @State private var observation = ""
    @State private var failure: String?
    @State private var recorded: CanonicalArtifactReferenceV1?
    @State private var presented = false

    private var active: Bool {
        guard presented, operation == nil, editor.workingRoot == home,
              !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let root = DataRootResolver.dataRoot(of: home) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    private var canConfirm: Bool {
        active && canWrite && snapshot != nil && recorded == nil && failure == nil && watchedAndListened
            && !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Phrase alignment · Shot \(number)")
                .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    Text("Watch the selected image range and listen to the original song together. Confirm the visible timing against this phrase.")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                    if let snapshot {
                        NativeVideoPlayer(player: player).frame(height: AppTheme.Layout.productionAssetPreviewHeight)
                            .reviewAcceptanceProbe("performance.alignment.player", text: snapshot.previewSHA256)
                        Text("Song: \(PackSurfaceFormat.position(snapshot.binding.songStart.cmTime.seconds))–\(PackSurfaceFormat.position(CMTimeAdd(snapshot.binding.songStart.cmTime, snapshot.binding.duration.cmTime).seconds)) · \(snapshot.phrase.sampleRate) Hz")
                            .monospacedDigit().reviewAcceptanceProbe("performance.alignment.range",
                                text: "\(snapshot.binding.songStart.value)/\(snapshot.binding.songStart.timescale):\(snapshot.binding.duration.value)/\(snapshot.binding.duration.timescale)")
                        Button("Play phrase") {
                            player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                            player?.play()
                        }.buttonStyle(InlineActionButtonStyle()).disabled(operation != nil)
                            .reviewAcceptanceProbe("performance.alignment.play", state: operation == nil)
                        Toggle("I watched the image and listened to the phrase together", isOn: $watchedAndListened)
                            .disabled(!active || !canWrite || recorded != nil)
                            .reviewAcceptanceProbe("performance.alignment.observe", state: watchedAndListened)
                        LabeledTextField(title: "Timing checked", prompt: "Describe the timing you checked", text: $observation,
                            probe: "performance.alignment.observation", lines: 2...4)
                            .disabled(!active || !canWrite || recorded != nil)
                    }
                    if operation != nil { ProgressView("Preparing alignment…") }
                    if let recorded {
                        Text("Alignment confirmed").foregroundStyle(AppTheme.Text.secondaryColor)
                            .reviewAcceptanceProbe("performance.alignment.recorded", text: recorded.sha256)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                            .reviewAcceptanceProbe("performance.alignment.error", text: failure)
                    }
                }
            }
            HStack(spacing: AppTheme.Spacing.md) {
                Button("Done") { dismiss() }.buttonStyle(InlineActionButtonStyle()).keyboardShortcut(.cancelAction)
                    .reviewAcceptanceProbe("performance.alignment.close")
                Button("Reload") { load() }.buttonStyle(InlineActionButtonStyle()).disabled(!active)
                    .reviewAcceptanceProbe("performance.alignment.reload", state: active)
                Spacer(minLength: AppTheme.Spacing.sm)
                Button("Confirm alignment") { confirm() }.buttonStyle(.capsule(.prominent, size: .regular))
                    .disabled(!canConfirm).reviewAcceptanceProbe("performance.alignment.confirm", state: canConfirm)
            }
        }
        .padding(AppTheme.Spacing.lg).interfaceFont(size: AppTheme.Typography.ui)
        .frame(width: AppTheme.Layout.productionDecisionReviewWidth, height: AppTheme.Layout.productionDecisionReviewHeight)
        .reviewAcceptanceProbe("performance.alignment.sheet", text: shotID)
        .onAppear { presented = true; load() }
        .onDisappear { presented = false; operation?.cancel(); releasePreview() }
        .onChange(of: editor.workingRoot) { _, value in if value != home { dismiss() } }
    }

    private func releasePreview() {
        player?.pause(); player = nil
        if let snapshot { PipelineProductionPerformanceAlignment.discard(snapshot) }
        snapshot = nil
    }

    private func load() {
        guard presented, operation == nil else { return }
        releasePreview(); watchedAndListened = false; observation = ""; recorded = nil; failure = nil
        operation = Task {
            defer { operation = nil }
            do {
                guard let value = try await PipelineProductionPerformanceAlignment.capture(shotID: shotID, editor: editor) else {
                    throw GateBlocked("The performance phrase changed. Reload the current shot before reviewing its alignment.")
                }
                let item = AVPlayerItem(url: value.previewURL)
                item.forwardPlaybackEndTime = value.binding.duration.cmTime
                // The preview keeps the take's own pictures, so its first one is rarely a key frame. A player shown without a
                // position then opens at the next key frame, up to a second into the phrase.
                let prepared = AVPlayer(playerItem: item)
                _ = await prepared.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, presented, editor.workingRoot == home else {
                    PipelineProductionPerformanceAlignment.discard(value); return
                }
                snapshot = value; player = prepared
            } catch { if presented && !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private func confirm() {
        guard canConfirm, let snapshot else { return }
        let note = observation
        player?.pause()
        operation = Task {
            defer { operation = nil }
            do {
                let value = try await PipelineProductionPerformanceAlignment.record(snapshot: snapshot,
                    watchedAndListened: true, observation: note, editor: editor)
                guard presented, !Task.isCancelled, editor.workingRoot == home else { return }
                recorded = value
            } catch { if presented && !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
