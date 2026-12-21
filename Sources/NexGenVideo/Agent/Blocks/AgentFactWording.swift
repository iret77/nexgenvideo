import Foundation

/// Plain wording of result facts: times read m:ss, and nothing names the internals behind a measurement.
enum AgentFactWording {
    /// Kinds whose value is a name a file or person already has; label and note are always the agent's words.
    private static let nameKinds: Set<AgentResultSummary.FactKind> = [
        .track, .lyrics, .title, .file, .image, .video, .audio, .character, .location, .shot,
    ]
    /// Times below ten seconds, such as an average shot length, stay in seconds.
    private static let clockThreshold = 10.0

    /// A spaced dash joins a range only after a decimal start, so "Chorus 2 – 110.96 s" keeps its number.
    private static let secondsPattern = try! NSRegularExpression(
        pattern: #"(?<![\d.,:])(?:(\d{1,6}(?:[.,]\d+)?)([–—-]~?)|(\d{1,6}[.,]\d+)(\s+[–—-]\s+~?))?(?<![\d.,:])(\d{1,6}(?:[.,]\d+)?)(\s*)(?:Sek\.|Sekunden?\b|Sek\b|seconds?\b|secs?\b|s\b)"#)
    private static let anywherePatterns = [
        #"(?i)\bstatus\b\s*[:=]?\s*(?:(?:un)?resolved|needs[_ ]review|review[_ ]required|succeeded|not[_ ]applicable)\b"#,
        #"(?i)\bmacOS\b[^.;,]{0,20}(?:path|pfad)\b"#,
    ]
    private static let artifactPath = #"\b[\w.-]+/[\w./-]*\.(?:json|ya?ml|md)\b"#
    private static let wordingPatterns = [
        #"\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b(?!\.[a-z0-9])"#,
        #"(?i)\b(?:librosa|essentia|demucs|beat[- ]transformer|single[- ]detector|dsp)\b"#,
    ]
    /// The tempo multiplier is 0.5, 1 or 2; "4 × 8 bars at 112 BPM" is no derivation.
    private static let tempoDerivations = [
        #"(?<![A-Za-z])[×x*]\s*(?:0[.,]50?(?!\d)|½)"#,
        #"(?i)(?:\d\s*BPM|\b\d{2,3}(?:[.,]\d+)?)\s*[×x*]\s*[12](?:[.,]0+)?(?![\d.,]*\d)"#,
    ]
    private static let tempoFactPatterns = [#"=\s*\d"#, #"^\s*\(?\s*[×x*]\s*[12](?:[.,]0+)?(?![\d.,]*\d)"#]

    static func isName(_ field: String, kind: AgentResultSummary.FactKind) -> Bool {
        field == "value" && nameKinds.contains(kind)
    }

    /// "Verse 110.96 s" reads "Verse 1:51"; a range keeps both ends in the same form.
    static func clockTimes(_ text: String) -> String {
        let source = text as NSString
        func number(_ match: NSTextCheckingResult, _ group: Int) -> (text: String, value: Double)? {
            let range = match.range(at: group)
            guard range.location != NSNotFound else { return nil }
            let digits = source.substring(with: range)
            return Double(digits.replacingOccurrences(of: ",", with: ".")).map { (digits, $0) }
        }
        func rangeStart(_ match: NSTextCheckingResult) -> (text: String, value: Double)? { number(match, 1) ?? number(match, 3) }
        let matches = secondsPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).filter { match in
            if let first = number(match, 1)?.text, Int(first) != nil, let last = number(match, 5)?.text, Int(last) == nil,
               source.substring(to: match.range.location).range(of: #"\p{L}\s+$"#, options: .regularExpression) != nil {
                // "Chorus 2–110.96 s" may number the chorus, so it stays as written.
                return false
            }
            // "1980s" is a decade, "110.96s" and "12 s" are times.
            if match.range(at: 6).length > 0 { return true }
            let digits = [rangeStart(match)?.text, number(match, 5)?.text].compactMap { $0 }.joined()
            return digits.contains(".") || digits.contains(",")
        }
        guard matches.contains(where: { max(rangeStart($0)?.value ?? 0, number($0, 5)?.value ?? 0) >= clockThreshold }) else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            guard let end = number(match, 5) else { continue }
            var clock = PackSurfaceFormat.mmss(end.value)
            if let start = rangeStart(match) {
                let dash = match.range(at: match.range(at: 2).location == NSNotFound ? 4 : 2)
                clock = PackSurfaceFormat.mmss(start.value) + source.substring(with: dash) + clock
            }
            result.replaceCharacters(in: match.range, with: clock)
        }
        return result as String
    }

    /// The part of a fact text that shows an internal detail, or nil when the text is plain.
    static func internalDetail(in text: String, field: String, kind: AgentResultSummary.FactKind) -> String? {
        var patterns = anywherePatterns
        if !(field == "value" && kind == .file) { patterns.append(artifactPath) }
        if !isName(field, kind: kind) {
            patterns += wordingPatterns
            if kind == .tempo || text.range(of: "BPM", options: .caseInsensitive) != nil { patterns += tempoDerivations }
            if kind == .tempo { patterns += tempoFactPatterns }
        }
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .regularExpression) { return String(text[range]) }
        }
        return nil
    }
}
