import Foundation

/// Plain wording of result facts: times read m:ss, and nothing names the internals behind a measurement.
enum AgentFactWording {
    /// Names may contain anything a file or person is called, so only the unmistakable patterns apply to them.
    private static let nameKinds: Set<AgentResultSummary.FactKind> = [
        .track, .lyrics, .title, .file, .image, .video, .audio, .character, .location, .shot,
    ]
    /// Times below ten seconds, such as an average shot length, stay in seconds.
    private static let clockThreshold = 10.0

    private static let secondsPattern = try! NSRegularExpression(
        pattern: #"(?<![\d.,:])(\d+(?:[.,]\d+)?)(?:(\s*(?:–|-|—|to|bis)\s*~?)(\d+(?:[.,]\d+)?))?(\s*)(?:Sek\.|Sekunden?\b|Sek\b|seconds?\b|secs?\b|s\b)"#)
    private static let anywherePatterns = [
        #"(?i)\bstatus\b\s*[:=]?\s*(?:(?:un)?resolved|needs[_ ]review|review[_ ]required|succeeded|not[_ ]applicable)\b"#,
        #"(?i)\bmacOS\b[^.;,]{0,20}(?:path|pfad)\b"#,
    ]
    private static let factPatterns = [
        #"\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b(?!\.[a-z0-9])"#,
        #"\b[\w.-]+/[\w./-]*\.(?:json|ya?ml|md)\b"#,
        #"(?i)\b(?:librosa|essentia|demucs|beat[- ]transformer|single[- ]detector|dsp)\b"#,
    ]
    private static let tempoDerivation = #"\d\s*(?:BPM\s*)?[×x*]\s*\d|=\s*\d"#

    static func kindUsesClockTimes(_ kind: AgentResultSummary.FactKind) -> Bool { !nameKinds.contains(kind) }

    /// "Verse 110.96 s" reads "Verse 1:51"; a range keeps both ends in the same form.
    static func clockTimes(_ text: String) -> String {
        let source = text as NSString
        func number(_ match: NSTextCheckingResult, _ group: Int) -> (text: String, value: Double)? {
            let range = match.range(at: group)
            guard range.location != NSNotFound else { return nil }
            let digits = source.substring(with: range)
            return Double(digits.replacingOccurrences(of: ",", with: ".")).map { (digits, $0) }
        }
        let matches = secondsPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).filter { match in
            // "1980s" is a decade, "110.96s" and "12 s" are times.
            if match.range(at: 4).length > 0 { return true }
            let digits = [number(match, 1)?.text, number(match, 3)?.text].compactMap { $0 }.joined()
            return digits.contains(".") || digits.contains(",")
        }
        guard matches.contains(where: { max(number($0, 1)?.value ?? 0, number($0, 3)?.value ?? 0) >= clockThreshold }) else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            guard let start = number(match, 1) else { continue }
            var clock = PackSurfaceFormat.mmss(start.value)
            if let end = number(match, 3) { clock += source.substring(with: match.range(at: 2)) + PackSurfaceFormat.mmss(end.value) }
            result.replaceCharacters(in: match.range, with: clock)
        }
        return result as String
    }

    /// The part of a fact text that shows an internal detail, or nil when the text is plain.
    static func internalDetail(in text: String, kind: AgentResultSummary.FactKind) -> String? {
        var patterns = anywherePatterns
        if !nameKinds.contains(kind) { patterns += factPatterns }
        if kind == .tempo || text.range(of: "BPM", options: .caseInsensitive) != nil { patterns.append(tempoDerivation) }
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .regularExpression) { return String(text[range]) }
        }
        return nil
    }
}
