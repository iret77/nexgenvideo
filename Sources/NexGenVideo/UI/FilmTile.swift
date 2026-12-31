import SwiftUI

/// The Storyboard Board's tile for a shot or a take: the 16:9 picture over one line, identity on the left and time on the right.
struct FilmTileView: View {
    enum Picture {
        case loading
        case missing
        case unavailable
        case image(CGImage)
    }

    enum Mark: Equatable, CaseIterable {
        case chosen, reviewed, rejected
        /// Blocks approval or damages the video.
        case problem

        var symbol: String {
            switch self {
            case .chosen: "checkmark.circle.fill"
            case .reviewed: "checkmark.circle"
            case .rejected: "xmark.circle"
            case .problem: "exclamationmark.triangle.fill"
            }
        }

        var color: Color {
            switch self {
            case .chosen: AppTheme.Status.successColor
            case .reviewed, .rejected: AppTheme.Text.secondaryColor
            case .problem: AppTheme.Status.errorColor
            }
        }
    }

    let title: String
    var time: String?
    let picture: Picture
    var mark: Mark?
    var selected = false
    /// The visible height a whole tile has to fit into.
    var maxHeight: CGFloat = .infinity
    @Environment(\.projectPalette) private var palette

    var body: some View {
        StoryboardTileStack(maxHeight: maxHeight, spacing: AppTheme.Spacing.xs) {
            FilmTilePicture(picture: picture)
                .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(selected ? palette.accent : AppTheme.Background.clearColor, lineWidth: AppTheme.BorderWidth.thick))
                .overlay(alignment: .topTrailing) {
                    if let mark {
                        Image(systemName: mark.symbol)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                            .foregroundStyle(mark.color)
                            .shadow(AppTheme.Shadow.control)
                            .padding(AppTheme.Spacing.sm)
                    }
                }
            FilmTileLine(title: title, time: time, selected: selected)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Whole seconds without decimals, a fraction with one digit, less than a tenth with two.
    nonisolated static func duration(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let text = String(format: seconds > 0 && seconds < 0.1 ? "%.2f" : "%.1f", locale: Locale(identifier: "en_US_POSIX"), seconds)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " s"
    }
}

/// The line below a film tile's picture.
struct FilmTileLine: View {
    let title: String
    var time: String?
    var selected = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            Text(title)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
                .truncationMode(.tail)
            Spacer(minLength: AppTheme.Spacing.none)
            if let time {
                Text(time)
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .monospacedDigit()
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, AppTheme.Spacing.xs)
    }
}

/// The 16:9 picture of a film tile: the whole image, or the symbol for one that is missing or cannot be shown.
struct FilmTilePicture: View {
    let picture: FilmTileView.Picture

    var body: some View { AssetThumbnailFrame { FilmTileImage(picture: picture) } }
}

/// The whole image without a frame of its own, or the symbol that stands for it.
struct FilmTileImage: View {
    let picture: FilmTileView.Picture

    var body: some View {
        switch picture {
        case .loading: ProgressView().controlSize(.small)
        case .missing: symbol(.notMade)
        case .unavailable: symbol(.unavailable)
        case .image(let image): Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
        }
    }

    @ViewBuilder private func symbol(_ sketch: StoryboardBoardTile.Sketch) -> some View {
        if let name = StoryboardBoardPresentation.symbol(sketch) {
            Image(systemName: name)
                .interfaceFont(size: AppTheme.Typography.title)
                .foregroundStyle(StoryboardBoardPresentation.color(sketch))
        }
    }
}

/// A clickable tile keeps the tile's own look; keyboard focus and the disabled state show like on every other control.
struct FilmTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Chrome(configuration: configuration) }

    private struct Chrome: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(isEnabled ? (configuration.isPressed ? AppTheme.Opacity.strong : AppTheme.Opacity.opaque)
                    : AppTheme.Opacity.disabledControl)
                .contentShape(Rectangle())
                .modifier(ControlKeyboardFocusRing(radius: AppTheme.Radius.sm))
        }
    }
}

/// Tiles in equal columns that fill the width, the same column width in every group of a page.
struct FilmTileGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.interfaceScale) private var scale

    var body: some View {
        FilmTileGridLayout(minimum: AppTheme.MediaPanel.thumbnailLarge * scale, spacing: AppTheme.Spacing.mdLg) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Pictures in equal columns: as many as fit `minimum`, or exactly `columns`.
struct PictureGrid<Content: View>: View {
    var minimum: CGFloat = AppTheme.ComponentSize.sheetTileMinWidth
    var columns: Int? = nil
    var spacing: CGFloat = AppTheme.Spacing.sm
    @ViewBuilder let content: () -> Content

    var body: some View {
        FilmTileGridLayout(minimum: minimum, spacing: spacing, columns: columns) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Builds every tile, so a tile below the visible part stays reachable; its picture loads once it is scrolled into view.
struct FilmTileGridLayout: SwiftUI.Layout {
    let minimum: CGFloat
    let spacing: CGFloat
    var columns: Int? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(AppTheme.Spacing.none, $0) : nil } ?? minimum
        return CGSize(width: width, height: frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    // The default merges guides through badge overlays, creating a secondary-layer layout cycle.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: LayoutSubviews, cache: inout ()) -> CGFloat? { nil }

    private func frames(width: CGFloat, subviews: LayoutSubviews) -> [CGRect] {
        let column = Self.columnWidth(width: width, minimum: minimum, spacing: spacing, columns: columns)
        return Self.frames(width: width, minimum: minimum, spacing: spacing, columns: columns,
            heights: subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height })
    }

    static func columnCount(width: CGFloat, minimum: CGFloat, spacing: CGFloat, columns: Int? = nil) -> Int {
        if let columns { return max(1, columns) }
        guard width.isFinite, minimum + spacing > 0 else { return 1 }
        return max(1, Int((width + spacing) / (minimum + spacing)))
    }

    static func columnWidth(width: CGFloat, minimum: CGFloat, spacing: CGFloat, columns: Int? = nil) -> CGFloat {
        let count = CGFloat(columnCount(width: width, minimum: minimum, spacing: spacing, columns: columns))
        return max(0, (width - spacing * (count - 1)) / count)
    }

    static func frames(width: CGFloat, minimum: CGFloat, spacing: CGFloat, columns: Int? = nil, heights: [CGFloat]) -> [CGRect] {
        let count = columnCount(width: width, minimum: minimum, spacing: spacing, columns: columns)
        let column = columnWidth(width: width, minimum: minimum, spacing: spacing, columns: columns)
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for start in stride(from: 0, to: heights.count, by: count) {
            let row = heights[start..<min(start + count, heights.count)]
            for (offset, height) in row.enumerated() {
                frames.append(CGRect(x: CGFloat(offset) * (column + spacing), y: y, width: column, height: height))
            }
            y += (row.max() ?? 0) + spacing
        }
        return frames
    }
}

/// The heading over a group of tiles.
struct FilmTileHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
            .tracking(AppTheme.Tracking.wide)
            .textCase(.uppercase)
            .foregroundStyle(AppTheme.Text.mutedColor)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}
