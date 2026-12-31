import Foundation

/// The words the chat and the decision history show for a recorded decision. Every reader of a record goes through here,
/// so identifiers, hashes, file names and schema words stay in the request to the agent. The user's own words are never changed.
enum DecisionText {
    private static let file = #"\.(?:png|jpe?g|webp|heic|tiff?|gif|exr|svg|mp3|wav|m4a|aac|aiff?|flac|mov|mp4|m4v|webm|srt|vtt|txt|pdf|docx?|md|json|ya?ml|glb|usdz|blend)"#

    /// What replaces an internal part of a text, in this order.
    private static let internalParts: [(pattern: String, replacement: String)] = [
        (#"(?i)([“"])[^“”"]*"# + file + #"([”"])"#, "$1" + String(localized: "attached material") + "$2"),
        (#"(?i)(?<![\w./~-])[\w./~-]*"# + file + #"(?!\w)"#, String(localized: "attached material")),
        (#"(?<!\S)(?:/[\w.~-]+){2,}/?"#, String(localized: "attached material")),
        // Hashes and UUIDs, with a label in front of them and the name they belong to.
        (#"(?i)\bsha-?256[:= ]*[0-9a-f]{12,}"#, ""),
        (#"(?i)(?<![a-z0-9])[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![a-z0-9])"#, ""),
        (#"(?i)(?<![a-z0-9])(?:[a-z0-9]+[-_.:/])*[0-9a-f]{32,}(?![a-z0-9])"#, ""),
        (#"(?<![A-Za-z0-9])(?:[A-Za-z0-9]+[-_])*(?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{12,}(?![A-Za-z0-9])"#, ""),
        // Schema words: "render-review/v1", "core.dolly_in".
        (#"(?<![A-Za-z0-9/])[a-z][a-z0-9.-]*/v[0-9]+(?![A-Za-z0-9])"#, ""),
        (#"(?<![A-Za-z0-9])(?:core|host)\.(?=[a-z])"#, ""),
        ("_", " "),
        // What the removed parts leave behind.
        (#"[(\[“"]\s*[)\]”"]"#, ""),
        (#"[ \t]{2,}"#, " "),
        (#"[ \t]+(?=[,;.](?:\s|$))"#, ""),
    ]

    static func visible(_ text: String) -> String {
        guard mayHoldInternals(text) else { return text }
        let shown = text.components(separatedBy: " · ").map(part).filter { !$0.isEmpty }.joined(separator: " · ")
        return shown.isEmpty ? String(localized: "Unnamed item") : shown
    }

    /// Whether the whole line is one file name, whatever spaces it has.
    static func isFileName(_ text: String) -> Bool {
        text.range(of: #"(?i)^[^\n:;,]*[^\s:;,]"# + file + "$", options: .regularExpression) != nil
    }

    /// The names stay out of the text; the views offer the user's own file names as help.
    static func files(_ names: [String]) -> String {
        names.count == 1 ? String(localized: "1 file") : String(localized: "\(names.count) files")
    }

    private static func part(_ text: String) -> String {
        // A part that ends with a file name is that file, whatever spaces its name has.
        if text.range(of: "(?i)" + file + "$", options: .regularExpression) != nil {
            guard let label = text.range(of: ": ", options: .backwards) else { return String(localized: "Attached material") }
            return part(String(text[..<label.lowerBound])) + ": " + String(localized: "Attached material")
        }
        return internalParts.reduce(text) {
            $0.replacingOccurrences(of: $1.pattern, with: $1.replacement, options: .regularExpression)
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Most texts are plain words; the patterns run only where one could match.
    private static func mayHoldInternals(_ text: String) -> Bool {
        var hexadecimals = 0
        var afterDot = false
        for scalar in text.unicodeScalars {
            if scalar == "_" || scalar == "/" || (afterDot && scalar.properties.isAlphabetic) { return true }
            afterDot = scalar == "."
            hexadecimals = scalar == "-" || scalar.properties.isASCIIHexDigit ? hexadecimals + 1 : 0
            if hexadecimals >= 12 { return true }
        }
        return false
    }
}

extension AgentChoiceRecord.Selection {
    /// The shot by its place in the Shot List.
    static func shot(_ number: Int?) -> Self {
        .init(label: "Shot", values: [number.map(String.init) ?? String(localized: "No longer in the Shot List")])
    }

    /// Variants by the numbers their tiles show.
    static func numbered(_ label: String, _ numbers: [Int]) -> Self {
        .init(label: label, values: numbers.sorted().map(String.init))
    }

    var visibleLabel: String { DecisionText.visible(label) }
    var visibleValues: [String] { values.map(label == "Phase" ? PhaseDisplay.label : DecisionText.visible) }

    /// The whole answer: what was picked, then what was typed.
    var shownValues: [String] {
        guard let typed = userText?.trimmingCharacters(in: .whitespacesAndNewlines), !typed.isEmpty,
              !values.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == typed }) else { return visibleValues }
        return visibleValues + [typed]
    }
}

extension AgentWorkflowRecord.Outcome {
    var label: String {
        switch self {
        case .attached: String(localized: "Attached")
        case .provided: String(localized: "Provided")
        case .skipped: String(localized: "Skipped")
        case .completed: String(localized: "Done")
        case .failed: String(localized: "Failed")
        case .needsAction: String(localized: "Needs action")
        }
    }
}
