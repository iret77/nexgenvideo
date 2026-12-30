import SwiftUI

// The host's fixed vocabulary of cockpit-surface primitives (docs/ui/pack-surfaces.html). A pack
// declares WHICH surface kind it wants; the host renders it from these. All values via AppTheme.

/// Section band / swatch colors, cycled by section index so adjacent sections stay distinct. None of them is or
/// resembles a status color: on these surfaces amber means "your turn" and red a problem.
enum PackSurfacePalette {
    static let colors: [Color] = [
        Color(AppTheme.TrackColor.video), AppTheme.Accent.pack, AppTheme.Accent.primary, Color(AppTheme.TrackColor.image),
    ]
    static func section(_ index: Int) -> Color {
        colors[((index % colors.count) + colors.count) % colors.count]
    }
}

enum PackSurfaceFormat {
    /// `m:ss` timecode. Guards non-finite/negative so a malformed value never renders "nan".
    static func mmss(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// A chosen position: `m:ss`, with hundredths only when it lies between whole seconds.
    static func position(_ seconds: Double) -> String {
        abs(seconds - seconds.rounded()) < 0.005 ? mmss(seconds) : measuredTimecode(seconds)
    }

    /// Whole-song or whole-film length; precise timecodes stay with excerpts and positions.
    static func totalDuration(value: Int64, timescale: Int32) -> String {
        timescale > 0 ? mmss(Double(value) / Double(timescale)) : mmss(0)
    }

    static func measuredTimecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.00" }
        let centiseconds = Int((seconds * 100).rounded())
        return String(
            format: "%d:%02d.%02d",
            centiseconds / 6000,
            (centiseconds % 6000) / 100,
            centiseconds % 100
        )
    }
}

/// A labelled value tile. `id` is the label (labels are unique within a row).
struct StatTile: Identifiable, Equatable {
    var id: String { label }
    let label: String
    let value: String
    var muted: Bool = false
}

/// Stat tiles at their value's width, wrapping only when the row is full; only an over-wide value truncates.
struct StatRow: View {
    let tiles: [StatTile]

    var body: some View {
        WrapLayout(spacing: AppTheme.Spacing.sm) {
            ForEach(tiles) { tile in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(tile.label.uppercased())
                        .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                        .tracking(AppTheme.Tracking.wide)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                    Text(tile.value)
                        .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(tile.muted ? AppTheme.Text.mutedColor : AppTheme.Text.primaryColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .monospacedDigit()
                        .help(tile.value)
                        .reviewAcceptanceProbe("pack.stat.value.\(tile.id)", text: tile.value)
                }
                .frame(minWidth: AppTheme.ComponentSize.packSurfaceStatTileMinWidth, alignment: .leading)
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.smMd)
                .background(AppTheme.Background.surfaceColor)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
                )
                .reviewAcceptanceProbe("pack.stat.tile.\(tile.id)", text: tile.value)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .reviewAcceptanceProbe("pack.stat.row")
    }
}

struct KeyValueRow: Identifiable, Equatable {
    var id: String { label }
    let label: String
    let value: String
}

struct PackSurfaceKeyValueList: View {
    let title: String?
    let rows: [KeyValueRow]

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if let title {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            VStack(spacing: AppTheme.Spacing.none) {
                ForEach(rows) { row in
                    HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
                        Text(row.label)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        Text(row.value)
                            .foregroundStyle(AppTheme.Text.primaryColor)
                            .multilineTextAlignment(.trailing)
                    }
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.vertical, AppTheme.Spacing.xs)
                    if row.id != rows.last?.id { AppDivider() }
                }
            }
            .background(AppTheme.Background.surfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                    .strokeBorder(
                        AppTheme.Border.subtleColor,
                        lineWidth: AppTheme.BorderWidth.hairline
                    )
            )
        }
    }
}

/// The beat grid: section bands across the top, beat ticks below, downbeats emphasized. Drawn on a
/// Canvas so hundreds of beats render as marks, not hundreds of views. Time labels and seeking belong to
/// the enclosing analysis lanes (`AnalysisTimeRuler`), so every lane shares one scale.
struct BeatTimeline: View {
    let duration: Double
    let beats: [Double]
    let downbeats: [Double]
    let sections: [AnalysisSurfaceData.Section]
    var selectedSectionIndex: Int? = nil
    /// Without beats the timeline is only its section band.
    var showsBeats = true

    static func section(atFraction fraction: Double, duration: Double,
                        sections: [AnalysisSurfaceData.Section]) -> AnalysisSurfaceData.Section? {
        guard fraction.isFinite, duration.isFinite, duration > 0, (0...1).contains(fraction) else { return nil }
        let time = fraction * duration
        return sections.first {
            $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start
                && $0.end <= duration && $0.start <= time
                && (time < $0.end || (time == duration && $0.end == duration))
        }
    }

    var body: some View {
        Canvas { ctx, size in
            guard duration.isFinite, duration > 0 else { return }
            let w = size.width, h = size.height
            let bandHeight = AppTheme.ComponentSize.beatTimelineBandHeight
            func x(_ t: Double) -> CGFloat { CGFloat(min(max(t, 0), duration) / duration) * w }

            for section in sections {
                let x0 = x(section.start), x1 = x(section.end)
                let rect = CGRect(x: x0, y: 0, width: max(1, x1 - x0), height: bandHeight)
                ctx.fill(Path(rect), with: .color(PackSurfacePalette.section(section.index).opacity(AppTheme.Opacity.prominent)))
                if section.index == selectedSectionIndex {
                    ctx.stroke(Path(rect.insetBy(dx: AppTheme.BorderWidth.thin, dy: AppTheme.BorderWidth.thin)),
                        with: .color(AppTheme.Text.primaryColor), lineWidth: AppTheme.BorderWidth.medium)
                }
            }
            guard showsBeats else { return }
            let top = bandHeight + AppTheme.Spacing.xs
            for beat in beats {
                var path = Path()
                path.move(to: CGPoint(x: x(beat), y: top + (h - top) * 0.55))
                path.addLine(to: CGPoint(x: x(beat), y: h))
                ctx.stroke(path, with: .color(AppTheme.Text.mutedColor), lineWidth: AppTheme.BorderWidth.thin)
            }
            for downbeat in downbeats {
                var path = Path()
                path.move(to: CGPoint(x: x(downbeat), y: top))
                path.addLine(to: CGPoint(x: x(downbeat), y: h))
                ctx.stroke(path, with: .color(AppTheme.Accent.timecodeColor), lineWidth: AppTheme.BorderWidth.medium)
            }
        }
        .frame(height: showsBeats ? AppTheme.ComponentSize.packSurfaceRowHeight : AppTheme.ComponentSize.beatTimelineBandHeight)
        .background(AppTheme.Background.surfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }
}

struct StructureHierarchyList: View {
    let sections: [AnalysisSurfaceData.HierarchySection]
    var selectedSectionIndex: Int? = nil
    var onSelectSection: ((AnalysisSurfaceData.Section) -> Void)? = nil
    /// One story line per section index; when present it replaces the measurement source in the row.
    var beatLines: [Int: String]? = nil
    var probePrefix: String? = nil

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            ForEach(sections) { section in
                VStack(spacing: AppTheme.Spacing.none) {
                    if let onSelectSection {
                        Button { onSelectSection(section.section) } label: { sectionRow(section) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(section.section.index == selectedSectionIndex ? .isSelected : [])
                            .background {
                                if WorkspaceUIAcceptance.isRequested {
                                    AppRelaunchClickProbe(identifier: "analysis.section.\(section.section.index)",
                                        acceptanceState: section.section.index == selectedSectionIndex)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .allowsHitTesting(false)
                                }
                            }
                    } else {
                        sectionRow(section)
                    }
                    ForEach(section.segments.indices, id: \.self) { segmentOffset in
                        let segment = section.segments[segmentOffset]
                        segmentRow(segment, number: segmentOffset + 1)
                        ForEach(segment.phrases.indices, id: \.self) { phraseOffset in
                            phraseRow(segment.phrases[phraseOffset], number: phraseOffset + 1)
                        }
                    }
                }
                if section.id != sections.last?.id {
                    AppDivider()
                }
            }
        }
        .background(AppTheme.Background.surfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
        )
    }

    private func sectionRow(_ row: AnalysisSurfaceData.HierarchySection) -> some View {
        let label = row.section.label ?? "Section \(row.section.index + 1)"
        let beat = beatLines.map { $0[row.section.index] ?? "" }
        return HStack(spacing: AppTheme.Spacing.smMd) {
            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                .fill(PackSurfacePalette.section(row.section.index))
                .frame(width: AppTheme.IconSize.xxs, height: AppTheme.IconSize.xxs)
            Text(label)
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .lineLimit(beat == nil ? nil : 1)
                .frame(width: beat == nil ? nil : AppTheme.ComponentSize.cockpitLabelWidth, alignment: .leading)
            if let beat {
                Text(beat)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(beat)
            } else {
                if let source = row.section.source {
                    Text(source)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                }
                Spacer(minLength: AppTheme.Spacing.sm)
            }
            if beat == nil {
                range(row.section.start, row.section.end, color: AppTheme.Text.secondaryColor)
            } else {
                range(row.section.start, row.section.end, color: AppTheme.Text.tertiaryColor, format: PackSurfaceFormat.mmss)
            }
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.xs)
        .contentShape(Rectangle())
        .background(row.section.index == selectedSectionIndex
            ? AppTheme.Background.raisedColor : AppTheme.Background.clearColor)
        .background {
            if let probePrefix {
                ReviewAcceptanceProbe(identifier: probePrefix + ".\(row.section.index)", state: nil, text: beat ?? label)
            }
        }
    }

    private func segmentRow(_ segment: AnalysisSurfaceData.HierarchySegment, number: Int) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "rectangle.split.3x1")
                .frame(width: AppTheme.IconSize.xs)
            Text("Segment \(number)")
            Spacer(minLength: AppTheme.Spacing.sm)
            range(segment.start, segment.end, color: AppTheme.Text.tertiaryColor)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .foregroundStyle(AppTheme.Text.tertiaryColor)
        .padding(.leading, AppTheme.Spacing.xl)
        .padding(.trailing, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.xxs)
        .background(AppTheme.Background.raisedColor.opacity(AppTheme.Opacity.faint))
    }

    private func phraseRow(_ phrase: AnalysisSurfaceData.HierarchyPhrase, number: Int) -> some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            Image(systemName: "minus")
                .frame(width: AppTheme.IconSize.xs)
            Text("Phrase \(number)")
            Spacer(minLength: AppTheme.Spacing.sm)
            range(phrase.start, phrase.end, color: AppTheme.Text.mutedColor)
        }
        .interfaceFont(size: AppTheme.Typography.metadata)
        .foregroundStyle(AppTheme.Text.mutedColor)
        .padding(.leading, AppTheme.Spacing.xxl)
        .padding(.trailing, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.xxs)
    }

    private func range(_ start: Double, _ end: Double, color: Color,
                       format: (Double) -> String = PackSurfaceFormat.measuredTimecode) -> some View {
        Text("\(format(start)) – \(format(end))")
            .foregroundStyle(color)
            .monospacedDigit()
    }
}

/// A song section's swatch, name and measured range, as in the structure list.
struct StructureSectionLabel: View {
    let section: AnalysisSurfaceData.Section
    var showsSource = false
    /// Acceptance probe on the rendered range, reporting exactly the shown text.
    var rangeProbe: String? = nil

    var body: some View {
        HStack(spacing: AppTheme.Spacing.smMd) {
            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                .fill(PackSurfacePalette.section(section.index))
                .frame(width: AppTheme.IconSize.xxs, height: AppTheme.IconSize.xxs)
            Text(section.label ?? "Section \(section.index + 1)")
                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                .foregroundStyle(AppTheme.Text.primaryColor)
            if showsSource, let source = section.source {
                Text(source)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
            }
            Spacer(minLength: AppTheme.Spacing.sm)
            let range = "\(PackSurfaceFormat.measuredTimecode(section.start)) – \(PackSurfaceFormat.measuredTimecode(section.end))"
            Text(range)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .monospacedDigit()
                .background {
                    if let rangeProbe { ReviewAcceptanceProbe(identifier: rangeProbe, state: nil, text: range) }
                }
        }
    }
}

struct AnalysisEnergyTimeline: View {
    let duration: Double
    let samples: [AnalysisSurfaceData.EnergySample]
    var selectedSection: AnalysisSurfaceData.Section?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text("Measured energy · normalized RMS")
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            Canvas { context, size in
                guard duration.isFinite, duration > 0 else { return }
                if let selectedSection {
                    let start = CGFloat(selectedSection.start / duration) * size.width
                    let end = CGFloat(selectedSection.end / duration) * size.width
                    context.fill(Path(CGRect(x: start, y: 0, width: max(0, end - start), height: size.height)),
                        with: .color(AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.faint)))
                }
                var path = Path()
                for (index, sample) in samples.enumerated() {
                    let point = CGPoint(x: CGFloat(sample.t / duration) * size.width,
                        y: CGFloat(1 - sample.rms) * size.height)
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(AppTheme.Accent.timecodeColor), lineWidth: AppTheme.BorderWidth.thin)
            }
            .frame(height: AppTheme.ComponentSize.packSurfaceRowHeight)
            .background(AppTheme.Background.surfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .accessibilityLabel("Measured energy over \(PackSurfaceFormat.mmss(duration))")
        }
    }
}


struct AnalysisWaveformTimeline: View {
    let samples: [Float]
    var showsCaption = true

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if showsCaption {
                Text("Source waveform · amplitude envelope")
                    .interfaceFont(size: AppTheme.Typography.metadata)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            Canvas { context, size in
                guard !samples.isEmpty else { return }
                var path = Path()
                let columns = max(1, Int(size.width.rounded(.up)))
                for column in 0..<columns {
                    let first = column * samples.count / columns
                    let end = min(samples.count, max(first + 1, (column + 1) * samples.count / columns))
                    guard first < end else { continue }
                    let amplitude = CGFloat(1 - (samples[first..<end].min() ?? 1)) * size.height / 2
                    let x = CGFloat(column) * size.width / CGFloat(columns)
                    path.move(to: CGPoint(x: x, y: size.height / 2 - amplitude))
                    path.addLine(to: CGPoint(x: x, y: size.height / 2 + amplitude))
                }
                context.stroke(path, with: .color(AppTheme.Text.secondaryColor), lineWidth: AppTheme.BorderWidth.hairline)
            }
            .frame(height: AppTheme.ComponentSize.packSurfaceRowHeight)
            .background(AppTheme.Background.surfaceColor)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
            .accessibilityLabel("Waveform from the verified analyzed track")
        }
    }
}
