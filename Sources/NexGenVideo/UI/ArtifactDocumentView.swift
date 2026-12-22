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

    static func passage(_ excerpt: String, in blocks: [Self]) -> Int? {
        guard !excerpt.isEmpty else { return nil }
        let first = excerpt.components(separatedBy: "\n").first(where: { !$0.isEmpty }) ?? excerpt
        let matches = blocks.filter { $0.source.contains(first) }
        return matches.count == 1 ? matches.first?.id : nil
    }
}

struct ArtifactDocumentView: View {
    let text: String
    var report: TreatmentReviewData? = nil
    var probePrefix = "artifact.document"
    var stripsInternalMarkers = false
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
                    switch block.kind {
                    case .markdown:
                        MarkdownText(text: shown(block.source))
                    case .facts(let facts):
                        AgentBlocksView(blocks: [.keyValue(title: nil, rows: facts.map { ($0.label, shown($0.value)) })], messageID: messageID, embedded: true)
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

struct TreatmentDocumentVersionKey: PreferenceKey {
    static let defaultValue: Int? = nil
    static func reduce(value: inout Int?, nextValue: () -> Int?) { value = nextValue() ?? value }
}
