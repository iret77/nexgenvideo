import NexGenEngine
import SwiftUI

/// The sheet tile of an input: its picture over one line with its name, the used range or its state below.
struct RenderReviewTileFace: View {
    let title: String
    var detail: String?
    let picture: FilmTileView.Picture
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        let width = AppTheme.ComponentSize.sheetTileMinWidth * scale
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            FilmTileImage(picture: picture)
                .frame(width: width, height: AppTheme.ComponentSize.sheetTileHeight * scale)
                .background(AppTheme.Background.overlayColor)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                Text(title).foregroundStyle(AppTheme.Text.secondaryColor)
                if let detail { Text(detail).foregroundStyle(AppTheme.Text.mutedColor).monospacedDigit() }
            }
            .interfaceFont(size: AppTheme.Typography.metadata)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .frame(minWidth: width, maxWidth: width * 2, alignment: .leading)
    }
}

/// An input's tile. An image opens in the image viewer, a video in the player with exactly its used range.
private struct RenderReviewInputTile: View {
    let input: RenderReviewPresentation.Input
    let home: URL
    let root: URL
    var gallery: [ProductionImage] = []
    let probe: String
    let proof: String
    let play: (RenderReviewPresentation.Input) -> Void

    var body: some View {
        ProductionPictureView(content: .picture(input.picture(root: root))) { picture in
            Group {
                if input.medium == .image {
                    ProductionPictureOpenButton(image: input.image(home: home, root: root), backLabel: "Render Review",
                        probe: probe + ".open", images: gallery, description: description(picture)) { face(picture) }
                } else {
                    Button { play(input) } label: { face(picture) }
                        .buttonStyle(FilmTileButtonStyle())
                        .help(description(picture))
                        .accessibilityLabel(description(picture))
                        .accessibilityHint("Plays the video")
                }
            }
            .reviewAcceptanceProbe(probe, state: isDecoded(picture), text: proof)
        }
    }

    private func face(_ picture: FilmTileView.Picture) -> some View {
        RenderReviewTileFace(title: input.title, detail: input.detail, picture: picture)
    }

    private func isDecoded(_ picture: FilmTileView.Picture) -> Bool {
        if case .image = picture { true } else { false }
    }

    private func description(_ picture: FilmTileView.Picture) -> String {
        var parts = [input.title]
        if let detail = input.detail { parts.append(detail) }
        if case .unavailable = picture {
            parts.append(String(localized: "The file is missing, changed or cannot be opened. Restore the original file."))
        }
        return parts.joined(separator: ", ")
    }
}

extension RenderReviewPresentation.Input {
    func picture(root: URL) -> ProductionPicture {
        .init(root: root, path: reference.path, sha256: reference.sha256, range: medium == .video ? range : nil)
    }

    func image(home: URL, root: URL) -> ProductionImage {
        .init(id: id, home: home, root: root, path: reference.path, title: title, group: "render-review", sha256: reference.sha256)
    }
}

/// One shot of Render Review: what it is made from, its final direction, its findings and its inspection.
struct RenderReviewShotCard: View {
    typealias Presentation = RenderReviewPresentation

    let shot: Presentation.Shot
    let number: Int
    let order: [String]
    let home: URL
    let root: URL
    let inputs: Presentation.Inputs
    let predecessor: Presentation.Predecessor?
    let findings: [Presentation.Row]
    let elsewhere: Presentation.Elsewhere?
    let writable: Bool
    @Binding var inspected: Bool
    let keep: (RenderReviewV1.Finding) -> Void
    let remove: (RenderReviewV1.Finding) -> Void
    @State private var playing: Presentation.Input?

    private var confirmation: String {
        shot.sourceMode == .imported ? String(localized: "Source range inspected") : String(localized: "Inputs and direction inspected")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            header
            tiles(inputs.used, includesPredecessor: true)
            audio(inputs.used)
            ForEach(findings) { row in
                RenderReviewFindingRow(row: row, shots: Presentation.shots(of: row.finding, order: order), writable: writable,
                    keep: { keep(row.finding) }, remove: { remove(row.finding) })
            }
            if let steering = Presentation.steering(shot.steering) {
                Text(steering).foregroundStyle(AppTheme.Text.secondaryColor).lineLimit(1).truncationMode(.tail).help(steering)
            }
            if let prompt = shot.compiledPrompt { direction(prompt) }
            if !inputs.planning.isEmpty {
                DisclosureSection("Storyboard and review references") {
                    tiles(inputs.planning, includesPredecessor: false)
                    audio(inputs.planning)
                }
            }
        }
        .padding(AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Background.raisedColor, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        .sheet(item: $playing) { input in
            ProductionVideoInspectionView(reference: input.reference, dataRoot: root, title: input.title, sourceRange: input.range)
        }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Text("Shot \(number)").fontWeight(AppTheme.FontWeight.semibold).accessibilityAddTraits(.isHeader)
            if let elsewhere {
                let owners = elsewhere.shotNumbers.map { "Shot \($0)" }.joined(separator: ", ")
                RenderReviewGlyph(weight: elsewhere.blocking ? .blocking : .note,
                    description: elsewhere.blocking ? String(localized: "Also affected by a finding that blocks approval, listed in \(owners)")
                        : String(localized: "Also mentioned in a finding listed in \(owners)"))
            }
            Spacer(minLength: AppTheme.Spacing.sm)
            Toggle(confirmation, isOn: $inspected)
                .toggleStyle(.checkbox)
                .disabled(!writable)
                .accessibilityLabel("Shot \(number): \(confirmation)")
                .reviewAcceptanceProbe("render-review.inspected.\(shot.shotID)", state: inspected)
        }
        .lineLimit(1)
    }

    private func direction(_ prompt: String) -> some View {
        let probe = "render-review.final-direction.\(shot.shotID)"
        return DisclosureSection("Final direction", probe: probe + ".expand") {
            if let model = shot.modelID {
                Text(ModelRegistry.displayName(for: model)).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
            }
            Text(prompt)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .background { ReviewAcceptanceProbe(identifier: probe, state: nil, text: prompt) }
        }
        .id(prompt)
    }

    @ViewBuilder private func tiles(_ values: [Presentation.Input], includesPredecessor: Bool) -> some View {
        let pictures = values.filter { $0.medium != .audio }
        let recipe = includesPredecessor ? shot.review.predecessor : nil
        if !pictures.isEmpty || recipe != nil {
            let gallery = pictures.filter { $0.medium == .image }.map { $0.image(home: home, root: root) }
            WrapLayout(spacing: AppTheme.Spacing.md, topAligned: true) {
                if let recipe { predecessorTile(recipe) }
                ForEach(pictures) { input in
                    RenderReviewInputTile(input: input, home: home, root: root, gallery: gallery,
                        probe: "render-review.preview.\(shot.shotID).\(input.reference.id)", proof: input.reference.sha256) { playing = $0 }
                }
            }
        }
    }

    @ViewBuilder private func audio(_ values: [Presentation.Input]) -> some View {
        ForEach(values.filter { $0.medium == .audio }) { input in
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                Text(input.title).lineLimit(1).truncationMode(.tail).foregroundStyle(AppTheme.Text.secondaryColor)
                ProductionAudioInputPreview(reference: input.reference, dataRoot: root, sourceRange: input.range, wholeSong: false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(input.title)
            .reviewAcceptanceProbe("render-review.preview.\(shot.shotID).\(input.reference.id)", text: input.reference.sha256)
        }
    }

    @ViewBuilder private func predecessorTile(_ recipe: RenderReviewV1.PredecessorRecipe) -> some View {
        let title = Presentation.title(recipe.strategy, shotNumber: order.firstIndex(of: recipe.predecessorShotID).map { $0 + 1 })
        let probe = "render-review.predecessor." + shot.shotID
        let proof = recipe.strategy.rawValue + ":" + recipe.predecessorShotID
        switch predecessor {
        case .ready(let path, let sha256, let range):
            RenderReviewInputTile(input: .init(title: title,
                medium: recipe.strategy == .frameContinuation ? .image : .video,
                reference: .init(id: "predecessor", role: "predecessor", path: path, sha256: sha256), range: range),
                home: home, root: root, probe: probe, proof: proof) { playing = $0 }
        case .unavailable:
            waiting(title, state: String(localized: "Unavailable"), picture: .unavailable,
                help: String(localized: "The selected take changed, is missing or does not run to the end of its video. Review that shot's take again."))
                .reviewAcceptanceProbe(probe, state: false, text: proof)
        case .notMade, nil:
            waiting(title, state: String(localized: "Not available yet"), picture: .missing,
                help: String(localized: "It becomes available when a take of that shot is selected."))
                .reviewAcceptanceProbe(probe, state: false, text: proof)
        }
    }

    private func waiting(_ title: String, state: String, picture: FilmTileView.Picture, help: String) -> some View {
        RenderReviewTileFace(title: title, detail: state, picture: picture)
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([title, state, help].joined(separator: ", "))
    }
}

/// Red marks what blocks approval; a note or an accepted concern stays neutral.
struct RenderReviewGlyph: View {
    let weight: RenderReviewPresentation.Row.Weight
    let description: String

    var body: some View {
        Image(systemName: weight == .blocking ? "exclamationmark.triangle.fill" : weight == .accepted ? "checkmark.circle" : "info.circle")
            .foregroundStyle(weight == .blocking ? AppTheme.Status.errorColor : AppTheme.Text.secondaryColor)
            .help(description)
            .accessibilityLabel(description)
    }
}

/// A finding on one line; category, full text, shots and the acceptance reason are in its details.
struct RenderReviewFindingRow: View {
    let row: RenderReviewPresentation.Row
    let shots: String
    let writable: Bool
    let keep: () -> Void
    let remove: () -> Void
    @State private var expanded = false

    private var meaning: String {
        let kind = RenderReviewPresentation.label(row.finding.kind)
        return switch row.weight {
        case .blocking: String(localized: "\(kind), blocks approval")
        case .accepted: String(localized: "\(kind), kept intentionally")
        case .note: kind
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.sm) {
                RenderReviewGlyph(weight: row.weight, description: meaning)
                Text(row.finding.message.replacingOccurrences(of: "\n", with: " "))
                    .truncationMode(.tail)
                    .help(row.finding.message)
                Spacer(minLength: AppTheme.Spacing.none)
                if row.origin == .earlier {
                    Text("Earlier review").foregroundStyle(AppTheme.Text.mutedColor).fixedSize()
                }
                DisclosureSection(isExpanded: $expanded, accessibilityTitle: Text("Details of \(row.finding.message)")) { EmptyView() } label: {
                    Text("Details")
                }
                .fixedSize()
                if row.canKeep {
                    Button("Keep intentionally…", action: keep)
                        .buttonStyle(.capsule(.secondary, size: .regular)).disabled(!writable).fixedSize()
                } else if row.origin == .unsaved {
                    Button("Remove", action: remove).buttonStyle(InlineActionButtonStyle()).disabled(!writable).fixedSize()
                }
            }
            .lineLimit(1)
            if expanded {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text(row.finding.message).foregroundStyle(AppTheme.Text.primaryColor)
                    Text("\(meaning) · \(RenderReviewPresentation.label(row.finding.category))")
                    if !shots.isEmpty { Text(shots) }
                    if let reason = row.finding.acceptanceReason { Text("Accepted: \(reason)") }
                    if row.origin == .unsaved { Text("Not recorded yet") }
                }
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, AppTheme.Spacing.lg)
            }
        }
    }
}
