import NexGenEngine
import SwiftUI

/// What an export's card says and offers for its state.
enum ExportJobPresentation {
    enum Action: String { case cancel, retry, reveal }

    /// The one action that fits the state, or none.
    static func action(canCancel: Bool, canRetry: Bool, canReveal: Bool) -> Action? {
        if canCancel { return .cancel }
        if canReveal { return .reveal }
        return canRetry ? .retry : nil
    }

    /// A finished export whose files no longer pass their check is a problem; a cancelled one is not.
    static func mark(_ status: ExportJobStatus, filesFailedCheck: Bool) -> FilmTileView.Mark? {
        switch status {
        case .completed: filesFailedCheck ? .problem : .chosen
        case .failed, .interrupted: .problem
        case .cancelled: .rejected
        case .pending, .preparing, .exporting, .cancelling: nil
        }
    }

    /// Format, length and date; an export without a usable result names its cause instead of format and length.
    static func meta(status: ExportJobStatus, format: String?, seconds: Double?, cause: String?, date: Date) -> String {
        let day = date.formatted(.dateTime.day().month(.abbreviated))
        let facts: [String?] = if let cause { [sentence(cause)] }
            else if status == .cancelled { [String(localized: "Cancelled")] }
            else if [.failed, .interrupted].contains(status) { [String(localized: "The export did not finish.")] }
            else { [format, seconds.map(PackSurfaceFormat.mmss)] }
        return (facts.compactMap { $0 } + [day]).joined(separator: " · ")
    }

    /// The first sentence of a message; the rest stays in the details.
    static func sentence(_ message: String) -> String {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        var first: String?
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { value, _, _, stop in
            first = value
            stop = true
        }
        return (first ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func format(_ kind: ExportJobKind, width: Int?, height: Int?) -> String? {
        switch kind {
        case .video:
            guard let width, let height else { return nil }
            return "\(width) × \(height)"
        case .xml: return ExportMode.xml.rawValue
        case .fcpxml: return ExportMode.fcpxml.rawValue
        case .project: return ExportMode.ngvProject.rawValue
        }
    }
}

/// The picture and the output size of a video export, read from its delivery record.
struct ExportCardSource: Equatable, Sendable {
    var picture = ProductionPictureContent.missing
    var width: Int?
    var height: Int?

    /// The export's own poster; without a usable one, the first frame of its finished file.
    static func read(jobID: String, dataRoot: URL, output: URL?, outputSHA256: String?) throws -> Self {
        guard let attempt = try PipelineDeliveryStore.recordedAttempt(id: jobID, dataRoot: dataRoot) else { return .init() }
        var source = Self(width: attempt.probeQC?.width ?? attempt.spec.width, height: attempt.probeQC?.height ?? attempt.spec.height)
        let artwork: ExportArtworkSnapshot?
        do {
            artwork = try ExportArtwork.load(spec: attempt.spec, dataRoot: dataRoot, timelineSHA256: attempt.finishedTimelineSHA256)
        } catch {
            artwork = nil
            source.picture = .unavailable
        }
        if let artwork {
            source.picture = .picture(.init(root: dataRoot, path: artwork.pngPath, sha256: artwork.pngSHA256))
        } else if let output, let outputSHA256 {
            source.picture = .picture(.init(root: output.deletingLastPathComponent().resolvingSymlinksInPath(),
                path: output.lastPathComponent, sha256: outputSHA256))
        }
        return source
    }
}

/// One export: its poster, title and state, one line of facts and the action that fits; everything else is in its details.
struct ExportJobCard<Details: View>: View {
    typealias Presentation = ExportJobPresentation

    let job: ExportJob
    let selected: Bool
    /// Why the files of a finished export did not pass their last check.
    let checkFailure: String?
    let canRetry: Bool
    /// Rises with every requested file check, so a restored poster shows again.
    let verification: Int
    @Binding var showsDetails: Bool
    let select: () -> Void
    let perform: (Presentation.Action) -> Void
    let details: Details?
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.interfaceScale) private var scale
    @Environment(\.projectPalette) private var palette
    @State private var source: ExportCardSource?

    private struct SourceKey: Equatable {
        let home: URL?
        let status: ExportJobStatus
        let verification: Int
    }

    private var fileProblem: String? {
        guard job.status == .completed else { return nil }
        return job.canReveal ? checkFailure : String(localized: "The exported file is missing.")
    }

    private var cause: String? { [.failed, .interrupted].contains(job.status) ? job.failure : fileProblem }

    private var meta: String {
        Presentation.meta(status: job.status, format: Presentation.format(job.kind, width: source?.width, height: source?.height),
            seconds: job.durationSeconds, cause: cause, date: job.createdAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.md) {
                picture
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    summary
                    if !job.status.isTerminal {
                        ProgressView(value: job.progress)
                            .tint(palette.accent)
                            .reviewAcceptanceProbe("export.history.\(job.id).progress", text: String(job.progress))
                    }
                    HStack(spacing: AppTheme.Spacing.md) {
                        action
                        DisclosureSection(probe: "export.details.\(job.id)", isExpanded: $showsDetails,
                            accessibilityTitle: Text("Details of \(job.title)")) { EmptyView() } label: { Text("Details") }
                            .fixedSize()
                    }
                }
            }
            if showsDetails, let details {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) { details }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(selected ? AppTheme.Background.prominentColor : AppTheme.Background.raisedColor,
                    in: RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .task(id: SourceKey(home: editor.workingRoot, status: job.status, verification: verification)) { await loadSource() }
    }

    private var summary: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                HStack(spacing: AppTheme.Spacing.sm) {
                    Text(job.title)
                        .fontWeight(AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .truncationMode(.middle)
                    Spacer(minLength: AppTheme.Spacing.none)
                    state
                }
                Text(meta)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .monospacedDigit()
                    .truncationMode(.tail)
                    .help(cause ?? meta)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .reviewAcceptanceProbe("export.history.\(job.id)", text: job.status.rawValue)
    }

    @ViewBuilder private var state: some View {
        if let mark = Presentation.mark(job.status, filesFailedCheck: fileProblem != nil) {
            let label = fileProblem == nil ? job.detail : String(localized: "File check failed")
            Image(systemName: mark.symbol)
                .foregroundStyle(mark.color)
                .help(label)
                .accessibilityLabel(label)
        } else {
            Text("\(Int(job.progress * 100))%")
                .monospacedDigit()
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .help(job.detail)
                .accessibilityLabel("\(job.detail), \(Int(job.progress * 100))%")
        }
    }

    @ViewBuilder private var action: some View {
        if let value = Presentation.action(canCancel: job.canCancel, canRetry: canRetry, canReveal: job.canReveal) {
            Button { perform(value) } label: {
                switch value {
                case .cancel: Text("Cancel")
                case .retry: Text("Retry")
                case .reveal: Text("Reveal")
                }
            }
            .buttonStyle(.capsule(.secondary, size: .small))
            .reviewAcceptanceProbe("export.job.\(job.id).\(value.rawValue)")
        }
    }

    @ViewBuilder private var picture: some View {
        if let source {
            ProductionPictureView(content: source.picture, probe: "export.poster.\(job.id)") { picture in
                if case .picture(let value) = source.picture, value.isImage, let home = editor.workingRoot {
                    ProductionPictureOpenButton(image: .init(id: "export-\(job.id)", home: home, root: value.root, path: value.path,
                        title: job.title, group: "exports", sha256: value.sha256), backLabel: String(localized: "Exports"),
                        probe: "export.poster.\(job.id).open") { face(picture) }
                } else {
                    face(picture).accessibilityHidden(true)
                }
            }
        } else {
            face(job.kind == .video ? .loading : .missing).accessibilityHidden(true)
        }
    }

    private func face(_ picture: FilmTileView.Picture) -> some View {
        FilmTileImage(picture: picture)
            .frame(width: AppTheme.ComponentSize.sheetTileMinWidth * scale, height: AppTheme.ComponentSize.sheetTileHeight * scale)
            .background(AppTheme.Background.overlayColor)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
    }

    private func loadSource() async {
        guard job.kind == .video, let home = editor.workingRoot else { return }
        let id = job.id, output = job.destinationURL, sha256 = job.outputSHA256
        let value = await Task.detached(priority: .userInitiated) {
            try? ExportCardSource.read(jobID: id, dataRoot: ExportDataRoot.resolve(in: home), output: output, outputSHA256: sha256)
        }.value
        guard !Task.isCancelled else { return }
        source = value ?? .init(picture: .unavailable)
    }
}
