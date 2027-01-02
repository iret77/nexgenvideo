import SwiftUI

/// The reading column of an expanded document: one measure wide, with the document padding.
/// `fillsWidth` gives lists the whole width without side padding; the caller limits its running text.
struct DocumentColumn<Content: View>: View {
    var fillsWidth = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) { content() }
            .padding(.vertical, AppTheme.Spacing.xl)
            .padding(.horizontal, fillsWidth ? AppTheme.Spacing.none : AppTheme.Spacing.lgXl)
            .frame(maxWidth: fillsWidth ? .infinity : AppTheme.ComponentSize.documentColumnMaxWidth, alignment: .leading)
    }
}

/// A document's opening: its first sentence as the lead, any further text in the reading flow.
struct DocumentOpening: View {
    let text: String
    let probePrefix: String

    var body: some View {
        let opening = TreatmentDisplayText.opening(text)
        if let sentence = opening.sentence { DocumentLead(text: sentence, probe: probePrefix + ".lead") }
        if !opening.rest.isEmpty {
            MarkdownText(text: opening.rest)
                .reviewAcceptanceProbe(probePrefix + ".opening", text: opening.rest)
        }
    }
}

/// The one-sentence summary at the top of a document.
struct DocumentLead: View {
    let text: String
    let probe: String

    var body: some View {
        Text(text)
            .interfaceFont(size: AppTheme.Typography.section)
            .lineSpacing(AppTheme.Typography.readingLineSpacing)
            .foregroundStyle(AppTheme.Text.primaryColor)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .reviewAcceptanceProbe(probe, text: text)
    }
}

/// A scene, section or heading: kicker and song section on top, then title and setting.
struct DocumentHeaderBlock<Trailing: View>: View {
    var kicker: String? = nil
    var sections: [AnalysisSurfaceData.Section] = []
    var title: String? = nil
    var subtitle: String? = nil
    /// A range without a measured section, shown as neutral text, e.g. from a Script header.
    var rangeText: String? = nil
    /// Probe on the shown range of the first section, or on `rangeText`, reporting the rendered text.
    var rangeProbe: String? = nil
    var showsTrailing = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if kicker != nil || !sections.isEmpty || rangeText != nil || showsTrailing {
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                    if let kicker {
                        Text(kicker.uppercased())
                            .interfaceFont(size: AppTheme.Typography.metadata)
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                    }
                    if !sections.isEmpty {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            ForEach(sections) { section in
                                StructureSectionLabel(section: section,
                                                      rangeProbe: section.id == sections.first?.id ? rangeProbe : nil)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let rangeText {
                        Text(rangeText)
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .monospacedDigit()
                            .background {
                                if let rangeProbe { ReviewAcceptanceProbe(identifier: rangeProbe, state: nil, text: rangeText) }
                            }
                        Spacer(minLength: AppTheme.Spacing.sm)
                    } else {
                        Spacer(minLength: AppTheme.Spacing.sm)
                    }
                    if showsTrailing { trailing() }
                }
            }
            if let title {
                Text(title)
                    .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let subtitle {
                Text(subtitle)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, AppTheme.Spacing.mdLg)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.ActivityPanel.cardRadius, style: .continuous)
            .fill(AppTheme.Background.raisedColor))
    }
}

extension DocumentHeaderBlock where Trailing == EmptyView {
    init(kicker: String? = nil, sections: [AnalysisSurfaceData.Section] = [], title: String? = nil, subtitle: String? = nil,
         rangeText: String? = nil, rangeProbe: String? = nil) {
        self.init(kicker: kicker, sections: sections, title: title, subtitle: subtitle, rangeText: rangeText,
                  rangeProbe: rangeProbe, showsTrailing: false) { EmptyView() }
    }
}

struct DocumentFact: Identifiable, Equatable {
    let id: Int
    let label: String
    /// May carry inline markdown.
    let value: String
    var section: AnalysisSurfaceData.Section? = nil
}

/// The label column of a label-value row; it grows with the interface scale, so a label keeps its words whole.
struct CockpitLabelColumn: ViewModifier {
    @Environment(\.interfaceScale) private var interfaceScale
    var isFixed = true

    func body(content: Content) -> some View {
        content.frame(width: isFixed ? AppTheme.ComponentSize.cockpitLabelWidth * interfaceScale : nil, alignment: .leading)
    }
}

/// Label-value parts of a document in the structure list container.
struct DocumentFacts: View {
    let rows: [DocumentFact]

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            ForEach(rows) { row in
                if row.id != rows.first?.id { AppDivider() }
                HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
                    HStack(spacing: AppTheme.Spacing.smMd) {
                        if let section = row.section {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.xs)
                                .fill(PackSurfacePalette.section(section.index))
                                .frame(width: AppTheme.IconSize.xxs, height: AppTheme.IconSize.xxs)
                        }
                        Text(row.label)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .modifier(CockpitLabelColumn())
                    Text(MarkdownText.parseInline(row.value))
                        .foregroundStyle(AppTheme.Text.primaryColor)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, AppTheme.Spacing.md)
                .padding(.vertical, AppTheme.Spacing.sm)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .background(AppTheme.Background.surfaceColor)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.sm))
        .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
            .strokeBorder(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline))
    }
}

/// A numbered paragraph row, e.g. one Script action.
struct DocumentNumberedRow<Content: View>: View {
    let number: Int
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.md) {
            ValueChip("\(number)", label: String(localized: "Action")) { EmptyView() }
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A markdown document typeset as header blocks per heading, reading paragraphs and fact containers.
/// Probes keep the block ids of `ArtifactDocumentBlock.parse`.
struct MarkdownDocumentView: View {
    let text: String
    /// The text the document opens with, e.g. its summary.
    var lead: String? = nil
    var report: TreatmentReviewData? = nil
    var sections: [AnalysisSurfaceData.Section] = []
    /// Fact labels in the block `factSectionsBlock` that name one song section get that section's swatch.
    var factSections: [String: AnalysisSurfaceData.Section] = [:]
    var factSectionsBlock: Int? = nil
    var probePrefix = "artifact.document"
    var stripsInternalMarkers = false
    var fillsWidth = false

    private func shown(_ value: String) -> String {
        stripsInternalMarkers ? TreatmentDisplayText.clean(value) : value
    }

    var body: some View {
        let blocks = ArtifactDocumentBlock.parse(text)
        let parts = Self.parts(blocks)
        let headingSections = Self.headingSections(blocks: blocks, sections: sections)
        DocumentColumn(fillsWidth: fillsWidth) {
            if let lead { DocumentOpening(text: shown(lead), probePrefix: probePrefix) }
            ForEach(Array(parts.enumerated()), id: \.offset) { offset, part in
                if offset > 0 { AppDivider() }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    ForEach(part) { block in blockView(block, headingSection: headingSections[block.id]) }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func blockView(_ block: ArtifactDocumentBlock, headingSection: AnalysisSurfaceData.Section?) -> some View {
        if let heading = TreatmentDocumentReader.headingText(block.source) {
            let time = report?.sections.first(where: { $0.blockID == block.id })
            // With a review report, a heading shows its song section only where the report proves it.
            let section = report == nil || time != nil ? headingSection : nil
            DocumentHeaderBlock(sections: section.map { [$0] } ?? [],
                                title: shown(Self.title(heading: heading, timed: section != nil || time != nil)),
                                rangeText: section == nil ? time?.label : nil,
                                rangeProbe: time.map { _ in probePrefix + ".time.\(block.id)" })
                .reviewAcceptanceProbe(probePrefix + ".block.\(block.id)", text: shown(block.source))
        } else {
            switch block.kind {
            case .markdown:
                MarkdownText(text: shown(block.source))
                    .frame(maxWidth: fillsWidth ? AppTheme.ComponentSize.treatmentReadingMaxWidth : nil, alignment: .leading)
                    .reviewAcceptanceProbe(probePrefix + ".block.\(block.id)", text: shown(block.source))
            case .facts(let facts):
                DocumentFacts(rows: facts.enumerated().map { index, fact in
                    DocumentFact(id: index, label: shown(fact.label), value: TreatmentDisplayText.line(shown(fact.value)),
                                 section: block.id == factSectionsBlock ? factSections[fact.label] : nil)
                })
                .reviewAcceptanceProbe(probePrefix + ".block.\(block.id)", text: shown(block.source))
            }
        }
    }

    /// A heading's title: with a shown song range, the text without its time ("Intro (0:00–0:32): Arrival" → "Arrival",
    /// "Red circle (0:00–0:06)" → "Red circle").
    static func title(heading: String, timed: Bool) -> String {
        guard timed, let regex = try? NSRegularExpression(
                pattern: #"^(.+?)\s*\(\d+:\d{2}(?:\s*[–—-]\s*\d+:\d{2})?\)\s*[:–—-]?\s*(.*)$"#),
              let match = regex.firstMatch(in: heading, range: NSRange(heading.startIndex..., in: heading)),
              let name = Range(match.range(at: 1), in: heading), let rest = Range(match.range(at: 2), in: heading)
        else { return heading }
        let after = heading[rest].trimmingCharacters(in: .whitespaces)
        return after.isEmpty ? String(heading[name]) : after
    }

    /// Blocks grouped at each heading; text before the first heading forms its own part.
    static func parts(_ blocks: [ArtifactDocumentBlock]) -> [[ArtifactDocumentBlock]] {
        var result: [[ArtifactDocumentBlock]] = []
        for block in blocks {
            if TreatmentDocumentReader.headingText(block.source) != nil || result.isEmpty { result.append([block]) }
            else { result[result.count - 1].append(block) }
        }
        return result
    }

    /// The song section each heading block names, as the Treatment summary maps it.
    static func headingSections(blocks: [ArtifactDocumentBlock],
                                sections: [AnalysisSurfaceData.Section]) -> [Int: AnalysisSurfaceData.Section] {
        let song = sections.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
        var result: [Int: AnalysisSurfaceData.Section] = [:]
        for section in song {
            if let block = TreatmentSummary.headingBlock(for: section, in: blocks, sections: song) { result[block] = section }
        }
        return result
    }
}
