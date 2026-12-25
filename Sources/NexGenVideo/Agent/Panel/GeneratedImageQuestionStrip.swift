import SwiftUI

struct GeneratedImageQuestionStrip: View {
    let question: GeneratedImageQuestion
    @Binding var selection: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Review \(question.outputs.count) generated images")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
            Text("Open an image to inspect it. Select only the images to regenerate; the others will be kept.")
                .interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Text.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: AppTheme.Spacing.md) {
                    ForEach(question.outputs) { output in
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            ProductionImageThumbnail(image: output.image, images: question.outputs.map(\.image),
                                backLabel: "References", tileHeight: AppTheme.ComponentSize.sheetTileHeight,
                                probe: "agent.dialog.image.\(output.id)")
                            if case .mismatch(let line, _) = output.verdict {
                                Text(line)
                                    .interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Text.secondaryColor)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .reviewAcceptanceProbe("agent.dialog.image.mismatch.\(output.id)", text: line)
                            }
                            Toggle("Regenerate", isOn: Binding(get: { selection.contains(output.id) }, set: { value in
                                if value { selection.insert(output.id) } else { selection.remove(output.id) }
                            }))
                            .reviewAcceptanceProbe("agent.dialog.image.regenerate.\(output.id)", text: selection.contains(output.id) ? "selected" : "unselected")
                        }.frame(width: AppTheme.ComponentSize.reviewThumbnailWidth)
                    }
                }
            }
        }
        .reviewAcceptanceProbe("agent.dialog.images", text: String(question.outputs.count))
    }
}
