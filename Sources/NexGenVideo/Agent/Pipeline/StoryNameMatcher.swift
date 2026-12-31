import Foundation

/// Finds a planned subject in story text. Works on words, so plural, articles, case, compounds and ID spelling do not matter.
enum StoryNameMatcher {
    enum Kind: Sendable, Equatable { case character, location, object }

    /// A text split into words once, to look up many subjects in it.
    struct Text: Sendable {
        fileprivate let words: [Word]
        init(_ text: String) { words = StoryNameMatcher.rawWords(text) }
    }

    static func names(_ subject: String, kind: Kind, in text: String) -> Bool { names(subject, kind: kind, in: Text(text)) }

    /// True when every element the subject names occurs in the text.
    static func names(_ subject: String, kind: Kind, in text: Text) -> Bool {
        let words = text.words
        let groups = keys(of: subject, kind: kind)
        guard !words.isEmpty, !groups.isEmpty else { return false }
        return groups.allSatisfy { keys in keys.contains { key in words.indices.contains { matches(key, words, at: $0) } } }
    }

    /// Two names for one element, such as an ID and its readable name. One may say more, but nothing different:
    /// "Main Street" is no "Side Street", the "Bank of England" no "Bank of America".
    static func isSame(_ left: String, _ right: String, kind: Kind) -> Bool {
        if normalized(left) == normalized(right) { return true }
        func words(_ text: String) -> [String] {
            rawWords(text).map(\.folded).filter { !articles.contains($0) && !fillers.contains($0) }
        }
        func isOne(_ one: String, _ other: String) -> Bool { !stems(one).isDisjoint(with: stems(other)) }
        func isCompound(_ one: [String], _ other: [String]) -> Bool { isOne(one.joined(), other.joined()) }
        func agree(_ one: [String], _ other: [String]) -> Bool {
            guard !one.isEmpty, !other.isEmpty else { return false }
            let (short, long) = one.count <= other.count ? (one, other) : (other, one)
            return isCompound(one, other) || short.allSatisfy { word in long.contains { isOne(word, $0) } }
        }
        func head(_ words: [String]) -> String { words.last { !descriptors.contains($0) && Int($0) == nil } ?? words[words.count - 1] }
        let one = parts(left).map(words), other = parts(right).map(words)
        guard one.count == other.count, agree(words(left), words(right)) else { return false }
        return zip(one, other).allSatisfy { pair in
            agree(pair.0, pair.1) && (kind == .character || isCompound(pair.0, pair.1) || isOne(head(pair.0), head(pair.1)))
        }
    }

    /// Identifies a subject across shots and revisions.
    static func normalized(_ subject: String) -> String {
        let words = rawWords(subject).map(\.folded).filter { !articles.contains($0) }
        return words.map { singular($0) }.joined(separator: " ")
    }

    /// Words that carry content, without articles, prepositions, painting or colour terms, and "one ... seen" or "visible".
    static func contentWords(_ text: String) -> [String] {
        rawWords(text).map(\.folded).filter {
            $0.count > 2 && !fillers.contains($0) && !descriptors.contains($0) && !presentations.contains($0)
        }
    }

    /// Words that name something, not only articles, pronouns, prepositions or properties.
    static func namesThing(_ text: String) -> Bool {
        rawWords(text).contains { !articles.contains($0.folded) && !fillers.contains($0.folded) && !descriptors.contains($0.folded) }
    }

    /// True when the subject itself, not a thing it only mentions, is one of these: a "farewell letter" is a letter, a "letter opener" is not.
    static func isOne(of vocabulary: Set<String>, _ subject: String) -> Bool {
        keys(of: subject, kind: .object).compactMap { $0.first?.tokens.first }.contains { head in vocabulary.contains { isSameWord($0, head) } }
    }

    static func containsAny(of vocabulary: Set<String>, in text: String) -> Bool {
        rawWords(text).contains { word in vocabulary.contains { !stems(word.folded).isDisjoint(with: stems($0)) } }
    }

    // MARK: - Keys

    private struct Key {
        /// One word, or the parts of a compound written apart.
        let tokens: [String]
        let needsCapital: Bool
    }

    fileprivate struct Word: Sendable {
        let folded: String
        let isCapitalized: Bool
    }

    private static func keys(of subject: String, kind: Kind) -> [[Key]] {
        var groups: [[Key]] = []
        for part in parts(subject) {
            let all = rawWords(part).filter { !articles.contains($0.folded) && Int($0.folded) == nil }
            let filtered = all.filter { !fillers.contains($0.folded) }
            let words = filtered.isEmpty ? all : filtered
            var named = words.filter { !descriptors.contains($0.folded) }
            if named.isEmpty { named = Array(words.suffix(1)) }
            guard let head = named.last else { continue }
            var keys = [Key(tokens: [head.folded], needsCapital: false)]
            if named.count > 1 { keys.append(Key(tokens: named.suffix(2).map(\.folded), needsCapital: false)) }
            switch kind {
            case .character where named.count > 1:
                // A first name alone names the person; a common noun such as "street" in "street musician" does not.
                if named[0].isCapitalized || isIdentifier(subject) { keys.append(Key(tokens: [named[0].folded], needsCapital: true)) }
            case .location:
                keys += named.dropLast().map { Key(tokens: [$0.folded], needsCapital: false) }
            default: break
            }
            groups.append(keys)
        }
        return groups
    }

    /// "Lamp and chair" names two elements; "easel with a canvas, unfinished" names the easel.
    private static func parts(_ subject: String) -> [String] {
        var text = subject.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        if isIdentifier(text) { return [text] }
        text = text.split(whereSeparator: { ",;:–—".contains($0) }).first.map(String.init) ?? text
        let cut = text.replacingOccurrences(of: "\\s(of|with|in|at|on|from|for|by|under|near|inside|showing|holding|wearing|von|vom|mit|im|am|auf|aus|bei|unter|für|an|zur|zum)\\s.*$",
            with: "", options: [.regularExpression, .caseInsensitive])
        if !cut.trimmingCharacters(in: .whitespaces).isEmpty { text = cut }
        return text.replacingOccurrences(of: "\\s(and|und|&|\\+)\\s", with: "\n", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\n").map { afterOwner(String($0)) }
    }

    /// "The painter's easel" names the easel, not the painter.
    private static func afterOwner(_ text: String) -> String {
        guard let range = text.range(of: "['’]s?\\s", options: [.regularExpression, .backwards]),
              !text[range.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty else { return text }
        return String(text[range.upperBound...])
    }

    static func isIdentifier(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.contains(where: \.isWhitespace) && trimmed.contains { "_-.".contains($0) || $0.isNumber }
    }

    // MARK: - Words

    private static func rawWords(_ text: String) -> [Word] {
        var words: [Word] = []
        var current = ""
        func flush() {
            defer { current = "" }
            guard let first = current.first else { return }
            let folded = fold(current)
            guard folded.count > 1 || first.isNumber || first.unicodeScalars.first?.properties.isIdeographic == true else { return }
            words.append(.init(folded: folded, isCapitalized: first.isUppercase))
        }
        var previous: Character?
        for character in text {
            if character.isLetter || character.isNumber {
                if let previous, previous.isLowercase && character.isUppercase || previous.isLetter && character.isNumber { flush() }
                current.append(character)
            } else { flush() }
            previous = character
        }
        flush()
        return words
    }

    private static func fold(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ß", with: "ss")
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func matches(_ key: Key, _ words: [Word], at index: Int) -> Bool {
        let word = words[index]
        guard !key.needsCapital || word.isCapitalized else { return false }
        let joined = key.tokens.joined()
        if key.tokens.count > 1 { return !stems(joined).isDisjoint(with: stems(word.folded)) }
        if isSameWord(joined, word.folded) { return true }
        guard index + 1 < words.count else { return false }
        return !stems(joined).isDisjoint(with: stems(word.folded + words[index + 1].folded))
    }

    private static func isSameWord(_ subject: String, _ word: String) -> Bool {
        let wanted = stems(subject), found = stems(word)
        if !wanted.isDisjoint(with: found) { return true }
        // A story compound ends with the subject, "wooden-easel" style: Holzstaffelei names the Staffelei.
        if wanted.contains(where: { stem in stem.count >= 4 && found.contains { $0.count >= stem.count + 3 && $0.hasSuffix(stem) } }) { return true }
        return found.contains { stem in
            stem.count >= 5 && !genericHeads.contains(stem) && wanted.contains { $0.count >= stem.count + 3 && $0.hasSuffix(stem) }
        }
    }

    private static func singular(_ word: String) -> String {
        if let irregular = irregulars[word] { return irregular }
        if word.hasSuffix("ies"), word.count > 4 { return String(word.dropLast(3)) + "y" }
        if word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"), word.count > 3 { return String(word.dropLast()) }
        return word
    }

    /// The word and its possible singular forms, English and German.
    private static func stems(_ word: String) -> Set<String> {
        var forms: Set<String> = [word]
        if let irregular = irregulars[word] { forms.insert(irregular) }
        for spelling in [word, word.count >= 6 ? withoutDigraphs(word) : word] {
            forms.insert(spelling)
            if spelling.hasSuffix("ies"), spelling.count > 4 { forms.insert(String(spelling.dropLast(3)) + "y") }
            if spelling.hasSuffix("ves"), spelling.count > 4 {
                forms.insert(String(spelling.dropLast(3)) + "f")
                forms.insert(String(spelling.dropLast(3)) + "fe")
            }
            if spelling.hasSuffix("s"), !spelling.hasSuffix("ss"), spelling.count > 3 { forms.insert(String(spelling.dropLast())) }
            if ["ses", "xes", "zes", "ches", "shes", "oes"].contains(where: spelling.hasSuffix) { forms.insert(String(spelling.dropLast(2))) }
            for ending in ["innen", "en", "n", "e", "er", "ern"]
                where spelling.hasSuffix(ending) && spelling.count - ending.count >= (ending == "en" ? 3 : 4) {
                // English agent nouns are no plurals: a painter is not paint.
                if ending == "er" || ending == "ern", englishAgents.contains(where: spelling.hasSuffix) { continue }
                forms.insert(ending == "innen" ? String(spelling.dropLast(3)) : String(spelling.dropLast(ending.count)))
            }
        }
        return forms
    }

    private static func withoutDigraphs(_ word: String) -> String {
        word.replacingOccurrences(of: "ae", with: "a").replacingOccurrences(of: "oe", with: "o").replacingOccurrences(of: "ue", with: "u")
    }

    private static let englishAgents = ["ter", "ver", "ger", "ker", "per", "cer", "ser", "mer", "her", "ner"]
    private static let irregulars = ["men": "man", "women": "woman", "children": "child", "people": "person", "feet": "foot",
        "teeth": "tooth", "mice": "mouse", "geese": "goose"]
    private static let genericHeads: Set<String> = ["place", "ground", "light", "board", "paper", "house", "piece", "point", "stand",
        "table", "frame", "sheet", "strasse", "werk", "platz", "stuck"]
    private static let articles: Set<String> = ["the", "an", "his", "her", "their", "its", "my", "our", "your", "der", "die", "das", "den",
        "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines", "sein", "seine", "ihr", "ihre", "mein", "meine", "unser", "unsere"]
    private static let fillers: Set<String> = ["and", "or", "of", "with", "in", "on", "at", "to", "from", "for", "by", "is", "are", "as",
        "it", "into", "over", "under", "near", "behind", "front", "und", "oder", "von", "vom", "mit", "im", "am", "auf", "aus", "bei",
        "zu", "zum", "zur", "fur", "uber", "unter", "vor", "hinter", "ist", "sind", "the", "der", "die", "das", "ein", "eine", "some",
        "that", "this", "which", "shows", "showing", "view", "scene", "image", "sheet", "reference"]
    /// Only for picture contents: in a name, "One" tells two things apart.
    private static let presentations: Set<String> = ["one", "single", "seen", "visible", "einzeln", "einzelne", "einzelner", "einzelnes",
        "gesehen", "sichtbar"]
    private static let descriptors: Set<String> = ["old", "young", "new", "small", "little", "big", "large", "tall", "short", "long", "main",
        "red", "blue", "green", "yellow", "black", "white", "grey", "gray", "brown", "golden", "gold", "silver", "orange", "purple", "pink",
        "dark", "bright", "pale", "warm", "cold", "wooden", "wood", "metal", "glass", "leather", "broken", "torn", "open", "closed", "empty",
        "full", "burning", "burnt", "wet", "dry", "dirty", "clean", "damaged", "worn", "lit", "unlit", "blank", "finished", "unfinished",
        "half", "painted", "vintage", "antique", "rustic", "modern", "ancient", "interior", "exterior", "area", "prop", "character",
        "location", "state", "variant", "loose", "loosely", "oil", "watercolor", "watercolour", "colourful", "colorful",
        "alt", "alte", "alter", "altes", "alten", "jung", "junge", "junger", "junges", "neu", "neue", "neuer", "neues", "klein", "kleine",
        "kleiner", "kleines", "gross", "grosse", "grosser", "grosses", "rot", "rote", "roter", "rotes", "blau", "blaue", "blauer", "blaues",
        "grun", "grune", "gelb", "gelbe", "schwarz", "schwarze", "weiss", "weisse", "grau", "graue", "braun", "braune", "golden", "goldene",
        "dunkel", "dunkle", "hell", "helle", "holzern", "holzerne", "leer", "leere", "voll", "volle", "offen", "offene", "kaputt", "kaputte",
        "zerbrochen", "zerbrochene", "brennend", "brennende", "nass", "nasse", "innen", "aussen", "fertig", "fertige", "unfertig", "unfertige"]
}

/// Objects that carry writing or a picture, and things and places that carry lettering.
enum StoryPictureSurface {
    static func isCarried(by name: String) -> Bool { StoryNameMatcher.isOne(of: surfaces, name) }

    /// Things that make no sense without readable words.
    static func isText(_ name: String) -> Bool {
        StoryNameMatcher.isOne(of: texts, name) || matches(textSigns, name)
    }

    /// Things that normally carry readable words, but can show only a picture.
    static func isLettered(_ name: String) -> Bool { isText(name) || StoryNameMatcher.isOne(of: signs, name) }

    /// Places people recognize by their signs.
    static func bearsSigns(_ location: String) -> Bool { StoryNameMatcher.containsAny(of: signedPlaces, in: location) }

    /// "Blank canvas" says that nothing is shown on the object.
    static func isBlank(_ text: String) -> Bool {
        if StoryNameMatcher.containsAny(of: blanks, in: text) {
            return StoryNameMatcher.contentWords(text).allSatisfy {
                StoryNameMatcher.containsAny(of: blanks.union(surfaces).union(writing), in: $0)
            }
        }
        // "No lettering" is blank; "a map without lettering" is a map.
        let rest = text.replacingOccurrences(of: unlettered, with: " ", options: [.regularExpression, .caseInsensitive])
        return rest != text && StoryNameMatcher.contentWords(rest).isEmpty
    }

    static func namesBlank(_ text: String) -> Bool {
        let rest = withoutDenials(text)
        return StoryNameMatcher.containsAny(of: blanks, in: rest) || matches(unlettered, rest)
    }

    /// Stronger than `namesBlank`: "the empty street" says nothing about the signs in it.
    static func saysUnlettered(_ text: String) -> Bool {
        let rest = withoutDenials(text)
        return [unlettered, unnamed, blankSign, signIsBlank].contains { matches($0, rest) }
    }

    private static let surfaces: Set<String> = ["canvas", "easel", "painting", "picture", "drawing", "poster", "photo", "photograph", "portrait",
        "mural", "billboard", "letter", "note", "sign", "signpost", "signboard", "newspaper", "headline", "placard",
        "nameplate", "plaque", "postcard", "diary", "certificate", "document", "map", "flyer", "banner", "label",
        "leinwand", "staffelei", "gemalde", "bild", "zeichnung", "plakat", "foto", "wandbild", "werbetafel", "brief", "notiz", "zettel", "schild",
        "wegweiser", "zeitung", "schlagzeile", "zeitschrift", "postkarte", "tagebuch", "urkunde", "dokument", "landkarte", "flugblatt", "etikett"]
    private static let blanks: Set<String> = ["blank", "empty", "bare", "none", "nothing", "unpainted", "leer", "leere", "leeren", "leerer",
        "leeres", "nichts", "unbemalt", "unbemalte"]
    private static let texts: Set<String> = ["newspaper", "headline", "signpost", "nameplate", "zeitung", "schlagzeile", "zeitschrift", "wegweiser"]
    private static let signs: Set<String> = ["sign", "signboard", "signage", "billboard", "placard", "plaque", "label", "werbetafel", "etikett"]
    private static let writing: Set<String> = ["without", "ohne", "any", "lettering", "writing", "text", "inscription", "schrift", "beschriftung",
        "aufschrift"]
    private static let signedPlaces: Set<String> = ["saloon", "sheriff", "bank", "shop", "store", "station", "hotel", "motel", "inn", "tavern",
        "bar", "pub", "restaurant", "diner", "cafe", "pharmacy", "bakery", "butcher", "barber", "cinema", "theater", "theatre", "museum",
        "school", "hospital", "library", "supermarket", "street", "avenue", "boulevard", "alley", "town", "village", "city", "downtown",
        "market", "mall", "airport", "harbor", "harbour", "crossroads", "intersection", "junction",
        "laden", "geschaft", "bahnhof", "haltestelle", "gasthaus", "kneipe", "apotheke", "backerei", "metzgerei", "friseur", "kino", "schule",
        "krankenhaus", "bibliothek", "supermarkt", "strasse", "gasse", "stadt", "dorf", "markt", "flughafen", "hafen", "kreuzung"]

    private static let sign = "(?:\\w*signs?|signboards?|signposts?|signage|nameplates?|plaques?|plates?|boards?|billboards?|placards?|labels?|"
        + "posters?|banners?|headlines?|newspapers?|pages?|letters?|notes?|storefronts?|fa[cç]ades?|lettering|"
        + "\\w*schild(?:er|ern|es)?|\\w*tafeln?|wegweisern?|\\w*zeitung(?:en)?|schlagzeilen?|plakate?n?|etikett(?:en)?|fassaden?)"
    private static let bare = "(?:blank|bare|empty|unmarked|unlettered|unlabell?ed|nameless|illegible|unreadable|"
        + "leere?[nrs]?|unbeschriftete?[nrs]?|namenlose?[nrs]?|unleserliche?[nrs]?)"
    private static let none = "\\b(?:no|without|ohne|kein(?:e|en|em|er)?)\\s+(?:(?:an?|any|visible|readable|legible|sichtbare?[nrs]?|lesbare?[nrs]?)\\s+)*"
    /// Only words about writing itself, because a sign can read "No posters".
    private static let unlettered = none + "(?:signs?|signage|lettering|writing|text|inscriptions?|schild(?:er|ern)?|schrift|"
        + "beschriftung(?:en)?|aufschrift(?:en)?|texte?)\\b(?!\\s+(?:of|von)\\b)"
    private static let unnamed = none + "(?:" + sign + "|names?|words|namen?)\\b(?!\\s+(?:of|von)\\b)"
    private static let blankSign = "\\b" + bare + "\\s+(?:\\w+\\s+){0,2}?" + sign + "\\b"
    private static let signIsBlank = "\\b" + sign + "\\s+(?:[^.;,!?]*?\\b(?:is|are|was|were|stays?|remains?|hangs?|left|ist|sind|war|waren|bleibt|bleiben)\\s+"
        + "(?:\\w+\\s+)?)?" + bare + "\\b"
    private static let textSigns = "(?:laden|stra(?:ß|ss)en|verkehrs|orts|wirtshaus|namens|hinweis|firmen|t(?:ü|ue)r|reklame|werbe)schild(?:er|es)?\\b"

    /// "The letter is not empty" says the opposite of blank.
    private static let deniedBlank = "\\b(?:not|never|\\w+n['’]t|nicht|nie|niemals|kein(?:e|en|em|er|es)?)\\s+"
        + "(?:(?:an?|the|quite|completely|totally|entirely|just|really|mehr|ganz|v(?:ö|oe)llig|wirklich)\\s+){0,2}"
        + "(?:blank|empty|bare|unpainted|leere?[nrs]?|unbemalte?[nrs]?)\\b"

    private static func withoutDenials(_ text: String) -> String {
        text.replacingOccurrences(of: deniedBlank, with: ",", options: [.regularExpression, .caseInsensitive])
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
