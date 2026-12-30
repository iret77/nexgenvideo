import AppKit
import NexGenEngine
import SwiftUI

struct ExportWorkspaceView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var queue = ExportQueue.shared
    @State private var selectedID: String?
    /// The export whose details are open; opening them selects it, because the evidence belongs to the selected export.
    @State private var detailsID: String?
    @State private var attempt: DeliveryAttemptV1?
    @State private var isFinal = false
    @State private var artwork: ExportArtworkSnapshot?
    @State private var currentTimelineSHA256: String?
    @State private var evidenceError: String?
    /// What the last check of each finished export found wrong, by export.
    @State private var checkFailures: [String: String] = [:]
    @State private var actionError: String?
    @State private var loadingEvidence = false
    @State private var verificationRevision = 0
    @State private var completedVerificationKey: String?

    private var jobs: [ExportJob] { queue.jobs(ownerKey: editor.openWorkingCopyKey) }
    private var selected: ExportJob? { jobs.first { $0.id == selectedID } ?? jobs.first }
    private var evidenceKey: String {
        "\(editor.openWorkingCopyKey ?? "closed")/\(selected?.id ?? "none")/\(selected?.status.rawValue ?? "none")/\(verificationRevision)"
    }

    private var showsCurrentCut: Bool { attempt.map { $0.finishedTimelineSHA256 == currentTimelineSHA256 } ?? false }
    /// Changes with the shown export, the cut, the production state and every newly recorded film review.
    private var finalKey: String {
        "\(attempt?.id ?? "none")/\(showsCurrentCut)/\(editor.engineStateRevision)/\(editor.productionSequenceReviewDraft.recordings)"
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            HStack {
                Text("Exports").interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                if !jobs.isEmpty {
                    Text("\(jobs.count)")
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .accessibilityLabel(jobs.count == 1 ? Text("1 export") : Text("\(jobs.count) exports"))
                        .reviewAcceptanceProbe("export.count", text: String(jobs.count))
                }
                Spacer(minLength: AppTheme.Spacing.none)
            }
            .padding(.horizontal, AppTheme.Spacing.md)
            .panelHeaderBar()
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    filmSummary
                    ExportCoverUtilityView()
                    if jobs.isEmpty {
                        Text("Choose output settings, then export the current film.")
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                    } else {
                        ForEach(jobs) { jobCard($0) }
                    }
                    if let actionError { Text(actionError).foregroundStyle(AppTheme.Status.errorColor) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppTheme.Spacing.md)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .background(AppTheme.Background.surfaceColor)
        .task(id: editor.openWorkingCopyKey) {
            if queue.loadPersistedDeliveryJobs(ownerKey: editor.openWorkingCopyKey,
                dataRoot: editor.workingRoot.flatMap { try? ExportDataRoot.resolve(in: $0) }) {
                editor.onPipelineChanged?()
            }
        }
        .task(id: editor.timelineRenderRevision) {
            currentTimelineSHA256 = try? ExportArtwork.timelineHash(editor.timeline)
        }
        .task(id: evidenceKey) { await loadEvidence() }
        .task(id: finalKey) { await checkFinal() }
    }

    private var filmSummary: some View {
        let film = "\(editor.timeline.width) × \(editor.timeline.height) · \(editor.timeline.fps) fps · \(formatTimecode(frame: editor.timeline.totalFrames, fps: editor.timeline.fps))"
        return Text("Current film · \(film)")
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .monospacedDigit()
            .lineLimit(1)
            .help(film)
    }

    private func jobCard(_ job: ExportJob) -> some View {
        let isSelected = selected?.id == job.id, isOpen = detailsID == job.id && isSelected
        return ExportJobCard(job: job, selected: isSelected, checkFailure: checkFailures[job.id],
            canRetry: queue.canRetry(jobID: job.id), verification: verificationRevision,
            showsDetails: Binding(get: { detailsID == job.id && selected?.id == job.id }, set: { open in
                detailsID = open ? job.id : nil
                if open { selectedID = job.id }
            }),
            select: { selectedID = job.id; actionError = nil },
            perform: { perform($0, job: job) },
            details: isOpen ? jobEvidence(job) : nil)
    }

    private func perform(_ action: ExportJobPresentation.Action, job: ExportJob) {
        switch action {
        case .cancel: queue.cancel(jobID: job.id)
        case .retry:
            do { selectedID = try queue.retry(jobID: job.id).id; actionError = nil }
            catch { actionError = error.localizedDescription }
        case .reveal:
            if let url = job.destinationURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    @ViewBuilder private func jobEvidence(_ job: ExportJob) -> some View {
        Text("\(job.detail) · \(job.createdAt.formatted(date: .long, time: .shortened))").foregroundStyle(AppTheme.Text.secondaryColor)
        if let url = job.destinationURL { Text(url.path).textSelection(.enabled).foregroundStyle(AppTheme.Text.secondaryColor) }
        if let attempt, let currentTimelineSHA256 {
            Text(attempt.finishedTimelineSHA256 == currentTimelineSHA256 ? "Matches the current timeline." : "The timeline has changed since this export.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .reviewAcceptanceProbe("export.film-binding", text: attempt.finishedTimelineSHA256)
        }
        if let failure = job.failure {
            Text(failure).foregroundStyle(job.status == .cancelled ? AppTheme.Text.secondaryColor : AppTheme.Status.errorColor)
                .reviewAcceptanceProbe("export.job.failure", text: failure)
        }
        ForEach(Array(job.warnings.enumerated()), id: \.offset) { index, warning in
            Text(warning).foregroundStyle(AppTheme.Text.secondaryColor)
                .reviewAcceptanceProbe("export.job.warning.\(index)", text: warning)
        }
        if loadingEvidence { ProgressView("Checking output…") }
        if let evidenceError {
            Text(evidenceError).foregroundStyle(AppTheme.Status.errorColor)
                .reviewAcceptanceProbe("export.qc.error", text: evidenceError)
        }
        if job.kind == .video && job.status == .completed {
            Button("Check files again") { verificationRevision += 1 }
                .buttonStyle(.capsule(.secondary, size: .small))
                .disabled(loadingEvidence)
                .reviewAcceptanceProbe("export.qc.recheck", state: !loadingEvidence)
                .background {
                    AppTheme.Background.clearColor.reviewAcceptanceProbe("export.qc.verification", state: completedVerificationKey == evidenceKey,
                        text: "\(verificationRevision):" + (completedVerificationKey == evidenceKey ? (evidenceError == nil ? "passed" : "failed") : "pending"))
                }
        }
        if let attempt, let qc = attempt.probeQC {
            Text("Verified output")
                .reviewAcceptanceProbe("export.qc.job", text: attempt.id).fontWeight(AppTheme.FontWeight.semibold)
                .reviewAcceptanceProbe("export.qc", text: qc.passed ? "passed" : "failed")
            if isFinal, showsCurrentCut {
                Text("Final").fontWeight(AppTheme.FontWeight.medium)
                    .reviewAcceptanceProbe("export.final", text: attempt.id)
            }
            Text("\(qc.width) × \(qc.height) · \(qc.fpsNumerator)/\(qc.fpsDenominator) fps · \(qc.videoCodec)")
            Text("Duration: \(PackSurfaceFormat.totalDuration(value: qc.durationValue, timescale: qc.durationTimescale))")
            Text(qc.audioCodec.map { "Audio: \($0) · \(qc.audioChannels) channels" } ?? "No audio track")
            if attempt.spec.requirements.contains(where: { $0.id == "core.production-output-range" && $0.required }) {
                Text("The reviewed film was bound to this export.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            if let artwork {
                Text("Poster image · \(artwork.width) × \(artwork.height)").fontWeight(AppTheme.FontWeight.medium)
                    .reviewAcceptanceProbe("export.artwork.verified", text: artwork.pngSHA256)
                Text(artwork.selection.displayName).foregroundStyle(AppTheme.Text.secondaryColor)
                if let output = job.destinationURL {
                    Button("Reveal poster", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([ExportArtwork.outputURL(for: output)])
                    }
                    .buttonStyle(.capsule(.secondary, size: .small))
                    .reviewAcceptanceProbe("export.artwork.reveal")
                }
            }
            Text("Source and file checksums").fontWeight(AppTheme.FontWeight.medium)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                Text("Film: \(attempt.finishedTimelineSHA256)")
                Text("Output: \(attempt.outputSHA256 ?? "—")")
                if let artwork { Text("Poster: \(artwork.pngSHA256)") }
            }
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .textSelection(.enabled)
        } else if let report = job.fcpxmlReport {
            Text("Validated Apple DTD · FCPXML \(report.version.rawValue)")
            Text("\(report.mediaBindings.count) bound media assets · \(ByteCountFormatter.string(fromByteCount: report.outputByteCount, countStyle: .file))")
        } else if let bytes = job.outputByteCount {
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
    }

    private func loadEvidence() async {
        let identity = evidenceKey
        let jobID = selected?.kind == .video && selected?.status.isTerminal == true ? selected?.id : nil
        let root = editor.workingRoot.flatMap { try? ExportDataRoot.resolve(in: $0) }
        attempt = nil; artwork = nil; evidenceError = nil; loadingEvidence = jobID != nil
        completedVerificationKey = nil
        do {
            let evidence = try await Task.detached(priority: .utility) {
                let value = try jobID.flatMap { id in
                    try root.map { try PipelineDeliveryStore.loadAttempt(id: id, dataRoot: $0) }
                }
                let artwork: ExportArtworkSnapshot?
                if let value, value.status == .succeeded, let root {
                    artwork = try ExportArtwork.load(spec: value.spec, dataRoot: root, timelineSHA256: value.finishedTimelineSHA256)
                } else { artwork = nil }
                return (value, artwork)
            }.value
            guard !Task.isCancelled, identity == evidenceKey else { return }
            attempt = evidence.0
            artwork = evidence.1
            if let jobID { checkFailures[jobID] = nil }
        } catch {
            guard !Task.isCancelled, identity == evidenceKey else { return }
            evidenceError = error.localizedDescription
            if let jobID { checkFailures[jobID] = error.localizedDescription }
        }
        completedVerificationKey = identity
        loadingEvidence = false
    }

    private func checkFinal() async {
        isFinal = false
        guard let attempt, showsCurrentCut, let root = editor.workingRoot.flatMap({ try? ExportDataRoot.resolve(in: $0) }) else { return }
        let identity = finalKey, timeline = editor.timeline, resolver = editor.mediaResolver.snapshot()
        let belongsToReview = await Task.detached(priority: .utility) {
            PipelineDeliveryStore.isFinal(attempt, timeline: timeline, resolver: resolver, dataRoot: root)
        }.value
        guard !Task.isCancelled, identity == finalKey else { return }
        isFinal = belongsToReview
    }
}
