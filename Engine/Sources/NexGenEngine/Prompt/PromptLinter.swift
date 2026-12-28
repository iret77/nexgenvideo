import Foundation

/// Pre-call linter for built provider prompts. Port of
/// `render/prompt/linter.py`. All 13 numbered checks with the same finding
/// codes and severities. A message names the passage and what to change.
public enum PromptLinter {
    public enum Severity: String, Sendable, Equatable { case error, warn, info }

    /// Port of `linter.py::LintFinding`.
    public struct LintFinding: Sendable, Equatable {
        public let severity: Severity
        public let code: String
        public let message: String

        public init(severity: Severity, code: String, message: String) {
            self.severity = severity
            self.code = code
            self.message = message
        }
    }

    /// Port of `_LIGHT_MARKERS`.
    static let lightMarkers = [
        "light", "lit", "lighting", "sunlight", "moonlight", "lamp",
        "backlit", "rim light", "rim-light", "shadow", "silhouette",
        "golden hour", "blue hour", "neon", "fluorescent", "overcast",
        "candle", "spot", "key light", "ambient", "diffuse", "harsh",
        "soft", "hard light", "natural light", "volumetric",
        "practical light", "tungsten", "daylight", "dusk", "dawn", "twilight",
        "licht", "beleucht", "schatten", "sonnenlicht", "mondlicht",
        "mittagslicht", "gegenlicht", "kerzenlicht", "lampenlicht",
        "sonnenaufgang", "sonnenuntergang", "daemmer", "dämmer",
        "morgenlicht", "abendlicht", "goldene stunde", "blaue stunde",
        "weich", "hart", "diffus",
    ]

    /// Port of `_RESIDUAL_SLOP`.
    static let residualSlop = [
        "cinematic", "epic", "stunning", "amazing", "breathtaking",
        "masterpiece", "gorgeous", "magnificent", "spectacular",
        "incredible", "awesome", "ultra-detailed", "highly detailed",
        "award-winning",
    ]

    /// Port of `_HARD_BLOCK`.
    static let hardBlock = ["fast", "very fast", "super fast", "lightning fast"]

    /// Port of `_META_PATTERNS`.
    static let metaPatterns: [NSRegularExpression] = [
        Rx.compile(#"\bthis\s+is\s+(?:the\s+)?(?:first|start|beginning|opening)\s+frame\b"#, caseInsensitive: true),
        Rx.compile(#"\bstrict[:\s]+no\b"#, caseInsensitive: true),
        Rx.compile(#"\bit\s+is\s+not\s+(?:a\s+)?(?:static|still|comic|drawing)\b"#, caseInsensitive: true),
        Rx.compile(#"\b(?:please|try\s+to|if\s+possible)\b"#, caseInsensitive: true),
    ]

    static let numberedLabelRE = Rx.compile(#"\b\d+\.\s*[A-Z][A-Z/\-_]+[A-Z]:\s*"#)
    static let techLingoRE = Rx.compile(
        #"\b(?:\d+\s*mm|f[/.]?\d+(?:\.\d+)?|iso\s*\d+|\d+\s*fps|\d+\s*°)\b"#, caseInsensitive: true
    )
    static let negationPattern = Rx.compile(#"\b(no|not|avoid|without|kein|keine)\b"#, caseInsensitive: true)
    static let styleTagRE = Rx.compile(#"\bStyle:\s"#)
    static let imageIndexRE = Rx.compile(#"Image\s+(\d+):"#)

    /// Port of `_GRID_TRIGGERS`.
    static let gridTriggers = ["panel", "panels", "triptych", "grid", "split screen", "sheet"]

    /// Port of `_SINGLE_OUTPUT_PATTERNS`.
    static let singleOutputPatterns: [NSRegularExpression] = [
        Rx.compile(#"single\s+full[-\s]frame\s+image"#),
        Rx.compile(#"unified\s+continuous\s+picture"#),
        Rx.compile(#"edge[-\s]to[-\s]edge"#),
        Rx.compile(#"not\s+a\s+triptych"#),
        Rx.compile(#"not\s+a\s+grid"#),
        Rx.compile(#"output\s+one\s+image"#),
    ]

    /// What the builder's praise removal can leave of a text that names nothing: "a stunning" leaves "a", "very fast" leaves "very".
    private static let emptyWords: Set<String> = ["a", "an", "the", "and", "or", "very", "super"]

    /// Whether something to show is left of `subject` once the builders have cleaned it. Its length does not matter.
    private static func namesSomething(_ subject: String) -> Bool {
        SlopStripper.strip(subject).lowercased().split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .contains { !$0.isEmpty && !emptyWords.contains($0) }
    }

    /// Port of `lint_prompt`. `subject` is what the prompt was built to show; without it the whole prompt is read.
    public static func lintPrompt(
        _ providerPrompt: String,
        subject: String? = nil,
        multiRefHints: [String]? = nil,
        referencePaths: [String]? = nil
    ) -> [LintFinding] {
        var out: [LintFinding] = []
        let p = providerPrompt
        let pLow = p.lowercased()

        // 1. No subject. A short prompt is a correct one (production knowledge 3.6.0).
        if !namesSomething(subject ?? p) {
            out.append(LintFinding(
                severity: .error, code: "PROMPT_WITHOUT_SUBJECT",
                message: "The prompt names nothing to show. Praise such as \"cinematic\" and sentences with \"please\" "
                    + "are removed before the model reads it. Describe who or what is seen and what happens, "
                    + "for example \"a red kite above a beach\"."
            ))
            if p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return out }
        }

        // 2. Double Style tag.
        let styleCount = Rx.allGroup0(p, styleTagRE).count
        if styleCount > 1 {
            out.append(LintFinding(
                severity: .error, code: "DOUBLE_STYLE_TAG",
                message: "\"Style:\" appears \(styleCount) times. Keep one style line and remove the others."
            ))
        }

        // 3. Residual slop.
        for tok in residualSlop {
            let pat = Rx.compile("\\b\(Rx.escape(tok))\\b")
            if Rx.search(pLow, pat) {
                out.append(LintFinding(
                    severity: .warn, code: "RESIDUAL_SLOP",
                    message: "\"\(tok)\" makes the picture generic. Name what is seen instead, such as light, color or material."
                ))
                break
            }
        }

        // 4. Hard-block tokens.
        for tok in hardBlock {
            let pat = Rx.compile("\\b\(Rx.escape(tok))\\b")
            if Rx.search(pLow, pat) {
                out.append(LintFinding(
                    severity: .error, code: "HARD_BLOCK_TOKEN",
                    message: "\"\(tok)\" makes the motion jitter. Describe the movement instead, for example \"she sprints\"."
                ))
                break
            }
        }

        // 5. Meta-instructions survived.
        for pat in metaPatterns {
            if let m = Rx.firstMatchGroup0(p, pat) {
                out.append(LintFinding(
                    severity: .error, code: "META_INSTRUCTION_SURVIVED",
                    message: "\"\(m)\" is an instruction, not part of the picture. Remove it and describe what is seen."
                ))
                break
            }
        }

        // 6. Numbered labels.
        if let m = Rx.firstMatchGroup0(p, numberedLabelRE) {
            out.append(LintFinding(
                severity: .error, code: "NUMBERED_LABEL_SURVIVED",
                message: "\"\(m.trimmingCharacters(in: .whitespacesAndNewlines))\" can split the picture into panels. "
                    + "Remove it and keep the description after it."
            ))
        }

        // 7. Technical lingo.
        if let m = Rx.firstMatchGroup0(p, techLingoRE) {
            out.append(LintFinding(
                severity: .warn, code: "TECH_LINGO_SURVIVED",
                message: "The model does not read \"\(m)\". Describe the look instead, for example \"close view, soft background\"."
            ))
        }

        // 8. Lighting marker missing.
        if !lightMarkers.contains(where: { pLow.contains($0) }) {
            out.append(LintFinding(
                severity: .warn, code: "MISSING_LIGHTING",
                message: "The prompt does not say how the scene is lit. Add the light, for example \"soft morning light from the left\"."
            ))
        }

        // 9. Grid trigger without single-output directive.
        let gridTrigger = gridTriggers.first { t in
            Rx.search(pLow, Rx.compile("\\b\(Rx.escape(t))\\b"))
        }
        let hasSingleOutput = singleOutputPatterns.contains { Rx.search(pLow, $0) }
        if let gridTrigger, !hasSingleOutput {
            out.append(LintFinding(
                severity: .warn, code: "GRID_TRIGGER_WITHOUT_SINGLE_OUTPUT_DIRECTIVE",
                message: "\"\(gridTrigger)\" can split the picture into panels. Add \"single full-frame image\"."
            ))
        }

        // 10. Multi-ref without single-output directive.
        if let multiRefHints, multiRefHints.count >= 2, !hasSingleOutput {
            out.append(LintFinding(
                severity: .error, code: "MULTIREF_WITHOUT_SINGLE_OUTPUT_DIRECTIVE",
                message: "\(multiRefHints.count) reference images can end up side by side in one picture. "
                    + "Add \"single full-frame image\"."
            ))
        }

        // 11. Negations in the final prompt.
        let negHits = Set(Rx.allGroup0(p, negationPattern).map { $0.lowercased() }).sorted()
        if !negHits.isEmpty {
            out.append(LintFinding(
                severity: .warn, code: "PROMPT_CONTAINS_NEGATION",
                message: "Models often show what a negation names. Say what is there instead of using: "
                    + negHits.joined(separator: ", ") + "."
            ))
        }

        // 12. Ref-hint count vs. actual "Image N:" entries.
        // Python guards on `if multi_ref_hints:` (truthy = non-empty list).
        if let multiRefHints, !multiRefHints.isEmpty {
            let imageN = Set(
                Rx.allMatches(p, imageIndexRE).compactMap { m -> Int? in
                    guard let g = Rx.group(m, 1, in: p) else { return nil }
                    return Int(g)
                }
            ).sorted()
            let expected = Array(1...multiRefHints.count)
            if !imageN.isEmpty && imageN != expected {
                out.append(LintFinding(
                    severity: .warn, code: "REF_HINT_INDEX_MISMATCH",
                    message: "The prompt describes reference images \(numbers(imageN)), but the request holds \(numbers(expected)). "
                        + "Use the numbers of the request."
                ))
            }
        }

        // 13. Content-block risk (violence / real-name / brand + real-photo paths).
        for br in ContentBlockLinter.lintProviderPrompt(p) {
            out.append(LintFinding(
                severity: mapSeverity(br.severity), code: br.code,
                message: br.message
            ))
        }
        if let referencePaths {
            for br in ContentBlockLinter.lintReferencePaths(referencePaths) {
                out.append(LintFinding(
                    severity: mapSeverity(br.severity), code: br.code,
                    message: br.message
                ))
            }
        }

        return out
    }

    private static func numbers(_ values: [Int]) -> String {
        values.map(String.init).joined(separator: ", ")
    }

    private static func mapSeverity(_ s: ContentBlockLinter.Severity) -> Severity {
        switch s {
        case .error: return .error
        case .warn: return .warn
        case .info: return .info
        }
    }

    /// Port of `has_blocking`.
    public static func hasBlocking(_ findings: [LintFinding]) -> Bool {
        findings.contains { $0.severity == .error }
    }
}

extension Rx {
    static func allMatches(_ text: String, _ pattern: NSRegularExpression) -> [NSTextCheckingResult] {
        pattern.matches(in: text, range: fullRange(text))
    }
}

/// Python `repr(str)` for a single string: wraps in single quotes and escapes.
/// Used to reproduce the compliance linter's `{x!r}` message interpolations byte-for-byte.
func pythonRepr(_ s: String) -> String {
    var body = ""
    for ch in s {
        switch ch {
        case "\\": body += "\\\\"
        case "'": body += "\\'"
        case "\n": body += "\\n"
        case "\r": body += "\\r"
        case "\t": body += "\\t"
        default: body.append(ch)
        }
    }
    return "'\(body)'"
}

/// Python `repr(list[str])`: `['a', 'b']`.
func pythonListRepr(_ items: [String]) -> String {
    "[" + items.map { pythonRepr($0) }.joined(separator: ", ") + "]"
}
