import Foundation

/// Finds a planned subject in story text. Works on words, so plural, articles, case, compounds and ID spelling do not matter.
enum StoryNameMatcher {
    enum Kind: Sendable, Equatable { case character, location, object }

    /// True when every element the subject names occurs in the text.
    static func names(_ subject: String, kind: Kind, in text: String) -> Bool {
        let words = occurrences(in: text)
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

    /// Identifies a look by its name. A number or a word for another try, as in "New lighting anchor 2", names no other look.
    static func lookKey(_ name: String) -> String {
        normalized(name).split(separator: " ").map(String.init).filter { !attempts.contains($0) && Int($0) == nil }.joined(separator: " ")
    }

    /// Words that carry content, without articles, prepositions, painting or colour terms, and "one ... seen" or "visible".
    static func contentWords(_ text: String) -> [String] {
        rawWords(text).map(\.folded).filter {
            $0.count > 2 && !fillers.contains($0) && !descriptors.contains($0) && !presentations.contains($0)
        }
    }

    /// What tells one picture from another: its content words and, under one word each, the directions it names.
    static func pictureWords(_ text: String) -> [String] {
        rawWords(text).map(\.folded).flatMap { word -> [String] in
            if let direction = directions[word] { return [direction] }
            return contentWords(word).map(normalized).filter { !$0.isEmpty }
        }
    }

    /// "Back" or "above", as `pictureWords` writes it.
    static func isDirection(_ word: String) -> Bool { directions.values.contains(word) }

    /// "Sitting" or "standing": says something only next to another posture or action.
    static func isPosture(_ word: String) -> Bool { postures.contains(word) }
    static func statesPosture(_ word: String, in text: String) -> Bool {
        [seated, upright].contains { $0.contains(word) && containsAny(of: $0, in: text) }
    }
    static func statesAction(_ text: String) -> Bool { containsAny(of: postures.union(actions), in: text) }

    /// What the text says about the first of these subjects it names, with an activity right before it ("a running fox") and
    /// everything a picture's description says ahead of it; nil when it names none of them.
    static func statement(in text: String, about subjects: [String]) -> String? {
        let words = occurrences(in: text)
        let keys = subjects.map { Key(tokens: [$0], needsCapital: false) }
        guard let first = words.indices.first(where: { index in keys.contains { matches($0, words, at: index) } }) else { return nil }
        var start = first
        while start > 0, !words[start].followsLetter, isAttribute(words[start - 1].folded) { start -= 1 }
        if let described = StoryPictureSurface.descriptionStart(in: words[..<first].map(\.folded)) { start = min(start, described) }
        return words[start...].map(\.folded).joined(separator: " ")
    }

    /// Stands between an article and its noun: "small", "running". "Runs" does not.
    private static func isAttribute(_ word: String) -> Bool {
        if descriptors.contains(word) || word == "and" || word == "und" { return true }
        return statesAction(word) && ["ing", "ed", "end", "ende", "ender", "endes", "enden", "endem"].contains(where: word.hasSuffix)
    }

    static func contains(word: String, in text: String) -> Bool {
        let key = Key(tokens: [word], needsCapital: false)
        let words = occurrences(in: text)
        return words.indices.contains { matches(key, words, at: $0) }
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

    private struct Word {
        let folded: String
        let isCapitalized: Bool
        /// A single letter, such as the article "a", stands right before it.
        let followsLetter: Bool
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

    private static func isIdentifier(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.contains(where: \.isWhitespace) && trimmed.contains { "_-.".contains($0) || $0.isNumber }
    }

    // MARK: - Words

    private static func rawWords(_ text: String) -> [Word] {
        var words: [Word] = []
        var current = ""
        var followsLetter = false
        func flush() {
            defer { current = "" }
            guard let first = current.first else { return }
            let folded = fold(current)
            guard folded.count > 1 || folded.first?.isNumber == true else { followsLetter = true; return }
            words.append(.init(folded: folded, isCapitalized: first.isUppercase, followsLetter: followsLetter))
            followsLetter = false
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

    private static func occurrences(in text: String) -> [Word] { rawWords(text) }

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
    /// Words that only count tries of one image, in the singular form `normalized` gives them.
    private static let attempts: Set<String> = ["look", "image", "picture", "version", "ver", "variant", "variation", "take", "try", "attempt",
        "retry", "repeat", "option", "draft", "test", "copy", "new", "another", "second", "third", "final", "revised", "updated", "improved", "better",
        "fixed", "corrected", "alternative", "alternate", "alt", "bild", "variante", "versuch", "entwurf", "kopie", "neu", "neue", "neuer", "neues",
        "zweite", "zweiter", "zweites", "dritte", "dritter", "drittes", "besser", "korrigiert"]
    private static let directions: [String: String] = ["front": "front", "vor": "front", "vorn": "front", "vorne": "front",
        "behind": "back", "back": "back", "rear": "back", "hinter": "back", "hinten": "back", "side": "side", "profile": "side", "seite": "side",
        "above": "above", "over": "above", "uber": "above", "oben": "above", "below": "below", "under": "below", "unter": "below", "unten": "below"]
    private static let seated: Set<String> = ["sitting", "sits", "seated", "sitzt", "sitzend", "sitzende", "sitzender"]
    private static let upright: Set<String> = ["standing", "stands", "steht", "stehend", "stehende", "stehender"]
    private static let postures = seated.union(upright)
    private static let actions: Set<String> = ["lying", "lies", "kneeling", "kneels", "crouching", "crouches", "sleeping", "sleeps",
        "running", "runs", "walking", "walks", "jumping", "jumps", "leaping", "leaps", "climbing", "climbs", "flying", "flies",
        "swimming", "swims", "dancing", "dances", "riding", "rides", "liegt", "kniet", "schlaft", "rennt", "lauft", "geht", "springt",
        "klettert", "fliegt", "schwimmt", "tanzt", "reitet", "liegende", "kniende", "schlafende", "rennende", "laufende", "gehende",
        "springende", "kletternde", "fliegende", "schwimmende", "tanzende", "reitende"]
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

/// Objects that carry a picture of their own.
enum StoryPictureSurface {
    static func isCarried(by name: String) -> Bool { StoryNameMatcher.containsAny(of: surfaces, in: name) }

    /// "Blank canvas" says that the object shows no picture.
    static func isBlank(_ text: String) -> Bool {
        StoryNameMatcher.containsAny(of: blanks, in: text) && StoryNameMatcher.contentWords(text).allSatisfy {
            StoryNameMatcher.containsAny(of: blanks.union(surfaces), in: $0)
        }
    }

    static func describesPicture(_ text: String) -> Bool { StoryNameMatcher.containsAny(of: depictions, in: text) }

    /// Where the words begin to say what a picture shows: after "the painting shows" or "a painting of".
    static func descriptionStart(in words: [String]) -> Int? {
        words.indices.last { index in
            if index > 0, ["of", "with", "von", "vom", "mit"].contains(words[index]) { return isCarried(by: words[index - 1]) }
            return (words[index] == "shows" || describesPicture(words[index])) && words[..<index].contains(where: isCarried)
        }.map { $0 + 1 }
    }

    private static let surfaces: Set<String> = ["canvas", "easel", "painting", "poster", "photo", "photograph", "portrait", "mural", "billboard",
        "leinwand", "staffelei", "gemalde", "plakat", "foto", "wandbild", "werbetafel"]
    private static let blanks: Set<String> = ["blank", "empty", "bare", "none", "nothing", "unpainted", "leer", "leere", "leeren", "leerer",
        "leeres", "nichts", "unbemalt", "unbemalte"]
    private static let depictions: Set<String> = ["showing", "depicting", "depicts", "portraying", "zeigt", "darstellt", "zeigend"]
}
