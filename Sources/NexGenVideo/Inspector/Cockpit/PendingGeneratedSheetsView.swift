import SwiftUI

struct PendingGeneratedSheetsView: View {
    let outputs: [GeneratedImageQuestion.Output]
    let waiting: Bool

    private var names: [String] { Set(outputs.map(\.elementName)).sorted() }

    private var ordered: [GeneratedImageQuestion.Output] {
        names.flatMap { name in outputs.filter { $0.elementName == name } }
    }

    var body: some View {
        ForEach(names, id: \.self) { name in
            InspectorSection(name) {
                Text(waiting ? "Waiting for your decision" : "Waiting for reference assignment")
                    .interfaceFont(size: AppTheme.Typography.ui).foregroundStyle(AppTheme.Text.secondaryColor)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: AppTheme.ComponentSize.sheetTileMinWidth),
                    spacing: AppTheme.Spacing.sm)], alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    ForEach(outputs.filter { $0.elementName == name }) { output in
                        ProductionImageThumbnail(image: output.image, images: ordered.map(\.image),
                            backLabel: "References", probe: "bible.pending.sheet.\(output.id)")
                    }
                }
            }
        }
    }
}
