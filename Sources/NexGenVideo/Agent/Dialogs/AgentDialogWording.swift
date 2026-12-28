import Foundation

/// Refuses agent-authored card text that a filmmaker cannot answer: internal markers, phrases to type and question counts.
enum AgentDialogWording {
    private static let internalMarkers = [
        #"\bASSUMED\b"#,
        #"(?i)\bassumed\s*:"#,
        #"\bX\s+(?:leads\s+to|becomes|causes)\s+Y\b"#,
    ]
    private static let typedPhrase =
        #"(?i)\b(?:type|write|enter|reply|say)\s+["“„'‘][^"“”'‘’]{1,60}["“”'’]\s+(?:to\s+(?:get|see|have|receive)\b|for\s+(?:proposals|suggestions|options|ideas)\b)"#
    private static let questionCount =
        #"(?i)\b(?:(?:[2-9]|[1-9]\d|two|three|four|five|six|seven|eight|nine|ten)\s+(?:[\p{L}-]+\s+){0,3}(?:questions|choices|decisions|items|gaps|answers|details)|(?:1|one|a\s+single)\s+(?:[\p{L}-]+\s+){0,2}(?:question|choice|decision|(?:item|gap|answer|detail)\s+(?:is\s+)?(?:still|left|open|missing|needed|remains|remaining)))\b"#
    /// "above the door" is a place in the film; "above" on its own points at a message or panel.
    private static let noObject =
        #"(?!\s+(?:(?:and|or)\s+(?:above|below)|the|an?|this|these|those|his|her|their|its|my|your|our|each|every|it|him|them)\b)"#
    /// Where a message or card appears depends on the open panels, so the text cannot know it.
    private static let positions: [String] = [
        #"(?i)\b(?:above|below|beneath|beside|next\s+to|(?:left|right)\s+of)\s+this\s+(?:card|question|form|dialog|panel|message)\b"#,
        #"(?i)(?<!\b(?:and|or)\s)\b(?:the|my|our|this)\s+(?:[\p{L}-]+\s+)?(?:message|chat|summary|reading)\s+(?:above|below)\b"# + noObject,
        #"(?i)(?<!\b(?:be|we|you|they|to)\s)\b(?:see|as|described|shown|listed|written)\s+(?:above|below)\b"# + noObject,
        #"(?i)(?<!\b(?:we|you|they|to)\s)\b(?:see|read|check|review|in|from)\s+(?:the|my)\s+(?:text|notes?|list)\s+(?:above|below)\b"# + noObject,
        #"(?i)\b(?:über|unter|neben|oberhalb|unterhalb|links\s+von|rechts\s+von)\s+diese[rms]\s+(?:Karte|Frage|Dialogs?|Formulars?|Nachricht)\b"#,
        #"(?i)\bsiehe\s+(?:oben|unten)\b|\b(?:oben|unten)\s+(?:beschrieben|genannt|erwähnt|aufgeführt)(?:e[mnrs]?)?\b|\b(?:obig|obenstehend|untenstehend|nachstehend)e[mnrs]?\b"#,
        #"(?i)\b(?:in|aus|laut|lies|lesen\s+Sie|beachte|beachten\s+Sie)\s+(?:der|die|den|dem|meiner|meine)\s+(?:Nachricht|Zusammenfassung|Chat)\s+(?:oben|unten|darüber|darunter)\b"#,
    ]
    private static let questionMark = #"[?？](?=[\s"“”'‘’)\]]|$)"#
    /// Quoted text, such as a song title or a line of dialogue, is not the card's own question.
    private static let quotation = #"“[^”]*”|„[^“”]*[“”]|"[^"]*"|‘[^’]*’|«[^»]*»"#
    /// A second question joined to the first, e.g. "Who tells the story, and how does it end?"
    private static let joinedQuestion =
        #"(?i)[,;]\s*(?:and|or|but|und|oder|aber)\s+(?:who|what|when|where|why|how|which|whose|whom|wer|was|wann|wo|warum|wie|welche[rsmn]?|wessen|wem|wen)\b|\s(?:and|but)\s+(?:who|what|when|where|why|how|which)\s+(?:does|do|did|is|are|was|were|will|would|should|can|could|has|have|had|happens|happened)\b|\s(?:und|aber)\s+(?:wer|was|wann|wo|warum|wie|welche[rsmn]?)\s+(?:ist|sind|war|wird|soll|kann|passiert|geschieht|endet|beginnt)\b"#

    static func validate(_ dialog: AgentDialog) throws {
        let framing = [dialog.title, dialog.intro].compactMap { $0 }
        let questions = framing + dialog.sections.map(\.label)
        var everything = questions + dialog.sections.map(\.shortLabel) + [dialog.confirmLabel]
        everything += [dialog.costHint, dialog.fileIntake?.prompt].compactMap { $0 }
        let options: [String] = dialog.sections.compactMap(\.kind.options).flatMap { $0 }.flatMap { [$0.label, $0.shortLabel] }
        everything += options
        everything += dialog.projection.timelineRanges.map(\.label)

        for text in everything {
            if let marker = firstMatch(of: internalMarkers, in: text) {
                throw ToolError("show_dialog: “\(marker)” is an internal marker. Phrase an assumption as a suggestion the user can confirm or change, and ask a story question in plain words.")
            }
        }
        for text in questions where firstMatch(of: [typedPhrase], in: text) != nil {
            throw ToolError("show_dialog: the user never types a phrase to get something. Set offersProposals on the text section, or make it an option.")
        }
        for text in questions + options {
            if let place = firstMatch(of: positions, in: ownText(text)) {
                throw ToolError("show_dialog: “\(place)” points to a place, but the card and your messages can appear in different panels. State in the intro, in one sentence, what the user is asked about.")
            }
        }
        guard dialog.intro.map({ questionMarks(in: ownText($0)) == 0 }) ?? true else {
            throw ToolError("show_dialog: the intro asks a question, but only a section has an answer control. Move the question into its own section.")
        }
        for text in [dialog.title] + dialog.sections.map(\.label) where asksSeveralQuestions(text) {
            throw ToolError("show_dialog: “\(text)” asks more than one question. Give each question its own section.")
        }
        for text in framing {
            if let count = firstMatch(of: [questionCount], in: text) {
                throw ToolError("show_dialog: drop “\(count)” from the title and intro. The card shows its own questions, so a written count can be wrong.")
            }
        }
    }

    static func asksSeveralQuestions(_ text: String) -> Bool {
        let own = ownText(text)
        let marks = questionMarks(in: own)
        return marks > 1 || (marks == 1 && own.range(of: joinedQuestion, options: .regularExpression) != nil)
    }

    private static func ownText(_ text: String) -> String {
        text.replacingOccurrences(of: quotation, with: "…", options: .regularExpression)
    }

    private static func questionMarks(in text: String) -> Int {
        var count = 0
        var rest = text[...]
        while let range = rest.range(of: questionMark, options: .regularExpression) {
            count += 1
            rest = rest[range.upperBound...]
        }
        return count
    }

    private static func firstMatch(of patterns: [String], in text: String) -> String? {
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .regularExpression) { return String(text[range]) }
        }
        return nil
    }
}
