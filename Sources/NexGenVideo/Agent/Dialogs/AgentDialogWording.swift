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
    /// Above and below are places in the film too, so only wording that can mean nothing but the chat is refused.
    private static let backReferences: [String] = [
        #"(?i)\b(?:(?:described|mentioned|explained|noted)|as\s+(?:shown|listed|written))\s+(?:above|below)(?=\s*(?:[.,;:!?)]|$))"#,
        #"(?i)\bsiehe\s+(?:oben|unten)\b|\bwie\s+(?:oben|unten)\s+(?:beschrieben|genannt|erwähnt)\b|\b(?:oben|unten)\s+(?:beschrieben|genannt|erwähnt)e[mnrs]?\b|\bobige[mnrs]?\b"#,
    ]
    /// Sentences that send the user to the chat; an option such as "Use the text below" is a choice about the picture.
    private static let chatPointers: [String] = [
        #"(?i)(?<![\p{L}\p{N},]\s)\b(?:please\s+)?(?:see|read|use|check|review)\s+(?:(?:the|my)\s+(?:[\p{L}-]+\s+)?(?:message|chat|summary|reading|text|notes?|list)\s+)?(?:above|below)(?:\s+this\s+(?:card|question|form|dialog))?(?=\s*(?:[.,;:!)]|$)|\s+(?:before|first|then)\b)"#,
        #"(?i)\bmy\s+[^.!?]{1,60}\s(?:is|are)\s+in\s+(?:the|my)\s+(?:message|chat|summary)\s+(?:above|below)(?:\s+this\s+(?:card|question|form|dialog))?(?=\s*(?:[.,;:!)]|$))"#,
        #"(?i)\bfollows\s+(?:the|my)\s+summary\s+(?:above|below)(?=\s*(?:[.,;:!)]|$))"#,
        #"(?i)(?<![\p{L}\p{N},]\s)\b(?:lies|lesen\s+Sie|beachte|beachten\s+Sie)\s+(?:die|den|meine|meinen)\s+(?:Nachricht|Zusammenfassung|Text|Chat)\s+(?:oben|unten)(?=\s*(?:[.,;:!)]|$))"#,
    ]
    private static let questionMark = #"[?？](?=[\s"“”'‘’)\]]|$)"#
    /// Quoted text, such as a song title or a line of dialogue, is not the card's own question.
    private static let quotation = #"“[^”]*”|„[^“”]*[“”]|"[^"]*"|‘[^’]*’|«[^»]*»"#
    /// A second question joined to the first, e.g. "Who tells the story, and how does it end?"
    private static let joinedQuestion =
        #"(?i)[,;]\s*(?:and|or|but|und|oder|aber)\s+(?:who|what|when|where|why|how|which|whose|whom|wer|was|wann|wo|warum|wie|welche[rsmn]?|wessen|wem|wen)\b|\s(?:and|but)\s+(?:who|what|when|where|why|how|which)\s+(?:does|do|did|is|are|was|were|will|would|should|can|could|has|have|had|happens|happened)\b|\s(?:und|aber)\s+(?:wer|was|wann|wo|warum|wie|welche[rsmn]?)\s+(?:ist|sind|war|wird|soll|kann|passiert|geschieht|endet|beginnt)\b"#

    /// `shortLabels` are the ones the agent sent; a label the host shortened can lose the words that make it harmless.
    static func validate(_ dialog: AgentDialog, shortLabels: [String]) throws {
        let framing = [dialog.title, dialog.intro].compactMap { $0 }
        let questions = framing + dialog.sections.map(\.label)
        var everything = questions + [dialog.confirmLabel]
        everything += [dialog.costHint, dialog.fileIntake?.prompt].compactMap { $0 }
        let options: [String] = dialog.sections.compactMap(\.kind.options).flatMap { $0 }.map(\.label) + shortLabels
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
        let places: [String] = questions.compactMap { firstMatch(of: backReferences + chatPointers, in: ownText($0)) }
            + options.compactMap { firstMatch(of: backReferences, in: ownText($0)) }
        if let place = places.first {
            throw ToolError("show_dialog: “\(place)” points to a place, but the card and your messages can appear in different panels. State in the intro, in one sentence, what the user is asked about.")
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
