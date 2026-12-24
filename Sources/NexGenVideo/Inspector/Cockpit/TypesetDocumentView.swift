import SwiftUI

/// The reading column of an expanded document: one measure wide, with the document padding.
struct DocumentColumn<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) { content() }
            .padding(.vertical, AppTheme.Spacing.xl)
            .padding(.horizontal, AppTheme.Spacing.lgXl)
            .frame(maxWidth: AppTheme.ComponentSize.documentColumnMaxWidth, alignment: .leading)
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
    /// Probe on the shown section label or range, with the text the acceptance reads.
    var rangeProbe: (id: String, text: String)? = nil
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
                                StructureSectionLabel(section: section)
                                    .background {
                                        if let rangeProbe, section.id == sections.first?.id {
                                            ReviewAcceptanceProbe(identifier: rangeProbe.id, state: nil, text: rangeProbe.text)
                                        }
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let rangeText {
                        Text(rangeText)
                            .interfaceFont(size: AppTheme.Typography.ui)
                            .foregroundStyle(AppTheme.Text.secondaryColor)
                            .monospacedDigit()
                            .background {
                                if let rangeProbe { ReviewAcceptanceProbe(identifier: rangeProbe.id, state: nil, text: rangeProbe.text) }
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
         rangeText: String? = nil, rangeProbe: (id: String, text: String)? = nil) {
        self.init(kicker: kicker, sections: sections, title: title, subtitle: subtitle, rangeText: rangeText,
                  rangeProbe: rangeProbe, showsTrailing: false) { EmptyView() }
    }
}

struct DocumentFact: Identifiable, Equatable {
    let id: Int
    let label: String
    let value: String
    var section: AnalysisSurfaceData.Section? = nil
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
                    .frame(width: AppTheme.ComponentSize.cockpitLabelWidth, alignment: .leading)
                    Text(row.value)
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
    var lead: String? = nil
    var report: TreatmentReviewData? = nil
    var sections: [AnalysisSurfaceData.Section] = []
    /// Fact labels under the heading `factSectionsHeading` that name one song section get that section's swatch.
    var factSections: [String: AnalysisSurfaceData.Section] = [:]
    var factSectionsHeading: String? = nil
    var probePrefix = "artifact.document"
    var stripsInternalMarkers = false

    private func shown(_ value: String) -> String {
        stripsInternalMarkers ? TreatmentDisplayText.clean(value) : value
    }

    var body: some View {
        let blocks = ArtifactDocumentBlock.parse(text)
        let parts = Self.parts(blocks)
        let headingSections = Self.headingSections(blocks: blocks, sections: sections)
        DocumentColumn {
            if let lead { DocumentLead(text: lead, probe: probePrefix + ".lead") }
            ForEach(Array(parts.enumerated()), id: \.offset) { offset, part in
                if offset > 0 { AppDivider() }
                let swatches = part.first.flatMap { TreatmentDocumentReader.headingText($0.source) } == factSectionsHeading
                    && factSectionsHeading != nil ? factSections : [:]
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    ForEach(part) { block in blockView(block, headingSection: headingSections[block.id], factSections: swatches) }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func blockView(_ block: ArtifactDocumentBlock, headingSection: AnalysisSurfaceData.Section?,
                           factSections: [String: AnalysisSurfaceData.Section]) -> some View {
        if let heading = TreatmentDocumentReader.headingText(block.source) {
            let time = report?.sections.first(where: { $0.blockID == block.id })
            DocumentHeaderBlock(sections: headingSection.map { [$0] } ?? [],
                                title: shown(Self.title(heading: heading, timed: headingSection != nil || time != nil)),
                                rangeText: headingSection == nil ? time?.label : nil,
                                rangeProbe: time.map { (id: probePrefix + ".time.\(block.id)", text: $0.label) })
                .reviewAcceptanceProbe(probePrefix + ".block.\(block.id)", text: shown(block.source))
        } else {
            switch block.kind {
            case .markdown:
                MarkdownText(text: shown(block.source))
                    .reviewAcceptanceProbe(probePrefix + ".block.\(block.id)", text: shown(block.source))
            case .facts(let facts):
                DocumentFacts(rows: facts.enumerated().map { index, fact in
                    DocumentFact(id: index, label: fact.label, value: TreatmentDisplayText.inline(shown(fact.value)),
                                 section: factSections[fact.label])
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
