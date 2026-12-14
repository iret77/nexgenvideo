import AppKit
import SwiftUI
import Vision

// Fast Vision confuses individual glyphs in monospaced identifiers on low-resolution displays.
@MainActor
enum NativeIdentifierRecognition {
    private struct Ink {
        let width: Int
        let height: Int
        let samples: [Double]

        init(_ image: CGImage, width: Int, height: Int) throws {
            guard width > 0, height > 0,
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = bitmap.data else { throw ToolError("Cannot read the identifier pixels.") }
            bitmap.interpolationQuality = .none
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            let background = Double(bytes[0])
            self.width = width
            self.height = height
            samples = (0..<(width * height)).map { max(0, Double(bytes[$0]) - background) }
        }

        func cell(x: Int, y: Int, columns: Int, rows: Int) -> [Double] {
            var values: [Double] = []
            for row in y..<(y + rows) {
                for column in x..<(x + columns) {
                    values.append((0..<height).contains(row) && (0..<width).contains(column)
                        ? samples[row * width + column] : 0)
                }
            }
            let length = values.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
            return length > 0 ? values.map { $0 / length } : []
        }
    }

    static func read(_ image: CGImage, capture: NSRect, leading: CGFloat, scale: Double, label: String) throws
        -> (text: String, evidence: [String: Any]) {
        guard !label.isEmpty else { throw ToolError("The expected label is empty.") }
        let recognition = try NativeTextRecognition.recognize(image, correctingLanguage: true)
        let lines = recognition.observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        guard let title = lines.first?.topCandidates(1).first?.string, lines.count > 1 else {
            throw ToolError("No visible label and identifier rows.")
        }
        let pixels = try Ink(image, width: Int(capture.width), height: Int(capture.height))
        func render(_ value: String) throws -> CGImage {
            let text = Text(verbatim: value)
                .interfaceFont(size: AppTheme.Typography.metadata, design: .monospaced)
                .environment(\.interfaceScale, scale)
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .environment(\.colorScheme, .dark)
                .fixedSize()
            guard let image = ImageRenderer(content: text).cgImage else {
                throw ToolError("Cannot measure the identifier alphabet.")
            }
            return image
        }
        // The section label uses the labeled block's proportional semibold style.
        func renderLabel(_ value: String) throws -> CGImage {
            let text = Text(verbatim: value)
                .interfaceFont(size: AppTheme.Typography.metadata, weight: AppTheme.FontWeight.semibold)
                .tracking(AppTheme.Tracking.wide)
                .environment(\.interfaceScale, scale)
                .foregroundStyle(AppTheme.Text.mutedColor)
                .environment(\.colorScheme, .dark)
                .fixedSize()
            guard let image = ImageRenderer(content: text).cgImage else {
                throw ToolError("Cannot measure the label alphabet.")
            }
            return image
        }
        let ruler = try render(String(repeating: "0", count: 128))
        let step = Double(ruler.width) / 128
        let columns = Int(step.rounded())
        let rows = ruler.height
        var alphabet: [(Character, [Double])] = []
        for ascii in 33...126 {
            let character = Character(UnicodeScalar(ascii)!)
            let glyph = try render(String(character))
            let reference = try Ink(glyph, width: glyph.width, height: glyph.height)
            let vector = reference.cell(x: 0, y: 0, columns: columns, rows: rows)
            guard !vector.isEmpty else { throw ToolError("A reference glyph has no ink.") }
            alphabet.append((character, vector))
        }
        let labelRuler = try renderLabel(label)
        let labelRows = labelRuler.height
        let labelY = Int(((1 - lines[0].boundingBox.midY) * capture.height - Double(labelRows) / 2).rounded())
        var labelGlyphs: [(Character, CGImage)] = []
        for ascii in 33...126 {
            let character = Character(UnicodeScalar(ascii)!)
            labelGlyphs.append((character, try renderLabel(String(character))))
        }
        let labelCharacters = Array(label)
        var offsets: [Double] = [0]
        for index in 1...labelCharacters.count {
            offsets.append(Double(try renderLabel(String(labelCharacters[0..<index])).width))
        }
        var labelWord = ""
        var labelScores: [Double] = []
        for index in labelCharacters.indices where !labelCharacters[index].isWhitespace {
            let x = Int((leading + offsets[index]).rounded())
            let cellColumns = max(1, Int((offsets[index + 1] - offsets[index]).rounded()))
            var best: (letter: Character, score: Double) = ("?", 0)
            for (letter, glyph) in labelGlyphs {
                let reference = try Ink(glyph, width: glyph.width, height: glyph.height)
                    .cell(x: 0, y: 0, columns: cellColumns, rows: labelRows)
                guard !reference.isEmpty else { throw ToolError("A reference label glyph has no ink.") }
                for dy in -2...2 {
                    for dx in -1...1 {
                        let sample = pixels.cell(x: x + dx, y: labelY + dy, columns: cellColumns, rows: labelRows)
                        guard !sample.isEmpty else { continue }
                        var score = 0.0
                        for i in sample.indices { score += sample[i] * reference[i] }
                        if score > best.score { best = (letter, score) }
                    }
                }
            }
            labelWord.append(best.score >= 0.8 ? best.letter : "?")
            labelScores.append(best.score)
        }
        var readings: [[String: Any]] = []
        var text = [labelWord]
        for line in lines.dropFirst() {
            let bounds = line.boundingBox
            let count = Int(((bounds.maxX * capture.width - leading) / step).rounded())
            guard count > 0, count <= pixels.width / columns + 1 else { throw ToolError("Invalid identifier width.") }
            let y = Int(((1 - bounds.midY) * capture.height - Double(rows) / 2).rounded())
            var word = ""
            var scores: [Double] = []
            for index in 0..<count {
                let x = Int((leading + Double(index) * step).rounded())
                var best: (letter: Character, score: Double) = ("?", 0)
                for dy in -2...2 {
                    for dx in -1...1 {
                        let sample = pixels.cell(x: x + dx, y: y + dy, columns: columns, rows: rows)
                        guard !sample.isEmpty else { continue }
                        for (letter, glyph) in alphabet {
                            var score = 0.0
                            for i in sample.indices { score += sample[i] * glyph[i] }
                            if score > best.score { best = (letter, score) }
                        }
                    }
                }
                word.append(best.score >= 0.8 ? best.letter : "?")
                scores.append(best.score)
            }
            readings.append(["text": word, "scores": scores])
            text.append(word)
        }
        return (text.joined(separator: " "), ["label": title, "labelReading": ["text": labelWord, "scores": labelScores],
            "alphabet": "ASCII 33...126",
            "cellAdvance": step, "lines": readings, "vision": recognition.evidence])
    }
}
