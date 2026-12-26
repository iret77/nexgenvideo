import NexGenEngine
import SwiftUI

/// A finding on one line beside its picture, in the look of `RenderReviewFindingRow`; everything else is in its details.
struct ReviewFindingRow<Picture: View, Action: View, Details: View>: View {
    let line: String
    /// Where the finding is, e.g. "0:12 · Shot 4".
    var place: String?
    let weight: RenderReviewPresentation.Row.Weight
    /// What the glyph says to VoiceOver and as help.
    let meaning: String
    /// Opens the details whenever this becomes true; it never closes them.
    var needsDetails = false
    var probe: String?
    var probeText: String?
    var detailsProbe: String?
    @ViewBuilder let picture: () -> Picture
    @ViewBuilder let action: () -> Action
    @ViewBuilder let details: () -> Details
    /// A click on the sentence; the picture and the controls have their own.
    var open: (() -> Void)?
    @State private var expanded = false
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(spacing: AppTheme.Spacing.md) {
                picture()
                // A narrow pane keeps the sentence readable by moving the controls below it, where they wrap.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppTheme.Spacing.md) {
                        sentence
                        HStack(spacing: AppTheme.Spacing.md) { controls }.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        sentence
                        WrapLayout(spacing: AppTheme.Spacing.sm) { controls }
                    }
                }
            }
            if expanded {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text(line).foregroundStyle(AppTheme.Text.primaryColor)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    details()
                }
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .onChange(of: needsDetails, initial: true) { _, needed in if needed { expanded = true } }
    }

    @ViewBuilder private var sentence: some View {
        if let open {
            probed.onTapGesture(perform: open)
        } else {
            probed
        }
    }

    @ViewBuilder private var probed: some View {
        if let probe {
            text.reviewAcceptanceProbe(probe, text: probeText)
        } else {
            text
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(spacing: AppTheme.Spacing.sm) {
                RenderReviewGlyph(weight: weight, description: meaning)
                Text(line.replacingOccurrences(of: "\n", with: " "))
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .truncationMode(.tail)
                    .help(line)
            }
            if let place {
                Text(place)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
        .frame(idealWidth: AppTheme.ComponentSize.sheetTileMinWidth * 2 * scale, maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var controls: some View {
        DisclosureSection(probe: detailsProbe, isExpanded: $expanded, accessibilityTitle: Text("Details of \(line)")) { EmptyView() } label: {
            Text("Details")
        }
        .fixedSize()
        action()
    }
}

/// The picture of a finding in a box of fixed size, so nothing moves when it arrives. An image opens in the image viewer.
struct ReviewFindingPicture: View {
    /// Nil while it is still being looked up.
    let content: ProductionPictureContent?
    var image: ProductionImage?
    var backLabel = ""
    var selected = false
    let probe: String
    @Environment(\.interfaceScale) private var scale
    @Environment(\.projectPalette) private var palette

    var body: some View {
        Group {
            if let content {
                ProductionPictureView(content: content, probe: probe) { picture in
                    if let image, case .image = picture {
                        ProductionPictureOpenButton(image: image, backLabel: backLabel, probe: probe + ".open") {
                            FilmTilePicture(picture: picture)
                        }
                    } else {
                        FilmTilePicture(picture: picture)
                    }
                }
            } else {
                FilmTilePicture(picture: .loading)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
            .strokeBorder(selected ? palette.accent : AppTheme.Background.clearColor, lineWidth: AppTheme.BorderWidth.thick)
            .allowsHitTesting(false))
        .frame(width: AppTheme.ComponentSize.sheetTileMinWidth * scale)
        .fixedSize(horizontal: false, vertical: true)
    }
}
