import Foundation

/// Checks 14–17 of `PromptLinter`: wording a model can read in two ways, and text that is not English.
///
/// `lintPrompt` stays as it is because the panel uses it too; these checks apply to text an agent wrote.
extension PromptLinter {
    public enum WordingCheck: String, Sendable, CaseIterable {
        /// 14. "painted from behind", "paint her from behind": the model paints a picture instead of showing the view.
        case paintedView = "AMBIGUOUS_DEPICTION"
        /// 15. A sentence is not English.
        case language = "PROMPT_NOT_ENGLISH"
        /// 16. A view next to both a picture and another subject.
        case sharedView = "AMBIGUOUS_VIEW"
        /// 17. A canvas, poster, photo, screen or mirror without its content.
        case pictureContent = "UNSTATED_PICTURE"

        /// Checks for every text that reaches an image or video model.
        public static let always: [WordingCheck] = [.paintedView, .language]
    }

    public struct WordingFinding: Sendable, Equatable {
        public let check: WordingCheck
        /// The exact words of the prompt the finding is about.
        public let passage: String
        /// The view ("from behind") or the surface ("poster") in question; empty for the language check and for an
        /// order to paint that names no view.
        public let subject: String
        /// False when the words alone do not settle it: something to read, never a reason to refuse.
        public let isCertain: Bool

        public init(check: WordingCheck, passage: String, subject: String = "", isCertain: Bool = true) {
            self.check = check
            self.passage = passage
            self.subject = subject
            self.isCertain = isCertain
        }
    }

    /// One finding per requested check, in the order of `checks`: the first certain one, otherwise the first.
    public static func lintWording(_ prompt: String, checks: [WordingCheck] = WordingCheck.allCases) -> [WordingFinding] {
        checks.compactMap { check in
            let findings = switch check {
            case .paintedView: paintedViews(prompt)
            case .language: foreignSentences(prompt)
            case .sharedView: sharedViews(prompt)
            case .pictureContent: picturesWithoutContent(prompt)
            }
            return findings.first(where: \.isCertain) ?? findings.first
        }
    }

    // MARK: - Shared vocabulary

    private static let seeing = "seen|viewed|shown|visible|watched|observed|photographed|filmed|shot|framed|captured"
        + "|looking|peeking|peering|glancing|staring"
    private static let light = "lit|backlit|light|lights|lighting|sunlight|moonlight|daylight|lamplight|candlelight|backlight"
        + "|glow|glows|glowing|illuminated|illumination|shining|shines|beam|beams|rays|sun|sunbeams|shadow|shadows|flash|spotlight"
    private static let motion = #"\w+ing|walks|comes|enters|emerges|approaches|runs|steps|appears|rises|falls|blows|moves|drifts"#
        + "|slides|rolls|flies|leans|reaches|pushes|crosses|arrives"
    private static let determiner = "a|an|the|its|his|her|their|one|this|that"
    private static let surfaces = "canvas|painting|poster|photograph|photo|screen|mirror"
    private static let rearViewPart = #"(?!\s+(?:mirrors?|cameras?|windows?)\b)"#

    private static func word(_ alternatives: String) -> NSRegularExpression {
        Rx.compile(#"\b(?:\#(alternatives))\b"#, caseInsensitive: true)
    }

    private static func wordSet(_ text: String) -> Set<String> {
        Set(PythonText.split(text))
    }

    // MARK: - 14. Painted view

    /// "Paint her from behind" makes a model add a painter's picture to the scene. A view belongs to a word of
    /// seeing or showing ("seen from behind"), never to one of these.
    /// "She draws her sword" is an action, so the finite forms are not here.
    private static let depictCommand = "paint|draw|sketch|illustrate|depict|portray|render|repaint|redraw"
    private static let depictForms = depictCommand
        + "|painted|drawn|sketched|illustrated|depicted|portrayed|rendered|repainted|redrawn"
    private static let sides = "front|side|back|rear|left|right"
    private static let depictWord = #"(?:(?<!horse-)(\#(depictForms))\b(?!\s+of\b)"#
        + #"|(?:painting|drawing|sketching|illustrating|depicting|portraying|rendering)(?=\s+(?:\#(determiner)|it|him|them)\b))"#
    /// One clause without a second such word; a line break ends it unless the sentence goes on in lower case.
    private static let depictedClause = #"(?:(?!\b(?:\#(depictForms))\b)(?:[^.;:!?\n]|\n(?=[ \t]*(?-i:[a-z])))){0,140}?"#
    /// "from directly behind", "from slightly above".
    private static let viewDegree = #"(?:(?:directly|slightly|straight|right|just|diagonally|obliquely|partly|partially|almost|nearly"#
        + #"|somewhat|high|low|far|well|close|a\s+(?:little|bit))\s+){0,2}"#
    private static let namedView = #"(?:\#(sides)|three[ -]quarters?|3/4)"#
    /// "Draw a side view of the car."
    private static let namedObjectView = #"(?:an?|the)\s+(?:front|side|left|right|three[ -]quarters?|3/4)[ -]view\#(rearViewPart)"#
    private static let depictedView = [
        #"from\s+\#(viewDegree)(?:behind|above|below|beneath|underneath|overhead|afar)"#,
        #"from\s+\#(viewDegree)(?:the|its|his|her|their)\s+(?:(?:far|near|upper|lower)\s+)?(?:\#(sides))"#,
        #"from\s+an?\s+(?:distance|(?:[\w-]+\s+){0,2}angle)"#,
        #"from\s+over\s+(?:[\w'’-]+\s+){1,3}shoulders?"#,
        #"(?:side|head)-on"#,
        #"(?:in|as)\s+(?:an?\s+|the\s+)?(?:\#(namedView)[ -]view|(?:(?:\#(namedView)|full|strict|pure|half)[ -]){0,2}profile)"#,
        #"(?:an?\s+|the\s+)?(?:rear|back)[ -]view\#(rearViewPart)"#,
        namedObjectView,
        #"with\s+(?:its|his|her|their)\s+backs?\s+(?:turned\s+)?(?:to|towards?)(?:\s+(?:the\s+)?(?:camera|viewer|us))?"#,
        #"(?:facing|turned)\s+away"#,
    ].joined(separator: "|")
    private static let paintedViewRE = Rx.compile(
        #"\b\#(depictWord)(\#(depictedClause))([\s(,–—-]+)(\#(depictedView))\b"#, caseInsensitive: true
    )
    /// Things that are drawn without a pencil, as the object or the subject of the sentence.
    private static let pulled = "curtains?|blinds?|drapes|swords?|blades?|knife|knives|daggers?|guns?|pistols?|weapons?|bows?|arrows?|cards?"
        + "|breath|water"
    private static let notPulled = #"(?!draw\s+(?:[\w'’-]+\s+){0,4}(?:\#(pulled))\b)"#
    /// What follows an order to paint. "Paint buckets on a shelf" is none.
    private static let orderObject = #"(?:(?:only|just|both|all|every|each|some|several|many|these|those|our|my|your|two|three|four|five|six"#
        + #"|\d+|it|him|them|me|us|everything|everyone|\#(determiner))\b|(?-i:\p{Lu})[\w'’-]*)"#
    private static let colour = "red|white|blue|black|green|yellow|orange|purple|pink|brown|gr[ae]y|gold|silver|beige|turquoise|violet"
    /// "From behind, paint her walking home."
    private static let viewFirstRE = Rx.compile(
        #"(?:^|[.;:!?\n]\s*)(\#(depictedView))\s*[,–—-]?\s*\#(notPulled)(?:\#(depictCommand))\s+\#(orderObject)"#, caseInsensitive: true
    )
    private static let namedObjectViewRE = Rx.compile("^(?:\(namedObjectView))$", caseInsensitive: true)
    private static let articleRE = Rx.compile(#"^(?:an?|the)\s+"#, caseInsensitive: true)
    private static let shownVerbs = "seen|viewed|shown|watched|observed|photographed|filmed|framed|captured|sees?|shows?|showing"
    /// "Paint the wall." With no view the words alone do not say whether something painted belongs in the scene.
    private static let orderRE = Rx.compile(
        #"(?:^|[.;:!?]\s+|\n\s*|\b(?:and|then)\s+)(?:[-•*]\s+)?(?:(?:please|now|then|next|first|finally|also|instead|always)\s*,?\s+){0,2}"#
            + #"(?:(?:from|in|at|under)\s+[^,.;:!?\n]{1,60},\s*)?\#(notPulled)"#
            + #"((?:\#(depictCommand))\s+(?:\#(orderObject)|(?:\#(colour))\b)[^.;:!?\n]{0,140})"#,
        caseInsensitive: true
    )
    /// Only here is "paint" an order. "Two children paint a wall" shows somebody painting.
    private static let orderPlaceRE = Rx.compile(
        #"(?:\b(?:in|on|for|at)\s+(?:[\w'’-]+\s+){0,3}(?:panel|shot|frame|scene|image|picture|still|sketch|moment|take|clip|version|part)(?:\s+\w+)?\s"#
            + #"|^|[.;:!?\n(,–—“"]|\b(?:and|but|or|then|only|just|please|you|we|i|sure|remember)\b)\s*(?:[-•*]\s+)?"#
            + #"(?:(?:please|now|then|next|first|also|instead|always|just|again|and|but|this\s+time|you|we|to|can|could"#
            + #"|should|must|will|would|want|\w+ly),?\s+)*$"#,
        caseInsensitive: true
    )
    private static let orderObjectRE = Rx.compile(#"^\s+\#(orderObject)"#, caseInsensitive: true)
    /// "Start by painting the diver from below." In "She starts by painting" somebody paints.
    private static let startedOrderRE = Rx.compile(
        #"(?:^|[.;:!?\n])\s*(?:[-•*]\s+)?(?:(?:please|now|then|next|first|just|we|you)\s*,?\s+)*(?:start|begin|continue|finish)\s+(?:by|with)\s+$"#,
        caseInsensitive: true)
    /// "A shot of the mechanic from underneath the car": the place is where the camera is.
    private static let shotOfRE = Rx.compile(
        #"^\s+(?:\#(determiner))\s+(?:[\w'’-]+\s+){0,3}(?:shot|close-?up)\s+of\s+\#(orderObject)"#, caseInsensitive: true)
    /// After a comma these still speak of the same figure: "Paint the fox, small and red, from behind".
    private static let sameFigure = "alone|standing|sitting|kneeling|lying|leaning|walking|running|dancing|singing|playing|holding|wearing"
        + "|carrying|small|large|big|tall|slim|old|young|dark|pale|wet|tired|" + colour
    /// One plain clause is certain. With any of these the view can belong to something else: "Paint the wall blue while a
    /// woman enters in profile", "is painted black to frame a dancer in profile", "drawn on the wall in profile".
    private static let furtherPart = [
        #"[()–—]|,(?!\s*(?:\#(sameFigure))\b)"#,
        #"\b(?:while|when|whenever|because|until|unless|although|since|whereas|if|so|to|then|but|or)\b"#,
        #"\band\s+(?!\#(orderObject)|(?:\#(sameFigure))\b)"#,
        #"\bas\s+(?:(?:he|she|it|they|we|you)\b|(?:\#(determiner))\s+(?:[\w'’-]+\s+){1,3}(?:\#(motion))\b)"#,
        #"\b(?:is|are|was|were|be|being|been|gets?)\s+(?:\w+\s+)?(?:\#(shownVerbs)|shot)\b"#,
        #"\b(?:behind|beside|near|above|below|around|before|against|next\s+to|in\s+front\s+of)\s+(?:\#(determiner)|two|three|four|five)\b"#,
        #"\bont?o?\s+(?:(?:\#(determiner))\s+)?(?:[\w'’-]+\s+)?(?:canvas|walls?|paper|(?:black)?board|page|poster|glass|ceiling|skin|face|easel)\b"#,
    ].joined(separator: "|")
    private static let furtherPartRE = Rx.compile(furtherPart, caseInsensitive: true)
    private static let lamps = "key|softbox|lamps?|lanterns?|neon|flares?|rim|fill|shadows?"
    /// "with a warm key from behind", "with a softbox from above": the direction is the light's.
    private static let lampRE = word(lamps)
    private static let equipmentRE = word("with|under|by|through|via|haze|smoke|fog|rain|snow|wind|" + lamps)
    private static let andRE = word("and")
    private static let paintedThingRE = word("portraits?|pictures?|paintings?|murals?|frescoe?s?|drawings?|backdrops?|posters?|canvas|canvases|signs?")
    private static let shownRE = word(shownVerbs)
    /// "So that we see her": the sentence has its own viewer. "The figure shown in the reference" has none.
    private static let seesRE = word("sees?|shows?|showing")
    /// The view hangs on the seeing word right before it. "A wide shot of her" and "a visible scar" are no such words.
    private static let shownHereRE = Rx.compile(
        #"\b(?:\#(shownVerbs)|visible|shot)(?:\s+(?:\w+ly|just|half|even))*\s*$"#, caseInsensitive: true)
    /// "Draw her in a wide shot": here a shot is a noun.
    private static let shotNounRE = Rx.compile(
        #"\b(?:\#(determiner))\s+(?:(?!(?:is|are|was|were|be|being|been|gets?)\b)[\w'’-]+\s+){0,3}shot\s*$"#, caseInsensitive: true)
    private static let predicateRE = Rx.compile(#"\b(?:is|are|was|were|be|being|been)\s+(?:\w+ly\s+)?$"#, caseInsensitive: true)
    /// "is painted in red, white and blue, from behind": the comma does not end the painting.
    private static let coloursRE = Rx.compile(
        #"^\s*(?:(?:and|or|dark|light|bright|pale|deep|soft|\#(colour))\b\s*)+$"#, caseInsensitive: true)
    private static let lastPartRE = Rx.compile(#"[^,()–—]*$"#)
    private static let shownEarlierRE = Rx.compile(#"\b(?:\#(shownVerbs))\b[^.;:!?\n]*$"#, caseInsensitive: true)
    /// "a painted fox", "hand-painted": the word describes the thing, the sentence has its own verb.
    private static let attributiveRE = Rx.compile(#"(?:\b(?:\#(determiner))\s+|-)$"#, caseInsensitive: true)
    /// "glowing from above", "peeking out from behind": the view belongs to the light or the gaze.
    private static let lightOrGazeRE = Rx.compile(
        #"\b(?:looking|peeking|peering|glancing|staring|\#(light))"#
            + #"(?:\s+(?:in|out|down|up|through|over|coming|falling|streaming|pouring|directly|straight|softly)){0,2}\s*$"#,
        caseInsensitive: true
    )
    /// "in moonlight from behind": here the view may still be the subject's.
    private static let inLightRE = Rx.compile(
        #"\b(?:in|by|under)\s+(?:(?:\#(determiner))\s+)?(?:[\w-]+\s+){0,2}(?:\#(light))\s*$"#, caseInsensitive: true)
    private static let litRE = Rx.compile(#"\b(?:lit|backlit|illuminated)\s*$"#, caseInsensitive: true)
    private static let movement = "(?:walk|com|enter|emerg|approach|runn|stepp|appear|ris|fall|dripp|pour|blow|mov|drift|slid|roll|fly"
        + "|lean|reach|push|cross|arriv|jump|rush|sneak|creep|charg|driv|rid|climb|float|swing|spill|stream|splash)ing"
        + "|walks|comes|enters|emerges|approaches|runs|steps|appears|rises|falls|drips|pours|blows|moves|drifts|slides|rolls|flies"
        + "|leans|reaches|pushes|crosses|arrives"
    private static let movementRE = word(movement)
    /// "Fresh paint is dripping from above" is the material.
    private static let movementFirstRE = Rx.compile(
        #"^\s+(?:(?:is|was|keeps|still|slowly|starts)\s+)*(?:\#(movement))\b"#, caseInsensitive: true)
    /// "from behind the curtain" names a place.
    private static let placeRE = Rx.compile(
        #"^\s+(?:of|the|a|an|its|his|her|their|my|our|this|that|it|him|them|one)\b(?!\s+(?:(?:first|second|third|last|final)\s+)?(?:time|way|more|moment|shot|instant)\b)"#,
        caseInsensitive: true)
    private static let pulledObjectRE = Rx.compile(
        #"^\s+(?:(?:\#(determiner))\s+)?(?:[\w'’-]+\s+)?(?:\#(pulled))(?:\s+\w+ly)?\s*$"#, caseInsensitive: true)
    private static let pulledSubjectRE = Rx.compile(
        #"\b(?:\#(pulled)),?\s+(?:(?:is|are|was|were|being|been|half|\w+ly)\s+)*$"#, caseInsensitive: true)
    private static let sentenceStartRE = Rx.compile(#"[^.;:!?\n]*$"#)
    private static let germanDegree = #"(?:(?:schräg|direkt|genau|leicht|halb|knapp)\s+)?"#
    private static let germanView = #"(?:\#(germanDegree)von\s+\#(germanDegree)(?:hinten|vorne?|oben|unten|links|rechts|der\s+Seite)"#
        + #"|im\s+(?:halb|dreiviertel)?-?profil|in\s+(?:der\s+)?(?:rück|seiten|vorder|front)ansicht)"#
    /// "Mal" is also a filler word and "malt" tells of somebody painting, so both count only where an order starts.
    private static let germanOrder = #"(?:(?:^|[.;:!?\n]\s*|\b(?:bild|szene|panel|einstellung|shot|moment)\s+)(?:bitte\s+)?(?:malt?|zeichnet|skizziert|illustriert|rendert)"#
        + #"|\b(?:male|zeichne|skizziere|illustriere|rendere|render(?=\s+(?:de[nr]|die|das|sie|ihn|es|eine?n?)\b)))"#
    /// "Licht von hinten" is the light's direction, "im Mondlicht von hinten" the subject's.
    private static let germanLightRE = Rx.compile(
        #"\b(?:\w*(?:licht|schein|schatten)|sonne)[\s,]+(?:\w+\s+)?von\s+(?!hinten\b)"#
            + #"|\b(?<!\b(?:im|beim)\s)(?:\w*(?:licht|schein|schatten)|sonne)[\s,]+von\s+hinten\b"#,
        caseInsensitive: true)
    /// "und das Kind" goes on with the order, "und zeige sie" does not.
    private static let germanWord = #"(?!und\s+(?!de[rnm]\b|die\b|das\b|eine?n?\b|ihre?n?\b|seine?n?\b|(?-i:\p{Lu})))[\w'’-]+"#
    private static let germanDepicted = "gemalt|gezeichnet|skizziert|illustriert|gerendert"
    /// "Stelle den Koch dar, indem du ihn von hinten malst."
    private static let germanAddressed = #"\b(?:indem|dass)\s+du\s+(?:[\w'’-]+\s+){0,5}\#(germanView)\s+(?:[\w'’-]+\s+){0,4}(?:malst|zeichnest|skizzierst|illustrierst|renderst)\b"#
    /// "Seitlich" also names a place on a thing, so it counts only right before the participle of "wird".
    private static let germanSideways = #"\b(?:wird|werden|soll|sollen)\s+(?:[\w'’-]+\s+){0,3}seitlich\s+(?:\#(germanDepicted))\b"#
    private static let germanPaintedViewRE = Rx.compile(
        #"\#(germanOrder)\s+(?:\#(germanWord)[\s(]+){0,6}(?:\#(germanWord)[\s(,–—-]+)?\#(germanView)\b(?!\s+(?:sieht|sehen|gesehen|zeigt|gezeigt|zu\s+sehen|sichtbar"#
            + #"|gefilmt|aufgenommen|fotografiert|blickt|schaut|kommt|kommen|tritt|treten|läuft|laufen|fällt|fallen|scheint|weht|zieht|leuchtet|strahlt|beleuchtet|angestrahlt))"#
            + #"|\b\#(germanView)\s+(?:[\w'’-]+\s+){0,2}(?:\#(germanDepicted))\w*"#
            + #"|\#(germanAddressed)|\#(germanSideways)"#,
        caseInsensitive: true
    )
    private static let germanViewNames: [(NSRegularExpression, String)] = [
        (word(#"hinten|rückansicht"#), "from behind"), (word(#"vorne?|vorderansicht|frontansicht"#), "from the front"),
        (word("oben"), "from above"), (word("unten"), "from below"),
        (word("links"), "from the left"), (word("rechts"), "from the right"),
    ]

    private static func paintedViews(_ prompt: String) -> [WordingFinding] {
        let quotes = Rx.allMatches(prompt, quotationRE).map(\.range)
        // What somebody says or a sign reads is no order to the model.
        func isQuoted(_ range: NSRange) -> Bool { quotes.contains { NSLocationInRange(range.location, $0) } }
        let german = Rx.allMatches(prompt, germanPaintedViewRE).compactMap { match -> WordingFinding? in
            let passage = PythonText.strip(flat(Rx.group(match, 0, in: prompt) ?? ""))
            if Rx.search(passage, germanLightRE) { return nil }
            return WordingFinding(check: .paintedView, passage: passage,
                                  subject: germanViewNames.first { Rx.search(passage, $0.0) }?.1 ?? "from the side",
                                  isCertain: !isQuoted(match.range))
        }
        let viewFirst = Rx.allMatches(prompt, viewFirstRE).map { match in
            WordingFinding(check: .paintedView, passage: flat(Rx.group(match, 0, in: prompt) ?? ""),
                           subject: viewName(Rx.group(match, 1, in: prompt)), isCertain: !isQuoted(match.range(at: 1)))
        }
        let painted = Rx.allMatches(prompt, paintedViewRE).compactMap { match in
            isPaintedView(match, in: prompt).map {
                WordingFinding(check: .paintedView, passage: flat(Rx.group(match, 0, in: prompt) ?? ""),
                               subject: viewName(Rx.group(match, 4, in: prompt)), isCertain: $0 && !isQuoted(match.range))
            }
        }
        let orders = Rx.allMatches(prompt, orderRE).filter { !isQuoted($0.range(at: 1)) }.map { match in
            WordingFinding(check: .paintedView, passage: flat(Rx.group(match, 1, in: prompt) ?? ""), isCertain: false)
        }
        return german + viewFirst + painted + orders
    }

    /// True: the view certainly belongs to the painting word. False: the words do not settle it. Nil: it does not.
    private static func isPaintedView(_ match: NSTextCheckingResult, in prompt: String) -> Bool? {
        let ns = prompt as NSString
        let before = ns.substring(to: match.range.location)
        let after = ns.substring(from: match.range.location + match.range.length)
        let between = Rx.group(match, 2, in: prompt) ?? ""
        let verb = (Rx.group(match, 1, in: prompt) ?? "").lowercased()
        let lastPart = Rx.firstMatchGroup0(between, lastPartRE) ?? between
        let isAttributive = Rx.search(before, attributiveRE)
        // "Paint the fox from behind" is an order to paint. "Paint dripping from above" is the material.
        let isStarted = verb.isEmpty && Rx.search(before, startedOrderRE)
        let isOrder = (isStarted || depictCommand.split(separator: "|").contains(Substring(verb))) && !isAttributive
            && !Rx.search(between, litRE) && !(verb == "paint" && Rx.search(between, movementFirstRE))
        let isPlain = !Rx.search(between, furtherPartRE)
        let isShotNoun = isOrder && isPlain && Rx.search(between, orderObjectRE) && Rx.search(between, shotNounRE)
        if Rx.search(between, shownHereRE), !isShotNoun { return nil }
        let isSetOff = Rx.group(match, 3, in: prompt)?.contains(",") == true
        // "Paint her as seen in the reference, from behind": the view belongs to the order again.
        if Rx.search(lastPart, isOrder ? seesRE : shownRE), !(isOrder && isSetOff) { return nil }
        let view = Rx.group(match, 4, in: prompt) ?? ""
        if !isOrder, Rx.search(view, namedObjectViewRE) { return nil }
        // Only "from above" can be the light's, and only "from behind the bar" a place.
        let isDirection = view.lowercased().hasPrefix("from"), isRear = viewName(view) == "from behind"
        if isAttributive, Rx.search(before, shownEarlierRE) { return nil }
        let sentence = Rx.firstMatchGroup0(before, sentenceStartRE) ?? ""
        // "Start by drawing an arrow" leaves the verb group empty and still means "draw".
        let isDrawOrder = verb == "draw"
            || (isStarted && (Rx.group(match, 0, in: prompt) ?? "").lowercased().hasPrefix("drawing"))
        if isDrawOrder || verb.hasPrefix("dr"), Rx.search(between, pulledObjectRE) || Rx.search(sentence, pulledSubjectRE) {
            return isDrawOrder ? false : nil
        }
        if Rx.search(between, lightOrGazeRE), isDirection || !isOrder {
            // Light falls from above or the side; a view "in moonlight from behind" is most likely the subject's.
            return isRear && Rx.search(between, inLightRE) ? isOrder && isPlain && Rx.search(before, orderPlaceRE) : nil
        }
        let namesPlace = Rx.search(after, placeRE)
        if isOrder {
            guard isStarted || Rx.search(before, orderPlaceRE), verb != "paint" || Rx.search(between, orderObjectRE) else { return false }
            let isElsewhere = namesPlace && !Rx.search(between, shotOfRE)
            return isPlain && !(isDirection && (isElsewhere || Rx.search(between, isRear ? lampRE : equipmentRE)))
        }
        let moves = Rx.search(between, movementRE)
        if namesPlace, isSetOff || lastPart != between { return nil }
        if moves { return lastPart == between ? false : nil }
        // "A painted sign from below", "she is painting the fence", "a portrait, painted in profile": something painted,
        // or somebody painting, is there.
        if isAttributive || verb.isEmpty || namesPlace || Rx.search(sentence, paintedThingRE) { return false }
        if lastPart != between { return isSetOff && Rx.search(before, predicateRE) && Rx.search(lastPart, coloursRE) }
        return isPlain && !Rx.search(between, andRE)
    }

    private static let fromBehindRE = word("behind|rear|backs?|away")
    private static let ownerRE = word("its|his|her|their")

    private static func viewName(_ view: String?) -> String {
        var value = flat(view ?? "").lowercased()
        if Rx.search(value, namedObjectViewRE) { value = "in " + Rx.sub(value, articleRE, with: "") }
        return Rx.search(value, fromBehindRE) ? "from behind" : Rx.sub(value, ownerRE, with: "the")
    }

    private static func flat(_ text: String) -> String {
        PythonText.split(text).joined(separator: " ")
    }

    // MARK: - 16. A view that fits two things

    private static let adjacency = #"beside|next\s+to|in\s+front\s+of|behind|before|opposite|holding|holds|carrying|carries"#
    private static let adjacencyRE = word(adjacency)
    private static let pictureRE = word("\(surfaces)|picture|portrait|mural|drawing|sketch|illustration|print|easel")
    private static let clauseRE = Rx.compile(#"[^,.;:!?\n—–()]+"#)
    private static let viewRE = Rx.compile(
        #"\b(?:from\s+(?:behind|above|below|the\s+(?:front|side|back))|(?:in\s+)?rear[ -]view"# + rearViewPart + #")\b"#
            // "from behind the counter" names the camera's own place.
            + #"(?!\s+(?:of|the|a|an|its|his|her|their|my|our|this|that|it|him|them|one|to)\b)"#,
        caseInsensitive: true
    )
    private static let depictionRE = word("of|shows?|showing|depicts?|depicting|displays?|displaying")
    private static let wholeShotRE = word("photographed|filmed|shot|framed|captured|\(light)")
    private static let viewIntroRE = word("\(seeing)|and")
    /// "both seen from behind" gives the view to both things.
    private static let forBothRE = Rx.compile(#"\b(?:both|all)(?:\s+(?:\#(seeing)))?\s*$"#, caseInsensitive: true)
    /// Possible movement: "from behind" may then be a direction. "king" matches too, so it only leaves the case open.
    private static let motionRE = word(motion)
    /// The camera or the figure's orientation is stated, so the view is settled.
    private static let orientationRE = Rx.compile(
        #"\bcamera\s+(?:(?:is|sits|stands|placed|positioned|directly|just|set)\s+)*"#
            + #"(?:behind|above|below|beside|in\s+front\s+of|faces|facing|looks|looking)\b"#
            + #"|\bback\s+(?:turned\s+)?(?:to|toward|towards)\s+(?:the\s+)?(?:camera|viewer|us)\b"#
            + #"|\bfaces?\s+(?:is\s+|are\s+)?(?:not\s+visible|hidden|turned\s+away)\b"#,
        caseInsensitive: true
    )
    /// Places and furniture: a poster against a wall is one view, not two.
    private static let surroundings = wordSet("""
        wall window door floor ground table desk stage room hall street building house shelf corner lamp fireplace stairs
        staircase curtain counter studio attic frame background bed sofa column tree fence
        """)
    private static let wordRE = Rx.compile(#"[\w'’-]+"#)

    private static func sharedViews(_ prompt: String) -> [WordingFinding] {
        guard !Rx.search(prompt, orientationRE) else { return [] }
        var findings: [WordingFinding] = []
        var previous = ""
        for clause in Rx.allGroup0(prompt, clauseRE) {
            for view in Rx.allMatches(clause, viewRE) {
                let before = (clause as NSString).substring(to: view.range.location)
                if Rx.search(before, wholeShotRE) || Rx.search(before, forBothRE) { continue }
                // ", seen from behind" belongs to the clause before it.
                let attached = PythonText.strip(Rx.sub(before, viewIntroRE, with: "")).isEmpty
                let scene = attached ? previous : before
                guard namesPictureBesideAnotherSubject(scene) else { continue }
                let passage = attached ? previous + ", " + PythonText.strip(clause) : clause
                let rest = Rx.sub(Rx.sub(scene, adjacencyRE, with: " "), pictureRE, with: " ")
                findings.append(WordingFinding(check: .sharedView, passage: flat(passage),
                    subject: viewName(Rx.group(view, 0, in: clause)), isCertain: !Rx.search(rest, motionRE)))
            }
            previous = clause
        }
        return findings
    }

    private static func namesPictureBesideAnotherSubject(_ text: String) -> Bool {
        if Rx.search(Rx.sub(text, adjacencyRE, with: " "), depictionRE) { return false }
        let ns = text as NSString
        return Rx.allMatches(text, adjacencyRE).contains { match in
            let left = ns.substring(to: match.range.location)
            let right = ns.substring(from: match.range.location + match.range.length)
            let pictureLeft = Rx.search(left, pictureRE)
            guard pictureLeft != Rx.search(right, pictureRE) else { return false }
            let other = Rx.allGroup0((pictureLeft ? right : left).lowercased(), wordRE)
            return !other.isEmpty && surroundings.isDisjoint(with: other.suffix(2))
        }
    }

    // MARK: - 17. A picture without its content

    private static let surfaceRE = Rx.compile(
        #"(?<![\w-])(\#(determiner))\s+"#
            + #"((?:(?!(?:\#(determiner)|of|on|in|at|with|and|to|from|by|for)\b)[\w'’-]+\s+){0,3}?)"#
            + #"(\#(surfaces))\b(?!['’-])"#,
        caseInsensitive: true
    )
    private static let nextWordRE = Rx.compile(#"^\s+([\w'’-]+)"#)
    /// Words that can follow the surface itself; any other noun makes a compound ("canvas jacket", "mirror ball").
    private static let followsSurface = wordSet("""
        on in at by with and or is are was stays remains hangs hanging stands standing leans leaning lies lying sits sitting
        behind beside before above below under near next over against to from while as propped pinned taped mounted covered
        draped turned off half whose that which for between across facing faces shows showing displays displaying depicts
        depicting reads reading reflects reflecting bears bearing features featuring advertises advertising announces
        announcing of painted filled printed left right glows glowing shines flickers tilted angled resting rests directly
        """)
    private static let blank = "blank|empty|white|black|bare|dark|off|covered|draped|untouched|unpainted|plain|fogged|steamed|unlit|sleeping"
    private static let blankRE = word(blank)
    /// "a poster" and "the second poster" bring in one more poster; "the poster" is one already named.
    private static let indefinite: Set<String> = ["a", "an", "one"]
    private static let ordinalRE = word("first|second|third|other")
    private static let blankAfterRE = Rx.compile(
        #"^\s*(?:(?:is|stays|remains|still|switched|turned|powered|left|completely)\s+)*(?:\#(blank))\b"#, caseInsensitive: true
    )
    /// Screens and mirrors that are no picture: "a green screen", "a rear view mirror", "like a mirror".
    private static let otherSurfaceRE = word("green|blue|folding|privacy|paper|shoji|fire|smoke|wooden|bamboo|lattice|view|rearview|wing|side|like")
    private static let ofRE = Rx.compile(#"^\s+of\b"#, caseInsensitive: true)
    private static let withRE = Rx.compile(#"^\s+(?:is\s+)?(?:with|covered\s+(?:in|with|by))\s+([^,;:]*)"#, caseInsensitive: true)
    private static let borderRE = word("frame|border|stand|edges?|cracks?|bezel")
    private static let contentRE = word(
        "shows|showing|shown|displays|displaying|displayed|depicts|depicting|depicted|reads|reading|reflects|reflecting"
            + #"|reflected|reflection|bears|bearing|features|featuring|advertises|advertising|announces|announcing"#
            + #"|painted\s+with|filled\s+with|printed\s+with|picture\s+of|image\s+of"#
    )
    /// Something is on or in the surface, or the surface is only a place, a size or a light source.
    private static let usedAsPlaceRE = Rx.compile(
        #"\b(?:on|in|into|onto|across|through|inside|over|from|of|by|fills?|filling|covers?|covering|cross(?:es|ing)?"#
            + #"|enters?|entering|leaves|leaving|like)\s+$"#,
        caseInsensitive: true
    )
    private static let editRE = word("remove|delete|erase|replace|keep|preserve|leave|without|no|change|swap|crop|restore|same")
    private static let referenceRE = Rx.compile(#"@\w|\b(?:image|reference|photo)\s+\d"#, caseInsensitive: true)
    private static let continuationRE = Rx.compile(#"^(?:It|Its|On it|In it|The (?:picture|image|reflection))\b"#)
    /// "The mirror glass is clean and shows a pale wall": the sentence describes a part of the surface.
    private static let surfacePartRE = Rx.compile(
        #"\b(\#(surfaces))(?:['’]s)?\s+(?:glass|surface|face|pane|picture|image|reflection)\b(.*)"#, caseInsensitive: true
    )
    /// "The painted picture shows a fox": a later sentence describes a picture without naming the surface.
    private static let laterPictureRE = Rx.compile(
        #"^(?:The|Its)\s+(?:[\w'’-]+\s+){0,2}?(picture|image|artwork|reflection|painting)\b(.*)"#
    )
    /// "a photo" and "a painting" also name the style; these words make them an object in the scene.
    private static let objectAfterRE = word(
        #"hangs?|hanging|pinned|taped|leans|leaning|lies|lying|stands|propped|mounted"#
            + #"|on\s+(?:the|a|an|its|his|her)\s+(?:\w+\s+)?(?:wall|table|desk|easel|shelf)"#
    )
    private static let objectBeforeRE = Rx.compile(
        #"\b(?:holds?|holding|carr(?:y|ies|ying)|picks?\s+up|looks?\s+at|looking\s+at|stud(?:y|ies|ying)|grips?|clutch(?:es|ing)?)\s+$"#,
        caseInsensitive: true
    )

    private static func picturesWithoutContent(_ prompt: String) -> [WordingFinding] {
        let sentences = VideoPromptLintV1.sentences(prompt)
        var mentions: [(surface: String, index: Int, isOpen: Bool)] = []
        var stated = Set<String>()
        var introduced: [String: Int] = [:]
        for (index, sentence) in sentences.enumerated() {
            let ns = sentence as NSString
            for match in Rx.allMatches(sentence, surfaceRE) {
                let article = (Rx.group(match, 1, in: sentence) ?? "").lowercased()
                let modifiers = Rx.group(match, 2, in: sentence) ?? ""
                let noun = (Rx.group(match, 3, in: sentence) ?? "").lowercased()
                let surface = noun == "photograph" ? "photo" : noun
                let before = ns.substring(to: match.range.location)
                let after = ns.substring(from: match.range.location + match.range.length)
                if let next = nextWordRE.firstMatch(in: after, range: Rx.fullRange(after)),
                   let value = Rx.group(next, 1, in: after)?.lowercased(), !followsSurface.contains(value) { continue }
                if Rx.search(modifiers, otherSurfaceRE) { continue }
                let next = index + 1 < sentences.count ? sentences[index + 1] : ""
                let isShared = anotherSurfaceIsDescribed(in: after)
                if Rx.search(modifiers, blankRE)
                    || statesContent(before: before, after: after, sentence: sentence, next: next, isShared: isShared) {
                    stated.insert(surface)
                } else if ["photo", "painting"].contains(surface), !Rx.search(String(after.prefix(40)), objectAfterRE),
                          !Rx.search(before, objectBeforeRE) {
                    continue
                }
                if indefinite.contains(article) || Rx.search(modifiers, ordinalRE) { introduced[surface, default: 0] += 1 }
                mentions.append((surface, index, isShared || Rx.search(after, blankRE)))
            }
        }
        // Certain only when nothing in the prompt says what the surface shows. With several of them the
        // text does not settle which one a description belongs to.
        return mentions.compactMap { mention in
            let isStated = stated.contains(mention.surface)
            if isStated, introduced[mention.surface, default: 0] < 2 { return nil }
            let isDescribed = isDescribedElsewhere(mention.surface, at: mention.index, in: sentences)
            return WordingFinding(check: .pictureContent, passage: sentences[mention.index], subject: mention.surface,
                                  isCertain: !isStated && !mention.isOpen && !isDescribed)
        }
    }

    /// Another sentence seems to say what the surface shows. Whether it means this one is for the reader.
    private static func isDescribedElsewhere(_ surface: String, at index: Int, in sentences: [String]) -> Bool {
        func describes(_ sentence: String, _ expression: NSRegularExpression, _ accepts: (String) -> Bool) -> Bool {
            Rx.allMatches(sentence, expression).contains { match in
                accepts((Rx.group(match, 1, in: sentence) ?? "").lowercased())
                    && Rx.search(Rx.group(match, 2, in: sentence) ?? "", contentRE)
            }
        }
        return sentences.enumerated().contains { position, sentence in
            describes(sentence, surfacePartRE) { $0 == surface }
                || position > index && describes(sentence, laterPictureRE) { $0 != "painting" || surface == "canvas" }
        }
    }

    /// "A mirror hangs beside a poster showing a red moon": another surface stands before the word that describes one.
    private static func anotherSurfaceIsDescribed(in after: String) -> Bool {
        guard let content = contentRE.firstMatch(in: after, range: Rx.fullRange(after)) else { return false }
        return Rx.allMatches(after, surfaceRE).contains { match in
            guard match.range.location < content.range.location else { return false }
            let rest = (after as NSString).substring(from: match.range.location + match.range.length)
            let next = nextWordRE.firstMatch(in: rest, range: Rx.fullRange(rest)).flatMap { Rx.group($0, 1, in: rest)?.lowercased() }
            return next.map { followsSurface.contains($0) } != false && !Rx.search(Rx.group(match, 2, in: after) ?? "", otherSurfaceRE)
        }
    }

    private static func statesContent(before: String, after: String, sentence: String, next: String, isShared: Bool) -> Bool {
        if Rx.search(after, blankAfterRE) || Rx.search(after, ofRE) || !isShared && Rx.search(after, contentRE) { return true }
        if let match = withRE.firstMatch(in: after, range: Rx.fullRange(after)),
           let detail = Rx.group(match, 1, in: after), !Rx.search(detail, borderRE) { return true }
        return Rx.search(sentence, quotationRE) || Rx.search(before, usedAsPlaceRE) || Rx.search(before, editRE)
            || Rx.search(sentence, referenceRE) || Rx.search(next, continuationRE)
    }

    // MARK: - 15. Language

    /// Text in quotation marks: it is shown or spoken in its own language.
    private static let quotationRE = Rx.compile(
        #"["“„»][^"“”„«»]*["”“«]|«[^»]*»|(?<!\w)['‘‚][^'‘’\n]{1,200}['’‘](?!\w)"#
    )
    private static let nameRE = Rx.compile(
        #"\b[A-ZÀ-ÖØ-Þ][\w'’-]*(?:\s+(?:(?:de|la|le|les|los|las|del|della|di|da|do|dos|das|du|des|von|vom|zu|zum|zur|van|der"#
            + #"|den|dem|und|y|e|et|el|al|of|the)\s+){0,2}[A-ZÀ-ÖØ-Þ][\w'’-]*)*"#
    )
    private static let firstWordRE = Rx.compile(#"^\W*(\w+)"#)
    private static let tokenRE = Rx.compile(#"[^\W\d_]+(?:['’][^\W\d_]+)?"#)
    private static let germanLetterRE = Rx.compile("[äöüß]")

    /// Function words that are not English words.
    private static let germanWords = wordSet("""
        und oder aber denn mit von nach bei seit vor hinter neben zwischen gegen ohne der das dem des ein eine einer eines einem
        einen sich ihn ihr ihm ihnen auch nicht noch schon sehr nur doch ist sind waren wird werden haben kann soll muss dass
        weil wenn wie wo im ins zum zur vom beim auf aus durch unter für während ihre seine seinen seiner ihrem
        """)
    /// German words that are English words too: they never decide, they only leave a sentence open.
    private static let sharedGermanWords: Set<String> = ["die", "den", "am", "hat", "war"]
    private static let otherForeignWords: [Set<String>] = [
        wordSet("""
            le les une un est et avec dans sur sous pour qui que elle il ses ce cette sont aux du des devant derrière pendant leur
            """),
        wordSet("el los las una un y por para sobre mientras está su sus del que pero desde hacia entre bajo se"),
        wordSet("il gli che una uno nel nella sul sulla della delle dei degli mentre sono è suo sua davanti dietro"),
        wordSet("uma um não com pela pelo seu sua está enquanto sobre para nas nos dos das ao que"),
        wordSet("het een voor niet naar zijn haar aan uit bij ook maar wordt terwijl achter zich onder tussen"),
    ]
    private static let englishWords = wordSet(
        "the and with from his her its by at to for are into while behind this that their")

    /// A capitalised word in Cyrillic or Greek letters: a name, or the first word of the sentence.
    private static let otherScriptNameRE = Rx.compile(#"(?<!\p{L})(?![A-Za-zÀ-ɏ])\p{Lu}[\p{L}\p{M}]*"#)

    private static func foreignSentences(_ prompt: String) -> [WordingFinding] {
        VideoPromptLintV1.sentences(Rx.sub(prompt, quotationRE, with: " ")).compactMap { sentence in
            isForeign(sentence).map { WordingFinding(check: .language, passage: sentence, isCertain: $0) }
        }
    }

    /// True: certainly not English. False: the words do not settle it, a name for example. Nil: English.
    private static func isForeign(_ sentence: String) -> Bool? {
        func isLatin(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x250 || (0x1E00...0x1EFF).contains(scalar.value) }
        func otherLetters(_ text: String) -> [Unicode.Scalar] {
            text.unicodeScalars.filter { $0.properties.isAlphabetic && !isLatin($0) }
        }
        let latin = sentence.unicodeScalars.filter { $0.properties.isAlphabetic && isLatin($0) }.count
        let other = otherLetters(Rx.sub(sentence, otherScriptNameRE, with: " "))
        let lowercase = other.filter(\.properties.isCased).count
        // Scripts without capitals do not show what is a name, so only a long text without any Latin letter is certain.
        if lowercase >= 8 && lowercase > latin || latin == 0 && other.count - lowercase >= 20 { return true }
        if other.count > latin || latin == 0 && !otherLetters(sentence).isEmpty { return false }

        let body = Rx.sub(sentence, nameRE, with: " ").lowercased()
        var tokens = Set(Rx.allGroup0(body, tokenRE))
        if let match = firstWordRE.firstMatch(in: sentence, range: Rx.fullRange(sentence)),
           let first = Rx.group(match, 1, in: sentence) { tokens.insert(first.lowercased()) }
        let english = tokens.intersection(englishWords).count
        let german = tokens.intersection(germanWords).count
        let foreign = max(german, otherForeignWords.map { tokens.intersection($0).count }.max() ?? 0)
        if foreign >= 2, foreign > english { return english == 0 }
        let hints = german + tokens.intersection(sharedGermanWords).count + (Rx.search(body, germanLetterRE) ? 1 : 0)
        return english == 0 && hints >= 2 ? false : nil
    }
}
