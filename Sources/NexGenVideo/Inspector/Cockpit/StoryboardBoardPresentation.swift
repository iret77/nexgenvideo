import AppKit
import NexGenEngine
import SwiftUI

/// The song a Storyboard Board is laid on: measured duration, canonical sections and the waveform envelope.
struct StoryboardBoardSong: Equatable, Sendable {
    let duration: Double
    let sections: [AnalysisSurfaceData.Section]
    let waveform: [Float]?

    /// Only the analysis of the Storyboard's own track with a canonical structure lays out the Board.
    static func resolve(_ analysis: AnalysisSurfaceData?, timing: StoryboardTimingV1, waveform: [Float]?) -> Self? {
        guard let analysis, let audio = timing.audio, analysis.songSHA256 == audio.source.sha256,
              analysis.durationS.isFinite, analysis.durationS > 0 else { return nil }
        let sections = analysis.hasCanonicalStructure ? analysis.sections : []
        let shown = waveform.flatMap { $0.isEmpty || !$0.allSatisfy({ $0.isFinite && (0...1).contains($0) }) ? nil : $0 }
        return Self(duration: analysis.durationS, sections: sections, waveform: shown)
    }
}

/// One sketch tile on the Board: a moment, or a planned shot that has no moment yet.
struct StoryboardBoardTile: Identifiable, Equatable {
    enum Sketch: Equatable {
        case image
        /// Not made yet: a calm placeholder, never a warning.
        case notMade
        /// Assigned but unreadable or rejected; the inspector names the problem.
        case unavailable
    }

    let shotID: String
    let shotNumber: Int
    let momentID: String?
    let isFirstOfShot: Bool
    let title: String
    let meta: String
    /// Song time of the tile; nil when its ticks do not map to a representable song time.
    let seconds: Double?
    let sketch: Sketch

    var id: String { momentID ?? "shot." + shotID }
    /// Everything a tile shows as text, top to bottom.
    var lines: [String] { [title, meta] }
}

struct StoryboardBoardGroup: Identifiable, Equatable {
    let section: AnalysisSurfaceData.Section?
    let tiles: [StoryboardBoardTile]

    var id: String { Self.id(section) }
    static func id(_ section: AnalysisSurfaceData.Section?) -> String {
        section.map { "storyboard.section.\($0.index)" } ?? "storyboard.section.none"
    }
}

enum StoryboardBoardPresentation {
    static let placeholderSymbol = "photo"
    static let unavailableSymbol = "photo.badge.exclamationmark"
    static let placeholderColor = AppTheme.Text.mutedColor
    static let unavailableColor = AppTheme.Status.errorColor

    static func symbol(_ sketch: StoryboardBoardTile.Sketch) -> String? {
        switch sketch {
        case .image: nil
        case .notMade: placeholderSymbol
        case .unavailable: unavailableSymbol
        }
    }

    static func color(_ sketch: StoryboardBoardTile.Sketch) -> Color {
        sketch == .unavailable ? unavailableColor : placeholderColor
    }

    static func sketch(_ moment: StoryboardTimingV1.Moment, hasImage: Bool, problem: String?) -> StoryboardBoardTile.Sketch {
        if problem != nil { return .unavailable }
        if hasImage { return .image }
        return moment.asset == nil ? .notMade : .unavailable
    }

    /// The first line of the moment's intent; the inspector shows it whole.
    static func title(_ intent: String) -> String {
        intent.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    static func meta(shotNumber: Int, seconds: Double?) -> String {
        seconds.map { "Shot \(shotNumber) · \(PackSurfaceFormat.position($0))" } ?? "Shot \(shotNumber)"
    }

    /// Song times beyond this are not a song position; the timecode formatter only takes values it can count.
    private static let maximumSongSeconds = Double(Int32.max)

    /// Song time of a timeline tick; the bound track starts `offsetTicks` into the timeline. Nil when it does not fit.
    static func songSeconds(_ tick: Int64, timing: StoryboardTimingV1) -> Double? {
        let source = tick.subtractingReportingOverflow(timing.audio?.offsetTicks ?? 0)
        guard !source.overflow else { return nil }
        let seconds = timing.timebase.seconds(for: source.partialValue)
        return seconds.isFinite && seconds >= 0 && seconds <= maximumSongSeconds ? seconds : nil
    }

    /// The section containing a song time, compared in seconds; the last section also holds the song's end.
    static func section(at seconds: Double?, song: StoryboardBoardSong?) -> AnalysisSurfaceData.Section? {
        guard let song, let seconds, seconds.isFinite, seconds >= 0, seconds <= song.duration else { return nil }
        return song.sections.first {
            $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start && $0.end <= song.duration
                && $0.start <= seconds && (seconds < $0.end || (seconds == song.duration && $0.end == song.duration))
        }
    }

    /// Where selecting a section scrolls: its own group, else the next group in song order, else the last one before it.
    static func scrollTarget(section index: Int, song: StoryboardBoardSong?, groups: [StoryboardBoardGroup]) -> String? {
        guard let section = song?.sections.first(where: { $0.index == index }) else { return nil }
        let sectioned = groups.filter { $0.section != nil }
        if let own = sectioned.first(where: { $0.section?.index == index }) { return own.id }
        if let next = sectioned.first(where: { ($0.section?.start ?? 0) >= section.end }) { return next.id }
        return sectioned.last(where: { ($0.section?.end ?? 0) <= section.start })?.id ?? groups.first?.id
    }

    static func tiles(timing: StoryboardTimingV1, steps: [StoryboardV2.StoryStep], problems: [String: String],
                      images: Set<String>) -> [StoryboardBoardTile] {
        timing.shots.enumerated().flatMap { index, shot -> [StoryboardBoardTile] in
            let number = index + 1
            guard !shot.moments.isEmpty else {
                let seconds = songSeconds(shot.startTicks, timing: timing)
                let action = steps.first { $0.id == shot.primaryStepID }?.action ?? ""
                return [.init(shotID: shot.id, shotNumber: number, momentID: nil, isFirstOfShot: true, title: title(action),
                    meta: meta(shotNumber: number, seconds: seconds), seconds: seconds, sketch: .notMade)]
            }
            return shot.moments.enumerated().map { offset, moment in
                let tick = shot.startTicks.addingReportingOverflow(moment.offsetTicks)
                let seconds = tick.overflow ? nil : songSeconds(tick.partialValue, timing: timing)
                return .init(shotID: shot.id, shotNumber: number, momentID: moment.id, isFirstOfShot: offset == 0,
                    title: title(moment.intent), meta: meta(shotNumber: number, seconds: seconds), seconds: seconds,
                    sketch: sketch(moment, hasImage: images.contains(moment.id), problem: problems[moment.id]))
            }
        }
    }

    static func groups(_ snapshot: StoryboardBundleSnapshot, song: StoryboardBoardSong?, images: Set<String>) -> [StoryboardBoardGroup] {
        groups(timing: snapshot.timing, steps: snapshot.storyboard.steps, problems: snapshot.sketchProblems, song: song, images: images)
    }

    /// Tiles grouped under the song section they fall in, in song order; without sections, one unlabeled group.
    static func groups(timing: StoryboardTimingV1, steps: [StoryboardV2.StoryStep], problems: [String: String],
                       song: StoryboardBoardSong?, images: Set<String>) -> [StoryboardBoardGroup] {
        let tiles = tiles(timing: timing, steps: steps, problems: problems, images: images)
        guard let song, !song.sections.isEmpty else { return tiles.isEmpty ? [] : [.init(section: nil, tiles: tiles)] }
        var grouped: [Int: [StoryboardBoardTile]] = [:]
        var outside: [StoryboardBoardTile] = []
        for tile in tiles {
            if let section = section(at: tile.seconds, song: song) { grouped[section.index, default: []].append(tile) }
            else { outside.append(tile) }
        }
        let sectioned = song.sections.sorted { $0.start < $1.start }.compactMap { section in
            grouped[section.index].map { StoryboardBoardGroup(section: section, tiles: $0) }
        }
        return outside.isEmpty ? sectioned : sectioned + [.init(section: nil, tiles: outside)]
    }

    /// A band click selects the section under it; clicking the selected band again clears the selection.
    static func selectBand(at seconds: Double, song: StoryboardBoardSong?, current: Int?) -> Int? {
        guard let section = section(at: seconds, song: song) else { return current }
        return section.index == current ? nil : section.index
    }

    /// The section before or after the selected one; both ends keep their section.
    static func neighbour(of current: Int?, forward: Bool, song: StoryboardBoardSong?) -> Int? {
        let sections = (song?.sections ?? []).sorted { $0.start < $1.start }
        guard let position = sections.firstIndex(where: { $0.index == current }) else {
            return forward ? sections.first?.index ?? current : current
        }
        let target = position + (forward ? 1 : -1)
        return sections.indices.contains(target) ? sections[target].index : current
    }

    /// The smallest whole sketch tile: the smallest media thumbnail over both caption lines, with the Board's padding around it.
    static func smallestTileHeight(interfaceScale: CGFloat) -> CGFloat {
        let captions = [AppTheme.Typography.ui, AppTheme.Typography.metadata].map { size in
            let font = NSFont.systemFont(ofSize: size * interfaceScale)
            return (font.ascender - font.descender + font.leading).rounded(.up)
        }
        return CGFloat(AppTheme.MediaPanel.thumbnailSmall) / AppTheme.MediaPanel.thumbnailAspect
            + captions.reduce(0, +) + 2 * AppTheme.Spacing.xs + AppTheme.Spacing.xxs + 2 * AppTheme.Spacing.lg
    }

    /// The song lanes stay above the Board while a whole tile fits below them; in a shorter column they scroll with it.
    static func lanesScroll(columnHeight: CGFloat, lanesHeight: CGFloat, interfaceScale: CGFloat) -> Bool {
        columnHeight - lanesHeight < smallestTileHeight(interfaceScale: interfaceScale)
    }
}

/// The face of a sketch tile: the media library's grid thumbnail with one title line and one muted shot line.
struct StoryboardSketchTileView: View {
    let tile: StoryboardBoardTile
    let image: CGImage?
    let selected: Bool
    let accent: Color
    /// The visible Board height a whole tile has to fit into.
    var maxHeight: CGFloat = .infinity

    var body: some View {
        StoryboardTileStack(maxHeight: maxHeight, spacing: AppTheme.Spacing.xs) {
            AssetThumbnailFrame(fill: image == nil ? AppTheme.Background.raisedColor : AppTheme.Background.overlayColor) {
                if let image {
                    Image(image, scale: 1, label: Text(tile.title)).resizable().aspectRatio(contentMode: .fit)
                } else if let symbol = StoryboardBoardPresentation.symbol(tile.sketch) {
                    Image(systemName: symbol)
                        .interfaceFont(size: AppTheme.Typography.title)
                        .foregroundStyle(StoryboardBoardPresentation.color(tile.sketch))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(selected ? accent : AppTheme.Background.clearColor, lineWidth: AppTheme.BorderWidth.thick))
            .background {
                if let id = tile.momentID, image != nil {
                    AppTheme.Background.clearColor.reviewAcceptanceProbe("storyboard.sketch.inspect.\(id)")
                }
            }
            Text(tile.title)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, AppTheme.Spacing.xs)
                .padding(.top, AppTheme.Spacing.xxs)
            Text(tile.meta)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, AppTheme.Spacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A 16:9 thumbnail over its caption lines; it shrinks to fit `maxHeight`, but never below the smallest media thumbnail.
struct StoryboardTileStack: Layout {
    let maxHeight: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil }
            ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
        let frames = Self.frames(width: width, maxHeight: maxHeight, spacing: spacing, captions: captionHeights(width: width, subviews: subviews))
        return CGSize(width: width, height: frames.last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = Self.frames(width: bounds.width, maxHeight: maxHeight, spacing: spacing,
                                 captions: captionHeights(width: bounds.width, subviews: subviews))
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func captionHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        subviews.dropFirst().map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }

    /// The thumbnail's frame first, then one full-width frame per caption line.
    static func frames(width: CGFloat, maxHeight: CGFloat, spacing: CGFloat, captions: [CGFloat]) -> [CGRect] {
        let ratio = AppTheme.MediaPanel.thumbnailAspect
        let captionHeight = captions.reduce(0, +) + spacing * CGFloat(captions.count)
        let smallest = min(width, CGFloat(AppTheme.MediaPanel.thumbnailSmall)) / ratio
        let thumbnailHeight = max(smallest, min(width / ratio, maxHeight - captionHeight))
        var frames = [CGRect(x: 0, y: 0, width: thumbnailHeight * ratio, height: thumbnailHeight)]
        var y = thumbnailHeight
        for caption in captions {
            y += spacing
            frames.append(CGRect(x: 0, y: y, width: width, height: caption))
            y += caption
        }
        return frames
    }
}
