import Foundation

/// Checks 14–17 of `PromptLinter`: wording a model can read in two ways, and text that is not English.
///
/// `lintPrompt` stays as it is because the panel uses it too; these checks apply to text an agent wrote.
extension PromptLinter {
    public enum WordingCheck: String, Sendable, CaseIterable {
        /// 14. "painted from behind": the painter's view or the picture's content.
        case paintedView = "AMBIGUOUS_DEPICTION"
        /// 15. The sentence is not English.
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
        /// The view ("from behind") or the surface ("poster") in question; empty for the language check.
        public let subject: String

        public init(check: WordingCheck, passage: String, subject: String = "") {
            self.check = check
            self.passage = passage
            self.subject = subject
        }
    }

    /// The first finding of each requested check, in the order of `checks`.
    public static func lintWording(_ prompt: String, checks: [WordingCheck] = WordingCheck.allCases) -> [WordingFinding] {
        checks.compactMap { check in
            switch check {
            case .paintedView: paintedView(prompt)
            case .language: foreignSentence(prompt)
            case .sharedView: sharedView(prompt)
            case .pictureContent: pictureWithoutContent(prompt)
            }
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

    private static let ownVerb = word("\(seeing)|\(light)|\(motion)")
    private static let paintedViewRE = Rx.compile(
        #"(?<![\w-])(?:painted|drawn|sketched|illustrated)"#
            + #"((?:[ \t]*\n?[ \t]*(?!from\b|rear\b)[\w'’-]+){0,2})"#
            + #"\s+(from\s+(?:behind|above|below|the\s+(?:front|side))|(?:in\s+|a\s+|the\s+)*rear[ -]view"# + rearViewPart + #")\b"#,
        caseInsensitive: true
    )

    private static func paintedView(_ prompt: String) -> WordingFinding? {
        for match in Rx.allMatches(prompt, paintedViewRE) {
            guard let passage = Rx.group(match, 0, in: prompt), !passage.contains("\n\n"),
                  !Rx.search(Rx.group(match, 1, in: prompt) ?? "", ownVerb) else { continue }
            return WordingFinding(check: .paintedView, passage: flat(passage), subject: viewName(Rx.group(match, 2, in: prompt)))
        }
        return nil
    }

    private static func viewName(_ view: String?) -> String {
        let value = flat(view ?? "").lowercased()
        return value.contains("rear") ? "from behind" : value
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
    private static let viewIntroRE = word("\(seeing)|and|all|both")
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

    private static func sharedView(_ prompt: String) -> WordingFinding? {
        guard !Rx.search(prompt, orientationRE) else { return nil }
        var previous = ""
        for clause in Rx.allGroup0(prompt, clauseRE) {
            for view in Rx.allMatches(clause, viewRE) {
                let before = (clause as NSString).substring(to: view.range.location)
                if Rx.search(before, wholeShotRE) { continue }
                // ", seen from behind" belongs to the clause before it.
                let attached = PythonText.strip(Rx.sub(before, viewIntroRE, with: "")).isEmpty
                guard namesPictureBesideAnotherSubject(attached ? previous : before) else { continue }
                let passage = attached ? previous + ", " + PythonText.strip(clause) : clause
                return WordingFinding(check: .sharedView, passage: flat(passage),
                                      subject: viewName(Rx.group(view, 0, in: clause)))
            }
            previous = clause
        }
        return nil
    }

    private static func namesPictureBesideAnotherSubject(_ text: String) -> Bool {
        if Rx.search(Rx.sub(text, adjacencyRE, with: " "), depictionRE) { return false }
        if Rx.search(Rx.sub(Rx.sub(text, adjacencyRE, with: " "), pictureRE, with: " "), motionRE) { return false }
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
        #"(?<![\w-])(?:\#(determiner))\s+"#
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
    /// "a photo" and "a painting" also name the style; these words make them an object in the scene.
    private static let objectAfterRE = word(
        #"hangs?|hanging|pinned|taped|leans|leaning|lies|lying|stands|propped|mounted"#
            + #"|on\s+(?:the|a|an|its|his|her)\s+(?:\w+\s+)?(?:wall|table|desk|easel|shelf)"#
    )
    private static let objectBeforeRE = Rx.compile(
        #"\b(?:holds?|holding|carr(?:y|ies|ying)|picks?\s+up|looks?\s+at|looking\s+at|stud(?:y|ies|ying)|grips?|clutch(?:es|ing)?)\s+$"#,
        caseInsensitive: true
    )

    private static func pictureWithoutContent(_ prompt: String) -> WordingFinding? {
        let sentences = VideoPromptLintV1.sentences(prompt)
        var unstated: [(surface: String, sentence: String)] = []
        var stated = Set<String>()
        for (index, sentence) in sentences.enumerated() {
            let ns = sentence as NSString
            for match in Rx.allMatches(sentence, surfaceRE) {
                let modifiers = Rx.group(match, 1, in: sentence) ?? ""
                let noun = (Rx.group(match, 2, in: sentence) ?? "").lowercased()
                let surface = noun == "photograph" ? "photo" : noun
                let before = ns.substring(to: match.range.location)
                let after = ns.substring(from: match.range.location + match.range.length)
                if let next = nextWordRE.firstMatch(in: after, range: Rx.fullRange(after)),
                   let value = Rx.group(next, 1, in: after)?.lowercased(), !followsSurface.contains(value) { continue }
                if Rx.search(modifiers, otherSurfaceRE) { continue }
                let next = index + 1 < sentences.count ? sentences[index + 1] : ""
                if Rx.search(modifiers, blankRE) || statesContent(before: before, after: after, sentence: sentence, next: next) {
                    stated.insert(surface)
                    continue
                }
                if ["photo", "painting"].contains(surface), !Rx.search(String(after.prefix(40)), objectAfterRE),
                   !Rx.search(before, objectBeforeRE) { continue }
                unstated.append((surface, sentence))
            }
        }
        guard let first = unstated.first(where: { !stated.contains($0.surface) }) else { return nil }
        return WordingFinding(check: .pictureContent, passage: first.sentence, subject: first.surface)
    }

    private static func statesContent(before: String, after: String, sentence: String, next: String) -> Bool {
        if Rx.search(after, blankAfterRE) || Rx.search(after, ofRE) || Rx.search(after, contentRE) { return true }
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

    /// Function words that are not English words. "die", "hat", "den", "war", "was", "in" are, so they are left out.
    private static let germanWords = wordSet("""
        und oder aber denn mit von nach bei seit vor hinter neben zwischen gegen ohne der das dem des ein eine einer eines einem
        einen sich ihn ihr ihm ihnen auch nicht noch schon sehr nur doch ist sind waren wird werden haben kann soll muss dass
        weil wenn wie wo im ins zum zur vom beim auf aus durch unter für während ihre seine seinen seiner ihrem
        """)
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

    private static func foreignSentence(_ prompt: String) -> WordingFinding? {
        VideoPromptLintV1.sentences(Rx.sub(prompt, quotationRE, with: " ")).first(where: isForeign)
            .map { WordingFinding(check: .language, passage: $0) }
    }

    private static func isForeign(_ sentence: String) -> Bool {
        let letters = sentence.unicodeScalars.filter(\.properties.isAlphabetic)
        let latin = letters.filter { $0.value < 0x250 || (0x1E00...0x1EFF).contains($0.value) }.count
        if letters.count - latin >= 3, letters.count - latin > latin { return true }

        let body = Rx.sub(sentence, nameRE, with: " ").lowercased()
        var tokens = Set(Rx.allGroup0(body, tokenRE))
        if let match = firstWordRE.firstMatch(in: sentence, range: Rx.fullRange(sentence)),
           let first = Rx.group(match, 1, in: sentence) { tokens.insert(first.lowercased()) }
        let english = tokens.intersection(englishWords).count
        var german = tokens.intersection(germanWords).count
        if german > 0, Rx.search(body, germanLetterRE) { german += 1 }
        let foreign = max(german, otherForeignWords.map { tokens.intersection($0).count }.max() ?? 0)
        return foreign >= 2 && foreign > english
    }
}
