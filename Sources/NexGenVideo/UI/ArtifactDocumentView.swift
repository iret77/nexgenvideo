import SwiftUI

struct ArtifactDocumentBlock: Identifiable, Equatable {
    enum Kind: Equatable {
        case markdown
        case facts([Fact])
    }
    struct Fact: Equatable {
        let label: String
        let value: String
    }
    let id: Int
    let source: String
    let kind: Kind

    static func parse(_ text: String) -> [Self] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [Self] = []
        var buffer: [String] = []
        var fenced = false
        func flush() {
            guard !buffer.isEmpty else { return }
            let source = buffer.joined(separator: "\n")
            let facts = buffer.compactMap(fact)
            blocks.append(Self(id: blocks.count, source: source,
                kind: facts.count == buffer.count ? .facts(facts) : .markdown))
            buffer = []
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { fenced.toggle(); buffer.append(line); continue }
            if !fenced && trimmed.isEmpty { flush(); continue }
            if !fenced && (trimmed.hasPrefix("#") || (fact(line) != nil && buffer.contains(where: { fact($0) == nil }))) { flush() }
            buffer.append(line)
            if !fenced && trimmed.hasPrefix("#") { flush() }
        }
        flush()
        return blocks
    }

    private static func fact(_ line: String) -> Fact? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("**"), let close = text.dropFirst(2).range(of: "**") else { return nil }
        let label = String(text[text.index(text.startIndex, offsetBy: 2)..<close.lowerBound])
        var value = String(text[close.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard label.hasSuffix(":") || value.hasPrefix(":") else { return nil }
        if value.hasPrefix(":") { value.removeFirst(); value = value.trimmingCharacters(in: .whitespaces) }
        guard !value.isEmpty else { return nil }
        return Fact(label: label.hasSuffix(":") ? String(label.dropLast()) : label, value: value)
    }

    /// The blocks a verbatim excerpt spans, or nil when it is missing or occurs more than once.
    static func passage(_ excerpt: String, in blocks: [Self]) -> ClosedRange<Int>? {
        let parts = parse(excerpt).map { $0.source.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, let last = parts.last, blocks.count >= parts.count else { return nil }
        let starts = (0...(blocks.count - parts.count)).filter { start in
            guard parts.count > 1 else { return blocks[start].source.contains(first) }
            let end = start + parts.count - 1
            return blocks[start].source.trimmingCharacters(in: .whitespaces).hasSuffix(first)
                && blocks[end].source.trimmingCharacters(in: .whitespaces).hasPrefix(last)
                && (1..<(parts.count - 1)).allSatisfy {
                    blocks[start + $0].source.trimmingCharacters(in: .whitespaces) == parts[$0]
                }
        }
        guard starts.count == 1, let start = starts.first else { return nil }
        return start...(start + parts.count - 1)
    }
}

struct ArtifactDocumentView: View {
    let text: String
    var report: TreatmentReviewData? = nil
    var probePrefix = "artifact.document"
    var stripsInternalMarkers = false
    /// One colour for all of the text, for excerpts that stay in the background.
    var textColor: Color? = nil
    @State private var messageID = UUID()

    private func shown(_ value: String) -> String {
        stripsInternalMarkers ? TreatmentDisplayText.clean(value) : value
    }

    var body: some View {
        let blocks = ArtifactDocumentBlock.parse(text)
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(blocks) { block in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    if let section = report?.sections.first(where: { $0.blockID == block.id }) {
                        ValueChip(section.label, systemImage: "clock", label: String(localized: "Song section"))
                            .reviewAcceptanceProbe(probePrefix + ".time.\(block.id)", text: section.label)
                    }
                    if let textColor {
                        MarkdownText(text: shown(block.source), color: textColor)
                    } else if case .facts(let facts) = block.kind {
                        AgentBlocksView(blocks: [.keyValue(title: nil, rows: facts.map { (shown($0.label), shown($0.value)) })], messageID: messageID, embedded: true)
                    } else {
                        MarkdownText(text: shown(block.source))
                    }
                }
                .id(block.id)
                .reviewAcceptanceProbe(probePrefix + ".block.\(block.id)", text: shown(block.source))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The planned shots of the shown Shot Planning or Shot List, for the workspace header.
struct ProductionShotCountKey: PreferenceKey {
    static let defaultValue: Int? = nil
    static func reduce(value: inout Int?, nextValue: () -> Int?) { value = nextValue() ?? value }
}

struct TreatmentDocumentVersionKey: PreferenceKey {
    static let defaultValue: Int? = nil
    static func reduce(value: inout Int?, nextValue: () -> Int?) { value = nextValue() ?? value }
}
