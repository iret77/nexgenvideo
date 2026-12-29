import SwiftUI

/// The images of a review question as a wrapping grid: marked images first, the chosen ones framed.
struct GeneratedImageQuestionStrip: View {
    let question: GeneratedImageQuestion
    @Binding var selection: Set<String>
    var accent: Color = AppTheme.Accent.primary
    @Environment(\.interfaceScale) private var scale

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: AppTheme.ComponentSize.reviewThumbnailWidth * scale), spacing: AppTheme.Spacing.md, alignment: .top)]
    }

    var body: some View {
        let ordered = question.reviewOrder
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Open an image to inspect it. Select only the images to regenerate; the others will be kept.")
                .interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Spacing.md) {
                ForEach(ordered) { output in
                    tile(output, gallery: ordered.map(\.image))
                }
            }
            if let names = question.fullSelection(selection) {
                Text(names)
                    .interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Text.secondaryColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .reviewAcceptanceProbe("agent.dialog.images.names", text: names)
            }
        }
        .reviewAcceptanceProbe("agent.dialog.images", text: String(question.outputs.count))
    }

    private func tile(_ output: GeneratedImageQuestion.Output, gallery: [ProductionImage]) -> some View {
        let isOn = selection.contains(output.id)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ProductionImageThumbnail(image: output.image, images: gallery,
                backLabel: "References", tileHeight: AppTheme.ComponentSize.sheetTileHeight * scale,
                probe: "agent.dialog.image.\(output.id)")
                .accessibilityValue(Text(output.mark ?? ""), isEnabled: output.mark != nil)
            if let mark = output.mark {
                Label(mark, systemImage: output.isMismatch ? "exclamationmark.triangle" : "arrow.clockwise")
                    .interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Status.warningColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                    .reviewAcceptanceProbe("agent.dialog.image.\(output.isMismatch ? "mismatch" : "suggested").\(output.id)", text: mark)
            }
            Toggle("Regenerate", isOn: Binding(get: { selection.contains(output.id) }, set: { value in
                if value { selection.insert(output.id) } else { selection.remove(output.id) }
            }))
            .accessibilityLabel(String(localized: "Regenerate \(output.image.title)"))
            .reviewAcceptanceProbe("agent.dialog.image.regenerate.\(output.id)", text: isOn ? "selected" : "unselected")
        }
        .modifier(ChoiceTileFrame(isOn: isOn, accent: accent))
    }
}
