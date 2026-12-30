import Foundation
import NexGenEngine

/// Who, where and what each Storyboard moment shows, read from the approved planning artifacts and the Bible.
enum StoryboardSketchContext {
    struct Entity: Sendable, Equatable {
        enum Kind: String, Sendable { case character, ensemble, location, prop }
        struct Sheet: Sendable, Equatable {
            let view: String
            let path: String
        }

        let kind: Kind
        let id: String
        let name: String
        let appearance: String
        let trait: String
        let attributes: [String: String]
        let sheets: [Sheet]

        var isPerson: Bool { kind == .character || kind == .ensemble }
    }

    struct Predecessor: Sendable, Equatable {
        let shotID: String
        let momentID: String
    }

    struct Moment: Sendable, Equatable {
        let shotID: String
        let momentID: String
        let sceneID: String
        let text: String
        var cast: [Entity] = []
        /// The pronoun the moment uses for a cast member, by entity id.
        var pronouns: [String: String] = [:]
        var location: Entity?
        var props: [Entity] = []
        var predecessors: [Predecessor] = []
        /// Who holds or wears what and the state of each prop, from the continuity ledger.
        var stateText = ""
        /// What keeps the moment from being compiled.
        var issues: [String] = []
        /// Differences between the moment's text and its approved continuity row, which decides.
        var notes: [String] = []
    }

    enum Gender: Sendable { case feminine, masculine }

    private static let femininePronouns = ["she", "her", "hers", "herself"]
    private static let masculinePronouns = ["he", "him", "his", "himself"]
    private static let pluralPronouns = ["they", "them", "their", "theirs", "themselves"]
    private static let feminineWords = Set(femininePronouns
        + ["woman", "girl", "female", "lady", "mother", "queen", "sister", "daughter", "actress"])
    private static let masculineWords = Set(masculinePronouns
        + ["man", "boy", "male", "gentleman", "father", "king", "brother", "son", "actor"])
    private static let articles: Set<String> = ["a", "an", "the"]

    static func entities(_ bible: Bible) -> [Entity] {
        func sheets(_ views: [String: String], _ references: [String]) -> [Entity.Sheet] {
            let named = views.keys.sorted().map { Entity.Sheet(view: $0, path: views[$0] ?? "") }
            return named + references.map { Entity.Sheet(view: "", path: $0) }
        }
        var result: [Entity] = []
        for item in bible.characters {
            result.append(Entity(kind: .character, id: item.id, name: item.name, appearance: item.visualPrompt,
                trait: item.hardRecognitionTrait, attributes: item.attributes, sheets: sheets(item.sheets, item.referenceImages)))
        }
        for item in bible.ensembles {
            let members = item.membersDescription.isEmpty ? "" : " " + item.membersDescription
            result.append(Entity(kind: .ensemble, id: item.id, name: item.name, appearance: item.visualPrompt + members,
                trait: item.hardRecognitionTrait, attributes: item.attributes, sheets: sheets(item.sheets, item.referenceImages)))
        }
        for item in bible.locations {
            result.append(Entity(kind: .location, id: item.id, name: item.name, appearance: item.visualPrompt,
                trait: item.hardRecognitionTrait, attributes: item.attributes, sheets: sheets(item.sheets, item.referenceImages)))
        }
        for item in bible.props {
            result.append(Entity(kind: .prop, id: item.id, name: item.name, appearance: item.visualPrompt,
                trait: item.hardRecognitionTrait, attributes: item.attributes, sheets: sheets(item.sheets, item.referenceImages)))
        }
        return result
    }

    /// The Bible subjects the moment shows, whose locked decisions its prompt must state: each base entity, then its shown state.
    static func ledgerSubjects(_ moment: Moment, families: ContinuityFamiliesV1) -> [LedgerDirectives.ShotRefs] {
        func references(_ id: (String) -> String) -> LedgerDirectives.ShotRefs {
            .init(id: nil, characterRefs: moment.cast.map { id($0.id) }, locationRef: moment.location.map { id($0.id) },
                propRefs: moment.props.map { id($0.id) })
        }
        return [references(families.root(of:)), references { $0 }]
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Finds Bible entities by name, id or one unambiguous short form; longer names win over the names inside them.
    struct Lexicon: Sendable {
        struct Mention: Sendable {
            let entity: Entity
            let position: Int
        }

        private struct Term: Sendable {
            let words: [String]
            let entity: Entity
        }

        private let terms: [Term]

        init(_ entities: [Entity], variantIDs: Set<String> = []) {
            let ordered = entities.filter { !variantIDs.contains($0.id) } + entities.filter { variantIDs.contains($0.id) }
            var known = Set<[String]>()
            var terms: [Term] = []
            func add(_ words: [String], _ entity: Entity) {
                guard !words.isEmpty, known.insert(words).inserted else { return }
                terms.append(Term(words: words, entity: entity))
            }
            for entity in ordered {
                add(Self.nameWords(entity.name), entity)
                add(StoryboardSketchContext.words(entity.id), entity)
            }
            var short: [String: [Entity]] = [:]
            for entity in ordered where !variantIDs.contains(entity.id) {
                for word in Self.shortForms(entity) { short[word, default: []].append(entity) }
            }
            for (word, owners) in short.sorted(by: { $0.key < $1.key }) where owners.count == 1 { add([word], owners[0]) }
            self.terms = terms.sorted { $0.words.count > $1.words.count }
        }

        func mentions(in text: String) -> [Mention] {
            let source = StoryboardSketchContext.words(text)
            var taken = Set<Int>()
            var positions: [String: Mention] = [:]
            for term in terms where term.words.count <= source.count {
                for start in 0...(source.count - term.words.count) {
                    let range = start..<(start + term.words.count)
                    guard taken.isDisjoint(with: range), Array(source[range]) == term.words else { continue }
                    taken.formUnion(range)
                    if let earlier = positions[term.entity.id], earlier.position <= start { continue }
                    positions[term.entity.id] = Mention(entity: term.entity, position: start)
                }
            }
            return positions.values.sorted { $0.position < $1.position }
        }

        private static func nameWords(_ name: String) -> [String] {
            let words = StoryboardSketchContext.words(name)
            guard words.count > 1, let first = words.first, StoryboardSketchContext.articles.contains(first) else { return words }
            return Array(words.dropFirst())
        }

        private static func shortForms(_ entity: Entity) -> Set<String> {
            let name = nameWords(entity.name)
            var forms: [String] = []
            if name.count > 1, let word = entity.isPerson ? name.first : name.last { forms.append(word) }
            if entity.isPerson {
                for key in ["role", "species", "occupation"] {
                    let value = StoryboardSketchContext.words(entity.attributes[key] ?? "")
                    if value.count == 1 { forms += value }
                }
            }
            return Set(forms.filter { $0.count > 2 })
        }
    }

    static func gender(_ entity: Entity) -> Gender? {
        let text = ([entity.name, entity.appearance, entity.trait] + Array(entity.attributes.values)).joined(separator: " ")
        let found = Set(words(text))
        let feminine = !found.isDisjoint(with: feminineWords), masculine = !found.isDisjoint(with: masculineWords)
        guard feminine != masculine else { return nil }
        return feminine ? .feminine : .masculine
    }

    private struct Slot {
        let tick: Int64
        let index: Int
        let shot: StoryboardTimingV1.PlannedShot
        let moment: StoryboardTimingV1.Moment

        var text: String { moment.intent + ". " + shot.framing.composition }
    }

    private static func slots(_ timing: StoryboardTimingV1) -> [Slot] {
        var result: [Slot] = []
        for shot in timing.shots {
            for moment in shot.moments {
                result.append(Slot(tick: shot.startTicks + moment.offsetTicks, index: result.count, shot: shot, moment: moment))
            }
        }
        return result.sorted { $0.tick == $1.tick ? $0.index < $1.index : $0.tick < $1.tick }
    }

    /// Every moment in story order as its continuity row states it: the exact entity and state, never inferred from text.
    static func moments(storyboard: StoryboardV2, timing: StoryboardTimingV1, script: ScriptV1, entities: [Entity],
                        rows: [ContinuityRowV1], variantIDs: Set<String> = [], meant: [String: [String: String]] = [:]) -> [Moment] {
        let lexicon = Lexicon(entities, variantIDs: variantIDs)
        let steps = Dictionary(storyboard.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Dictionary(entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byMoment = Dictionary(rows.map { ($0.targetID, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Moment] = []
        for slot in slots(timing) {
            let shows = byMoment[slot.moment.id]?.shows ?? []
            let shown = shows.compactMap { known[$0.shownEntityID] }
            var value = Moment(shotID: slot.shot.id, momentID: slot.moment.id,
                sceneID: steps[slot.shot.primaryStepID]?.sceneID ?? "", text: slot.text)
            value.cast = shown.filter(\.isPerson)
            value.location = shown.first { $0.kind == .location }
            value.props = shown.filter { $0.kind == .prop }
            let listed = Set(shows.flatMap { [$0.entityID, $0.shownEntityID] })
            for mention in lexicon.mentions(in: slot.moment.intent) where mention.entity.isPerson && !listed.contains(mention.entity.id) {
                value.notes.append("\(mention.entity.name) is named in the moment, but its continuity row does not show this character.")
            }
            if value.location == nil, entities.contains(where: { $0.kind == .location }) {
                value.notes.append("The continuity row names no location, so the sketch has no approved place to match.")
            }
            let text = words(slot.moment.intent)
            for (pronouns, gender) in [(femininePronouns, Gender.feminine), (masculinePronouns, Gender.masculine)]
            where text.contains(where: { pronouns.contains($0) }) {
                let fits = value.cast.filter { self.gender($0) == nil || self.gender($0) == gender }
                let position = words(slot.moment.intent).firstIndex { pronouns.contains($0) } ?? 0
                let named = lexicon.mentions(in: slot.moment.intent).filter { mention in fits.contains { $0.id == mention.entity.id } }
                let stepIDs = Set(slot.shot.stepIDs)
                let action = storyboard.steps.filter { stepIDs.contains($0.id) }.map(\.action).joined(separator: " ")
                let acting = lexicon.mentions(in: action).map(\.entity).filter { entity in fits.contains { $0.id == entity.id } }
                if let id = meant[slot.moment.id]?[pronouns[0]] {
                    if let entity = value.cast.first(where: { $0.id == id }) { value.pronouns[entity.id] = pronouns[0] }
                    else { value.issues.append("“\(pronouns[0])” is set to \(id), which this moment does not show.") }
                } else if fits.count == 1 {
                    value.pronouns[fits[0].id] = pronouns[0]
                } else if named.count == 1, let only = named.first, only.position < position {
                    value.pronouns[only.entity.id] = pronouns[0]
                } else if named.isEmpty, acting.count == 1 {
                    value.pronouns[acting[0].id] = pronouns[0]
                } else if fits.isEmpty {
                    value.notes.append("“\(pronouns[0])” matches no character of the moment's continuity row.")
                } else {
                    value.issues.append("“\(pronouns[0])” could be " + fits.map(\.name).joined(separator: " or ") + ".")
                }
            }
            value.predecessors = predecessors(of: value, in: result, variantIDs: variantIDs)
            result.append(value)
        }
        return result
    }

    /// Every moment in story order, read from its text for a Storyboard without continuity rows. `planned` holds the approved shot plan's reference subjects by shot id.
    static func moments(storyboard: StoryboardV2, timing: StoryboardTimingV1, script: ScriptV1, entities: [Entity],
                        variantIDs: Set<String> = [], planned: [String: [String]] = [:],
                        meant: [String: [String: String]] = [:]) -> [Moment] {
        let lexicon = Lexicon(entities, variantIDs: variantIDs)
        let steps = Dictionary(storyboard.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let scenes = Dictionary(script.scenes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let locations = entities.filter { $0.kind == .location }
        var result: [Moment] = []
        for item in slots(timing) {
            let shotSteps = item.shot.stepIDs.compactMap { steps[$0] }
            let sceneID = shotSteps.first?.sceneID ?? ""
            let scene = scenes[sceneID]
            let eventIDs = Set(shotSteps.flatMap(\.eventIDs))
            let events = (scene?.events ?? []).filter { eventIDs.contains($0.id) }
            let plannedText = (planned[item.shot.id] ?? []).joined(separator: ". ")
            let stepText = shotSteps.map(\.action).joined(separator: " ")
            let eventText = events.map(\.action).joined(separator: " ")
            let sources: [[Entity]] = [plannedText, stepText, eventText].map { lexicon.mentions(in: $0).map(\.entity) }
            var value = Moment(shotID: item.shot.id, momentID: item.moment.id, sceneID: sceneID, text: item.text)
            let own = lexicon.mentions(in: value.text)
            let earlier = result.filter { $0.sceneID == sceneID }
            resolveCast(&value, own: own, sources: sources, earlier: earlier, meant: meant[item.moment.id] ?? [:],
                people: entities.filter(\.isPerson))
            let sceneText = scene.map { $0.title + ". " + $0.adaptation } ?? ""
            value.location = location(own: own.map(\.entity), sources: sources,
                scene: lexicon.mentions(in: sceneText).map(\.entity), earlier: earlier, known: locations)
            if value.location == nil, !locations.isEmpty {
                value.issues.append("No Bible location is named for this moment. Name one of: "
                    + locations.map(\.name).joined(separator: ", ") + ".")
            }
            value.props = unique(own.map(\.entity).filter { $0.kind == .prop } + sources[0].filter { $0.kind == .prop })
            value.predecessors = predecessors(of: value, in: result, variantIDs: variantIDs)
            result.append(value)
        }
        return result
    }

    private static func resolveCast(_ value: inout Moment, own: [Lexicon.Mention], sources: [[Entity]], earlier: [Moment],
                                    meant: [String: String], people: [Entity]) {
        let named = own.filter { $0.entity.isPerson }
        var cast = named.map(\.entity)
        let earlierCast = earlier.last(where: { !$0.cast.isEmpty })?.cast ?? []
        let pools: [[Entity]] = sources.map { $0.filter(\.isPerson) } + [earlierCast]
        let text = words(value.text)
        var usesPronoun = false
        for (pronouns, gender) in [(femininePronouns, Gender.feminine), (masculinePronouns, Gender.masculine)] {
            guard let position = text.firstIndex(where: { pronouns.contains($0) }) else { continue }
            usesPronoun = true
            if let id = meant[pronouns[0]] {
                if let entity = people.first(where: { $0.id == id }) {
                    cast.append(entity)
                    value.pronouns[id] = pronouns[0]
                } else { value.issues.append("“\(pronouns[0])” is set to \(id), which is no Bible character.") }
                continue
            }
            let fits: (Entity) -> Bool = { self.gender($0) == nil || self.gender($0) == gender }
            let before = named.filter { $0.position < position && fits($0.entity) }
            if before.count > 1 {
                value.issues.append("“\(pronouns[0])” could be " + before.map(\.entity.name).joined(separator: " or ") + ".")
                continue
            }
            if let antecedent = before.first {
                value.pronouns[antecedent.entity.id] = pronouns[0]
                continue
            }
            let taken = Set(cast.map(\.id))
            let candidates = pools.map { unique($0.filter { fits($0) && !taken.contains($0.id) }) }.first { !$0.isEmpty } ?? []
            if candidates.count == 1 {
                cast.append(candidates[0])
                value.pronouns[candidates[0].id] = pronouns[0]
            } else if candidates.count > 1 {
                value.issues.append("“\(pronouns[0])” could be " + candidates.map(\.name).joined(separator: " or ")
                    + ".")
            } else if let later = named.first(where: { fits($0.entity) }) {
                value.pronouns[later.entity.id] = pronouns[0]
            } else {
                value.issues.append("“\(pronouns[0])” names no Bible character.")
            }
        }
        if text.contains(where: { pluralPronouns.contains($0) }) {
            usesPronoun = true
            if cast.isEmpty {
                let group = pools.first { !$0.isEmpty } ?? []
                if group.isEmpty {
                    value.issues.append("“they” names no Bible character.")
                }
                for entity in group { value.pronouns[entity.id] = pluralPronouns[0] }
                cast = group
            }
        }
        if cast.isEmpty, !usesPronoun { cast = pools[0] }
        value.cast = unique(cast)
    }

    private static func location(own: [Entity], sources: [[Entity]], scene: [Entity], earlier: [Moment],
                                 known: [Entity]) -> Entity? {
        if let named = own.first(where: { $0.kind == .location }) { return named }
        for source in sources + [scene] {
            let named = unique(source.filter { $0.kind == .location })
            if named.count == 1 { return named[0] }
        }
        if let previous = earlier.last(where: { $0.location != nil })?.location { return previous }
        return known.count == 1 ? known[0] : nil
    }

    /// The nearest earlier moment of the same setup, then the last appearance of every prop and derived state shown here.
    private static func predecessors(of value: Moment, in earlier: [Moment], variantIDs: Set<String>) -> [Predecessor] {
        let shown = Set((value.cast + value.props).map(\.id))
        var found: [Moment] = []
        if let setup = earlier.last(where: { other in
            guard other.sceneID == value.sceneID else { return false }
            return other.shotID == value.shotID || other.location?.id == value.location?.id
                || !shown.isDisjoint(with: (other.cast + other.props).map(\.id))
        }) { found.append(setup) }
        let carried = value.props.map(\.id) + value.cast.map(\.id).filter { variantIDs.contains($0) }
        for id in carried {
            if let last = earlier.last(where: { ($0.cast + $0.props).contains { $0.id == id } }) { found.append(last) }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.momentID).inserted }
            .map { Predecessor(shotID: $0.shotID, momentID: $0.momentID) }
    }

    private static func unique(_ values: [Entity]) -> [Entity] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Prompt text

    enum Detail: Int, CaseIterable, Sendable {
        /// `names` leaves the look of cast, place and props to the attached images.
        case full, compact, minimal, names

        var limit: Int? {
            switch self {
            case .full: nil
            case .compact: 160
            case .minimal: 60
            case .names: 0
            }
        }
    }

    static let continuityLabel = "Continuity: "

    /// The setting block of the compiled prompt: place and era, everyone in frame with their appearance, props, framing.
    static func setting(_ moment: Moment, framing: StoryboardTimingV1.FramingIntent, look: String = "",
                        hasReferences: Bool = false, detail: Detail = .full) -> String {
        var parts: [String] = []
        if let location = moment.location { parts.append("Location: " + description(location, detail: detail)) }
        for entity in moment.cast {
            let pronoun = moment.pronouns[entity.id].map { " (“\($0)”)" } ?? ""
            parts.append("In frame: " + description(entity, pronoun: pronoun, detail: detail))
        }
        for prop in moment.props where detail != .names { parts.append("Prop: " + description(prop, detail: detail)) }
        if !moment.stateText.isEmpty { parts.append(continuityLabel + shortened(moment.stateText, detail: .full)) }
        if !look.isEmpty, detail != .names { parts.append("Project look: " + shortened(look, detail: detail)) }
        if hasReferences, detail != .names {
            parts.append("Match each reference image; keep the props, positions and light of a previous sketch. Output one single full-frame image")
        }
        parts.append("Framing: " + [framing.scale, framing.composition, framing.cameraView].joined(separator: "; "))
        return parts.map(sentence).joined(separator: " ")
    }

    private static func description(_ entity: Entity, pronoun: String = "", detail: Detail) -> String {
        if detail == .names { return entity.name + pronoun }
        func shown(_ text: String) -> String { shortened(clauses(text).shown.joined(separator: ", "), detail: detail) }
        var facts = [shown(entity.appearance), shown(entity.trait)]
        if detail == .full {
            facts += entity.attributes.keys.sorted().map { $0.replacingOccurrences(of: "_", with: " ") + " " + shown(entity.attributes[$0] ?? "") }
        }
        return entity.name + pronoun + ": " + facts.filter { !$0.isEmpty }.joined(separator: "; ")
    }

    /// Bible exclusions such as “no gloves”. Image prompts state only what is shown, so these are named to the caller instead.
    static func exclusions(_ moment: Moment) -> [String] {
        (moment.cast + [moment.location].compactMap { $0 } + moment.props).flatMap { entity in
            ([entity.appearance, entity.trait] + entity.attributes.keys.sorted().map { entity.attributes[$0] ?? "" })
                .flatMap { clauses($0).excluded }.map { "\(entity.name): \($0)" }
        }
    }

    /// Exclusions whose words also appear in the moment or its prop states. Text alone cannot tell who is meant, so
    /// they are named for a check, never decided here.
    static func mentionedExclusions(_ moment: Moment) -> [String] {
        let statements = (moment.text + ". " + moment.stateText).components(separatedBy: CharacterSet(charactersIn: ".;,\n")).map(words)
        return exclusions(moment).filter { item in
            let phrase = item.components(separatedBy: ": ").dropFirst().joined(separator: ": ")
            let named = words(phrase).filter { !negations.contains($0) && !articles.contains($0) }
            return !named.isEmpty && statements.contains { contains($0, named) }
        }
    }

    private static func contains(_ words: [String], _ part: [String]) -> Bool {
        guard !part.isEmpty, part.count <= words.count else { return false }
        return (0...(words.count - part.count)).contains { Array(words[$0..<($0 + part.count)]) == part }
    }

    private static let negations: Set<String> = ["no", "not", "without", "never", "avoid"]

    private static func clauses(_ text: String) -> (shown: [String], excluded: [String]) {
        var shown: [String] = [], excluded: [String] = []
        for clause in text.components(separatedBy: CharacterSet(charactersIn: ".,;\n")) {
            let parts = clause.split(separator: " ").map(String.init)
            let index = parts.firstIndex { negations.contains($0.lowercased()) } ?? parts.count
            if index > 0 { shown.append(parts[..<index].joined(separator: " ")) }
            if index < parts.count { excluded.append(parts[index...].joined(separator: " ")) }
        }
        return (shown, excluded)
    }

    static func shortened(_ text: String, detail: Detail) -> String {
        // A second style label would fail the prompt check.
        let plain = text.replacingOccurrences(of: "Style:", with: "style").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let limit = detail.limit else { return plain }
        let positive = plain.components(separatedBy: CharacterSet(charactersIn: ".,;\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var result = ""
        for clause in positive {
            let next = result.isEmpty ? clause : result + ", " + clause
            guard next.count <= limit else { break }
            result = next
        }
        return result.isEmpty ? String((positive.first ?? plain).prefix(limit)) : result
    }

    private static func sentence(_ text: String) -> String {
        text.last.map { ".!?".contains($0) } == true ? text : text + "."
    }
}

/// The ordered images a sketch request carries: characters, location, earlier sketches, props.
enum StoryboardSketchReferences {
    static let previousSketchRole = "previous sketch"

    struct PreviousSketch: Sendable {
        let predecessor: StoryboardSketchContext.Predecessor
        let label: String
        let image: CanonicalArtifactReferenceV1
    }

    /// Everything the moment should be anchored to, in priority order, before any model limit.
    static func wanted(_ moment: StoryboardSketchContext.Moment, previous: [PreviousSketch],
                       dataRoot: URL) throws -> [FrameReferenceBindingV1] {
        var result: [FrameReferenceBindingV1] = []
        var paths = Set<String>()
        func add(_ binding: FrameReferenceBindingV1) {
            guard binding.path.isEmpty || paths.insert(binding.path).inserted else { return }
            result.append(binding)
        }
        func anchor(_ entity: StoryboardSketchContext.Entity, purpose: String, priority: Int) throws {
            if let binding = usableBinding(entity, moment: moment, purpose: purpose, priority: priority, dataRoot: dataRoot) {
                add(binding)
            } else if entity.kind == .prop {
                add(.init(path: "", sha256: "", role: entity.kind.rawValue, entityID: entity.id, viewID: "", purpose: purpose,
                    requirementIDs: ["\(entity.name) (no approved image)"], isRequired: false, priority: priority))
            } else {
                throw GateBlocked("\(entity.name) has no usable approved image in the Bible. Add and approve its sheet before sketching this moment.")
            }
        }
        for entity in moment.cast {
            try anchor(entity, purpose: "match this character's design, proportions and outfit", priority: 0)
        }
        if let location = moment.location {
            try anchor(location, purpose: "match this place, its buildings and layout", priority: 1)
        }
        for sketch in previous {
            add(.init(path: sketch.image.path, sha256: sketch.image.sha256, role: previousSketchRole,
                entityID: sketch.predecessor.momentID, viewID: "",
                purpose: "keep its props, positions and light, show the new moment",
                requirementIDs: [sketch.label], isRequired: false, priority: 2))
        }
        for prop in moment.props { try anchor(prop, purpose: "match this object", priority: 3) }
        return result
    }

    /// The part of the wanted images one model accepts. What it cannot take stays listed in `optionalDrops`.
    static func plan(shotID: String, wanted: [FrameReferenceBindingV1], capacity: Int) -> FrameReferencePlanV1 {
        let usable = wanted.filter { !$0.path.isEmpty }
        return FrameReferencePlanV1(shotID: shotID, maxReferenceImages: capacity,
            bindings: Array(usable.prefix(max(0, capacity))),
            optionalDrops: Array(usable.dropFirst(max(0, capacity))) + wanted.filter { $0.path.isEmpty })
    }

    /// Names of the wanted images a request does not carry.
    static func missing(_ plan: FrameReferencePlanV1) -> [String] {
        plan.optionalDrops.map { $0.requirementIDs.first ?? $0.entityID }
    }

    private static func usableBinding(_ entity: StoryboardSketchContext.Entity, moment: StoryboardSketchContext.Moment, purpose: String,
                                      priority: Int, dataRoot: URL) -> FrameReferenceBindingV1? {
        for sheet in preferredSheets(entity, text: moment.text) {
            guard let url = try? ProjectLocalFile.resolve(sheet.path, dataRoot: dataRoot),
                  let sha256 = try? FileDigest.sha256(of: url),
                  (try? FrameRasterizer.loadImage(at: url)) != nil,
                  (try? PipelineProductionAssetEvidence.requireReferencePurpose(path: sheet.path, sha256: sha256,
                      semanticJobID: entity.kind.rawValue, dataRoot: dataRoot)) != nil else { continue }
            return .init(path: sheet.path, sha256: sha256, role: entity.kind.rawValue, entityID: entity.id, viewID: sheet.view,
                purpose: purpose, requirementIDs: [entity.name], isRequired: false, priority: priority)
        }
        return nil
    }

    static func preferredSheets(_ entity: StoryboardSketchContext.Entity, text: String) -> [StoryboardSketchContext.Entity.Sheet] {
        let words = Set(StoryboardSketchContext.words(text))
        func rank(_ sheet: StoryboardSketchContext.Entity.Sheet) -> Int {
            guard !sheet.view.isEmpty else { return 4 }
            if entity.isPerson {
                if sheet.view == "back", !words.isDisjoint(with: ["back", "behind", "rear"]) { return 0 }
                if sheet.view == "side", !words.isDisjoint(with: ["profile", "sideways"]) { return 0 }
                return sheet.view == "front" ? 1 : 2
            }
            let view = StoryboardSketchContext.words(sheet.view)
            if !view.isEmpty, words.isSuperset(of: view) { return 0 }
            return sheet.view == "wide" ? 1 : 2
        }
        return entity.sheets.enumerated()
            .sorted { rank($0.element) == rank($1.element) ? $0.offset < $1.offset : rank($0.element) < rank($1.element) }
            .map(\.element)
    }
}
