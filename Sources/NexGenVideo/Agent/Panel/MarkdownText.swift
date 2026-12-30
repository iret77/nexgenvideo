import SwiftUI

/// Fenced code blocks render as styled panels; inline + headings collapse into a single
/// AttributedString rendered by one Text view to minimize hosted-text count in the transcript.
struct MarkdownText: View {
    let text: String
    /// Colour of prose and lists; quotes, code and tables keep their own.
    var color: Color = AppTheme.Text.primaryColor
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            ForEach(Array(Self.cachedParse(text, scale: interfaceScale).enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let attr):
                    Text(attr)
                        .interfaceFont(size: AppTheme.Typography.reading)
                        .foregroundStyle(color)
                        .lineSpacing(AppTheme.Typography.readingLineSpacing)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                case .list(let items):
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                                Text(item.marker).foregroundStyle(AppTheme.Text.secondaryColor)
                                Text(item.text).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .interfaceFont(size: AppTheme.Typography.reading)
                    .foregroundStyle(color)
                    .lineSpacing(AppTheme.Typography.readingLineSpacing)

                case .quote(let text):
                    Text(text).italic().textSelection(.enabled)
                        .interfaceFont(size: AppTheme.Typography.reading)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .lineSpacing(AppTheme.Typography.readingLineSpacing)
                        .padding(.leading, AppTheme.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                case .code(let language, let code):
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                        if let language, !language.isEmpty {
                            Text(language)
                                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.medium, design: .monospaced)
                                .foregroundStyle(AppTheme.Text.mutedColor)
                                .textCase(.uppercase)
                        }
                        Text(code)
                            .interfaceFont(size: AppTheme.Typography.ui, design: .monospaced)
                            .foregroundStyle(AppTheme.Text.primaryColor)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(AppTheme.Spacing.md)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                                    .fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.moderate))
                            )
                    }

                case .table(let header, let rows, let alignments):
                    Grid(alignment: .topLeading, horizontalSpacing: AppTheme.Spacing.mdLg, verticalSpacing: AppTheme.Spacing.sm) {
                        GridRow {
                            ForEach(Array(header.enumerated()), id: \.offset) { idx, cell in
                                Text(cell)
                                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                                    .foregroundStyle(AppTheme.Text.primaryColor)
                                    .textSelection(.enabled)
                                    .gridColumnAlignment(columnAlign(alignments, at: idx))
                            }
                        }
                        AppDivider()
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            GridRow {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                    Text(cell)
                                        .interfaceFont(size: AppTheme.Typography.reading)
                                        .foregroundStyle(AppTheme.Text.primaryColor)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(AppTheme.Spacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.md, style: .continuous)
                            .fill(AppTheme.Background.overlayColor.opacity(AppTheme.Opacity.muted))
                    )
                }
            }
        }
    }

    private enum Block {
        case prose(AttributedString)
        case list([ListItem])
        case quote(AttributedString)
        case code(language: String?, code: String)
        case table(header: [AttributedString], rows: [[AttributedString]], alignments: [TableAlignment])
    }

    private struct ListItem {
        let marker: String
        let text: AttributedString
    }

    enum TableAlignment { case left, center, right }

    private func columnAlign(_ alignments: [TableAlignment], at idx: Int) -> HorizontalAlignment {
        guard idx < alignments.count else { return .leading }
        switch alignments[idx] {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private static let cache: NSCache<NSString, CachedBlocks> = {
        let c = NSCache<NSString, CachedBlocks>()
        c.countLimit = 512
        return c
    }()

    private final class CachedBlocks {
        let value: [Block]
        init(_ v: [Block]) { self.value = v }
    }

    private static func cachedParse(_ text: String, scale: Double) -> [Block] {
        let diagnosticID = HangDiagnosticRecorder.shared.record(.markdown, values: [Double(text.utf8.count), scale])
        defer { HangDiagnosticRecorder.shared.record(.markdown, correlation: diagnosticID, end: true) }
        let key = "\(scale):\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let value = parse(text, scale: scale)
        cache.setObject(CachedBlocks(value), forKey: key)
        return value
    }

    private static func parse(_ text: String, scale: Double) -> [Block] {
        var out: [Block] = []
        var prose = AttributedString()
        var buffer: [String] = []
        let lines = text.components(separatedBy: "\n")
        var idx = 0

        func appendInline(_ raw: String, headingLevel: Int? = nil) {
            if !prose.characters.isEmpty { prose.append(AttributedString("\n\n")) }
            var part = parseInline(raw)
            if let lvl = headingLevel {
                part.font = .system(
                    size: headingSize(lvl) * scale,
                    weight: lvl <= 1 ? .bold : .semibold
                )
            }
            prose.append(part)
        }
        func flushBuffer() {
            if buffer.isEmpty { return }
            appendInline(buffer.joined(separator: "\n"))
            buffer.removeAll()
        }
        func emitProse() {
            flushBuffer()
            guard !prose.characters.isEmpty else { return }
            out.append(.prose(prose))
            prose = AttributedString()
        }

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                emitProse()
                let language = String(trimmed.dropFirst(3))
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        idx += 1; break
                    }
                    codeLines.append(lines[idx])
                    idx += 1
                }
                out.append(.code(
                    language: language.isEmpty ? nil : language,
                    code: codeLines.joined(separator: "\n")
                ))

            } else if listItem(trimmed) != nil {
                emitProse()
                var items: [ListItem] = []
                while idx < lines.count, let item = listItem(lines[idx].trimmingCharacters(in: .whitespaces)) {
                    var body = item.1
                    idx += 1
                    while idx < lines.count, lines[idx].hasPrefix("  "),
                          !lines[idx].trimmingCharacters(in: .whitespaces).isEmpty,
                          listItem(lines[idx].trimmingCharacters(in: .whitespaces)) == nil {
                        body += "\n" + lines[idx].trimmingCharacters(in: .whitespaces)
                        idx += 1
                    }
                    items.append(ListItem(marker: item.0, text: parseInline(body)))
                }
                out.append(.list(items))

            } else if trimmed.hasPrefix(">") {
                emitProse()
                var quotes: [String] = []
                while idx < lines.count, lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quotes.append(String(lines[idx].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    idx += 1
                }
                out.append(.quote(parseInline(quotes.joined(separator: "\n"))))

            } else if let (level, body) = parseHeading(trimmed) {
                flushBuffer()
                appendInline(body, headingLevel: level)
                idx += 1

            } else if line.contains("|"),
                      idx + 1 < lines.count,
                      let aligns = parseTableSeparator(lines[idx + 1]) {
                let header = splitTableRow(line)
                guard !header.isEmpty else {
                    buffer.append(line); idx += 1; continue
                }
                emitProse()
                idx += 2
                var rows: [[String]] = []
                while idx < lines.count, lines[idx].contains("|"),
                      !lines[idx].trimmingCharacters(in: .whitespaces).isEmpty {
                    var row = splitTableRow(lines[idx])
                    while row.count < header.count { row.append("") }
                    if row.count > header.count { row = Array(row.prefix(header.count)) }
                    rows.append(row)
                    idx += 1
                }
                var fullAligns = aligns
                while fullAligns.count < header.count { fullAligns.append(.left) }
                out.append(.table(
                    header: header.map(parseInline),
                    rows: rows.map { $0.map(parseInline) },
                    alignments: Array(fullAligns.prefix(header.count))
                ))

            } else {
                buffer.append(line)
                idx += 1
            }
        }
        emitProse()
        return out
    }

    private static func listItem(_ line: String) -> (String, String)? {
        for marker in ["- ", "* ", "+ ", "• "] where line.hasPrefix(marker) {
            return ("•", String(line.dropFirst(marker.count)))
        }
        let digits = line.prefix(while: { $0.isNumber })
        guard !digits.isEmpty else { return nil }
        let suffix = line.dropFirst(digits.count)
        guard suffix.hasPrefix(". ") || suffix.hasPrefix(") ") else { return nil }
        return (String(digits) + ".", String(suffix.dropFirst(2)))
    }

    static func parseInline(_ raw: String) -> AttributedString {
        (try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(raw)
    }

    private static func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return AppTheme.Typography.title
        case 2: return AppTheme.Typography.section
        case 3: return AppTheme.Typography.reading
        default: return AppTheme.Typography.ui
        }
    }

    /// GFM separator row: `|---|:--:|---:|` style — dashes per cell with optional colons for alignment.
    private static func parseTableSeparator(_ line: String) -> [TableAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var cells = trimmed.components(separatedBy: "|")
        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        guard !cells.isEmpty else { return nil }
        var aligns: [TableAlignment] = []
        for cell in cells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            let left = c.hasPrefix(":")
            let right = c.hasSuffix(":")
            let middle = c.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
            guard !middle.isEmpty, middle.allSatisfy({ $0 == "-" }) else { return nil }
            if left && right { aligns.append(.center) }
            else if right { aligns.append(.right) }
            else { aligns.append(.left) }
        }
        return aligns
    }

    private static func splitTableRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var cells: [String] = []
        var current = ""
        var i = trimmed.startIndex
        while i < trimmed.endIndex {
            let ch = trimmed[i]
            let next = trimmed.index(after: i)
            if ch == "\\", next < trimmed.endIndex, trimmed[next] == "|" {
                current.append("|")
                i = trimmed.index(after: next)
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i = next
            } else {
                current.append(ch)
                i = next
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if cells.last?.isEmpty == true { cells.removeLast() }
        return cells
    }

    /// ATX headings: 1–6 leading `#`s followed by a space and content.
    private static func parseHeading(_ line: String) -> (Int, String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
            if level > 6 { return nil }
        }
        guard level >= 1, level <= 6 else { return nil }
        let after = line.index(line.startIndex, offsetBy: level)
        guard after < line.endIndex, line[after] == " " else { return nil }
        let body = line[line.index(after: after)...]
            .trimmingCharacters(in: .whitespaces)
        return (level, body)
    }
}
