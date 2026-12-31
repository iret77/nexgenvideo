import Foundation
import NexGenEngine

/// The Script words that name planned elements, what is shown on them, and what the last written plan left open.
struct StoryEvidenceV2: Codable, Sendable, Equatable {
    static let schemaVersion = "story-evidence/v2"
    static let path = "shot-planning/story-evidence.v2.json"

    /// The word in a Script passage that names an element the Script calls something else.
    struct Name: Codable, Sendable, Equatable {
        let entityID: String
        let passage: String
        let word: String
        var key: String { StoryNameMatcher.normalized(entityID) }
    }

    /// One readable text in the picture and where it stands, such as "SHERIFF" on "the sign above the porch".
    struct Lettering: Codable, Sendable, Equatable {
        let text: String
        let place: String
        /// The user's own exact text. The rest of the content can be the agent's.
        var isUsers: Bool? = nil
        /// The user's earlier text at this place that newer words of theirs replace. Never stored.
        var replaces: String? = nil
        var sentence: String { place.isEmpty ? text : "\(place) reads \"\(text)\"" }
    }

    /// What is shown on one object, or which lettering a location has, the same in every state, shot and image.
    struct Content: Codable, Sendable, Equatable {
        enum Source: String, Codable, Sendable {
            case user, agent
            /// Counts only once the user answers.
            case idea
        }
        /// Why a thing or place that usually has lettering has none.
        enum BlankReason: String, Codable, Sendable, CaseIterable {
            /// The Script or the user says so.
            case saidSo
            /// Its signs are never in the picture.
            case notVisible
            case nothingToRead
        }
        static let blank = "blank"
        static let noLettering = "no lettering"

        let entityID: String
        fileprivate(set) var shows: String
        fileprivate(set) var source: Source
        /// Set once the user answered on the card: only what they write after these messages of their chats replaces the content.
        var answeredAfter: [UUID]? = nil
        /// Every sentence of it is also in `shows`.
        var lettering: [Lettering]? = nil
        var blankBecause: BlankReason? = nil
        /// The agent's reason, or the Script passage that says so.
        var reason: String? = nil
        /// The user's own words in `shows` when the lettering beside them is not all theirs.
        var userShows: String? = nil

        var key: String { StoryNameMatcher.normalized(entityID) }
        /// The readable words: the lettering, else what stands in quotation marks, or a caption the user typed in capitals.
        var texts: [Lettering] {
            if let lettering { return lettering }
            guard !StoryPictureSurface.isBlank(shows) else { return [] }
            let quoted = shows.matches(of: #/["“„«]([^"“”„«»]+)["“”»]/#).map { StoryContext.collapsed(String($0.1)) }.filter { !$0.isEmpty }
            let isCaption = source == .user && shows == shows.uppercased() && shows != shows.lowercased()
            return (quoted.isEmpty && isCaption ? [shows] : quoted).map { .init(text: $0, place: "") }
        }
        var isBlank: Bool { texts.isEmpty && StoryPictureSurface.isBlank(shows) }
        var text: String {
            guard isBlank else { return shows }
            return blankBecause == .notVisible || blankBecause == .nothingToRead ? Self.noLettering : Self.blank
        }

        func says(_ other: String) -> Bool {
            isBlank && StoryPictureSurface.isBlank(other)
                || StoryContext.collapsed(shows).caseInsensitiveCompare(StoryContext.collapsed(other)) == .orderedSame
        }

        /// The content without the lettering a view does not show; nil when nothing else is left.
        func text(hiding hidden: [String]) -> String? {
            let gone = texts.filter { hidden.contains($0.text) }
            if lettering == nil, !gone.isEmpty {
                guard !gone.contains(where: { $0.text == shows }) else { return nil }
                let left = gone.reduce(shows) { Self.removing(quoted: $1.text, from: $0) }
                return left.isEmpty || gone.count == texts.count && StoryNameMatcher.contentWords(left).isEmpty ? nil : left
            }
            let left = gone.reduce(shows) { text, item in
                text.replacingOccurrences(of: "; " + item.sentence, with: "").replacingOccurrences(of: item.sentence + "; ", with: "")
                    .replacingOccurrences(of: item.sentence, with: "")
            }
            if left.isEmpty { return nil }
            return isBlank ? text : left
        }

        /// The caption without a quoted text and the words that only introduce it, such as "above the word".
        private static func removing(quoted: String, from caption: String) -> String {
            let gap = #"[\s,;:–—-]*"#
            let links = "with|and|or|of|in|on|at|above|below|under|over|beside|next to|mit|und|oder|von|im|in|auf|am|über|unter|unterhalb|oberhalb|neben"
            let labels = "the|a|an|its|that|which|reading|reads|read|saying|says|say|word|words|headline|title|text|caption|sign|inscription|lettering|line"
                + "|der|die|das|dem|den|des|ein|eine|einem|einer|einen|steht|lautet|wort|wörter|worte|worten|überschrift|schlagzeile|titel|schild|aufschrift|inschrift|schriftzug|zeile"
            let pattern = "(?:\(gap)\\b(?i:\(links)|\(labels))\\b)*\(gap)[\"“„«]\\s*" + NSRegularExpression.escapedPattern(for: quoted) + "\\s*[\"“”»]"
            let isFirst = caption.range(of: pattern, options: .regularExpression)?.lowerBound == caption.startIndex
            var left = caption.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            if isFirst { left = left.replacingOccurrences(of: "^(?:\(gap)\\b(?i:\(links))\\b)*\(gap)", with: "", options: .regularExpression) }
            return left.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// What a prompt says about it; nil when it has nothing to say. A place without signs is not mentioned, because a model draws what a prompt names.
        func directive(name: String, isPlace: Bool, hiding hidden: [String] = [], isPartial: Bool = false) -> String? {
            if isBlank { return !isPlace ? "\(name) is blank" : text == Self.blank ? "Every sign of \(name) is blank" : nil }
            guard let shown = text(hiding: hidden) else { return nil }
            let hasLettering = texts.contains { !hidden.contains($0.text) }
            return "On \(name)" + (isPartial ? ", where in view: " : ": ") + shown + (hasLettering ? "; other print stays indistinct" : "")
        }

        private var usersTexts: [String] { texts.filter { source == .user || $0.isUsers == true }.map(\.text) }
        /// The user's own words beside the lettering. Any one of these forms keeps them; empty when there are none.
        private var usersShows: [String] {
            guard source == .user else { return [userShows].compactMap { $0 } }
            let beside = [text(hiding: texts.map(\.text))].compactMap { $0 }
            return lettering == nil && !beside.isEmpty ? [shows] + beside : beside
        }
        fileprivate var hasUsersWords: Bool { !usersTexts.isEmpty || !usersShows.isEmpty }
        private func keeps(_ words: String) -> Bool { says(words) || StoryContext.isQuoted(words.lowercased(), in: shows.lowercased()) }

        /// The user's own words of the earlier content that this one lacks.
        fileprivate func missingUsersWords(of earlier: Self) -> [String] {
            let words = Set(texts.map(\.text)), said = earlier.usersShows
            return earlier.usersTexts.filter { !words.contains($0) } + (said.contains(where: keeps) ? [] : Array(said.prefix(1)))
        }

        fileprivate func addsLettering(to earlier: Self) -> Bool { !Set(texts.map(\.text)).isSubset(of: earlier.texts.map(\.text)) }

        /// The user's words stay theirs when the agent sends them again without the quote.
        fileprivate func keepingUsersWords(of earlier: Self) -> Self {
            var value = self
            value.lettering = lettering?.map { item in
                var item = item
                if earlier.usersTexts.contains(item.text) { item.isUsers = true }
                return item
            }
            value.userShows = userShows ?? earlier.usersShows.first(where: keeps)
            value.answeredAfter = answeredAfter ?? earlier.answeredAfter
            return value
        }

        /// The user who takes the AI's idea as it is takes its lettering too.
        fileprivate func keepingLettering(of earlier: Self?) -> Self {
            guard source == .user, lettering == nil, let earlier, earlier.shows == shows else { return self }
            var value = self
            value.lettering = earlier.lettering
            return value
        }

        fileprivate func stated(readable: (String) -> String) -> Self {
            var value = self
            value.shows = (lettering ?? []).map(\.sentence).reduce(readable(shows)) { text, sentence in
                text.isEmpty ? sentence : text.contains(sentence) ? text : text + "; " + sentence
            }
            return value
        }
    }

    struct Gap: Codable, Sendable, Equatable {
        enum Reason: String, Codable, Sendable { case notInScript, approvedInStoryboard, withoutContent, withoutLettering, waitsForUser }
        let entityID: String
        let name: String
        let reason: Reason

        var detail: String {
            switch reason {
            case .notInScript:
                "“\(name)” is not in the Script. Remove it, or give the Script passage and the word in it that names it in scriptNames."
            case .approvedInStoryboard:
                "“\(name)” is in the approved Storyboard but not in the Script, so it has to go back to the Storyboard: rewind to storyboard and "
                    + "remove it there, or give the Script passage and the word in it that names it in scriptNames."
            case .withoutContent: "Nothing says what is on “\(name)”. Say in objectContents what it shows, or that it is blank."
            case .withoutLettering:
                "Nothing says which lettering belongs to “\(name)”. Say it in objectContents: in lettering the exact text and place of each sign, "
                    + "headline or place name people need to recognize it, or in blankBecause why there is none."
            case .waitsForUser:
                "The user has not said yet what “\(name)” shows. The app asks them after the draft is written; if no question is open there, write the draft again."
            }
        }
    }

    struct Check: Codable, Sendable, Equatable {
        let scope: ContinuityLedgerV1.Scope
        let sha256: String
        let gaps: [Gap]
    }

    var schema = schemaVersion
    let projectID: String
    var names: [Name] = []
    var contents: [Content] = []
    var checks: [Check] = []

    func gaps(_ scope: ContinuityLedgerV1.Scope) -> [Gap] { checks.first { $0.scope == scope }?.gaps ?? [] }

    // MARK: - Names

    mutating func add(_ claims: [Name], script: StoryScript) throws {
        names.removeAll { !script.quotes($0.passage) }
        for claim in claims {
            let value = Name(entityID: claim.entityID, passage: StoryContext.collapsed(claim.passage), word: StoryContext.collapsed(claim.word))
            guard script.quotes(value.passage) else {
                throw ToolError("scriptNames: the passage for \"\(claim.entityID)\" is not in the Script word for word. Copy it exactly, or remove the element.")
            }
            guard StoryContext.isQuoted(value.word, in: value.passage), StoryNameMatcher.namesThing(value.word) else {
                throw ToolError("scriptNames: \"\(claim.word)\" is no word of that passage that names \"\(claim.entityID)\". An element the Script only implies is not planned; remove it.")
            }
            names.removeAll { $0.key == value.key }
            names.append(value)
        }
    }

    func words(for element: StoryElement) -> [String] { names.filter { element.isNamed($0.entityID) }.map(\.word) }

    // MARK: - Contents

    /// Nil while something is open, also for a plan written before lettering was asked for.
    func content(for element: StoryElement) -> Content? {
        contents.first { $0.key == element.key && $0.source != .idea && element.isSettled(by: $0) }
    }

    /// What the user said stays until the user says something else.
    mutating func settle(_ new: [Content], elements: [StoryElement], readable: ProductionReferenceNames = .init(), script: StoryScript? = nil) throws {
        let ids = elements.flatMap(\.names) + readable.subjects.keys
        if let script { contents.removeAll { $0.source != .user && $0.blankBecause == .saidSo && !script.quotes($0.reason ?? "") } }
        var given: [String: Content] = [:], problems: [String] = []
        for item in new {
            let same = elements.filter { $0.key == item.key }
            guard let element = same.first(where: \.needsLettering) ?? same.first else {
                throw ToolError("objectContents: \"\(item.entityID)\" is no planned object or location. Use the entityID of its continuity row, not a state.")
            }
            let stated = item.stated { text in item.source == .user || item.userShows != nil ? StoryContext.collapsed(text) : readable.text(StoryContext.collapsed(text), ids: ids) }
            let replaced = (item.lettering ?? []).compactMap(\.replaces)
            let lettering = item.lettering?.map { StoryEvidenceV2.Lettering(text: $0.text, place: $0.place, isUsers: $0.isUsers) }
            var value = Content(entityID: element.entityID, shows: stated.shows, source: item.source, answeredAfter: item.answeredAfter,
                lettering: lettering, blankBecause: element.needsLettering ? item.blankBecause : nil,
                reason: element.needsLettering ? item.reason : nil, userShows: item.userShows)
            if let other = given[value.key], !other.says(value.shows) || other.texts.map(\.text) != value.texts.map(\.text) {
                throw ToolError("objectContents: \"\(item.entityID)\" has two different contents, \"\(other.shows)\" and \"\(value.shows)\". It shows the same in every image.")
            }
            given[value.key] = value
            let earlier = contents.first { $0.key == value.key }
            // Words the user wrote replace what was there; an answer on the card yields only to words they wrote after it.
            let isUsersNews = value.source == .user || value.answeredAfter != nil || earlier?.answeredAfter == nil && value.hasUsersWords
            if value.source != .user, let earlier {
                // Beside words of the agent, each text of the user yields only to newer words of theirs about it.
                let missing = value.missingUsersWords(of: earlier).filter { !replaced.contains($0) }
                if !isUsersNews, earlier.source == .user, earlier.answeredAfter != nil || !missing.isEmpty || !value.addsLettering(to: earlier) { continue }
                guard missing.isEmpty else {
                    problems.append("\"\(element.entityID)\": the user said " + missing.map { "\"\($0)\"" }.joined(separator: ", ")
                        + ", so keep it word for word. Only newer words of the user replace it: give their text with its userQuote at the same place. "
                        + "A new description of theirs goes in alone first, with its userQuote.")
                    continue
                }
                value = value.keepingUsersWords(of: earlier)
            }
            if let problem = element.problem(with: value, script: script) { problems.append("\"\(element.entityID)\": " + problem); continue }
            contents.removeAll { $0.key == value.key }
            contents.append(value.keepingLettering(of: earlier))
        }
        guard problems.isEmpty else { throw ToolError(problems.joined(separator: "\n")) }
    }

    /// What the user did not say waits for them while their own story names the object; otherwise the AI decides it.
    /// The signs of a place are the AI's to decide, so nobody is asked about them.
    mutating func assign(_ texts: StoryUserTexts, elements: [StoryElement] = []) {
        let places = Set(elements.filter { $0.kind == .location }.map(\.key))
        contents = contents.map { item in
            guard item.source != .user else { return item }
            var item = item
            item.source = !places.contains(item.key) && texts.storyNames(item.entityID, names: names) ? .idea : .agent
            return item
        }
    }

    private static let marker = "\nOn it: "

    /// An obligation's own text, without the content the host states.
    static func ownRequirement(_ text: String) -> String { text.range(of: marker).map { String(text[..<$0.lowerBound]) } ?? text }

    func stating(_ shots: [ShotPlanningDraftV1.ShotIntent], items: [ContinuityRowV1.Appearance]) -> [ShotPlanningDraftV1.ShotIntent] {
        shots.map { shot in
            shot.replacing(shot.obligations.map { obligation -> ShotPlanningDraftV1.Obligation in
                let shown = StoryElement(obligation, items: items).flatMap { content(for: $0) }.map { Self.marker + $0.text } ?? ""
                return .init(id: obligation.id, kind: obligation.kind, subject: obligation.subject,
                    requirement: Self.ownRequirement(obligation.requirement) + shown,
                    required: obligation.required, allowedSkipReason: obligation.allowedSkipReason)
            })
        }
    }

    // MARK: - Comparison

    mutating func check(_ scope: ContinuityLedgerV1.Scope, elements: [StoryElement], script: StoryScript, storyboard: Set<String> = [],
                        sha256: String, readable: ProductionReferenceNames) {
        var gaps: [Gap] = []
        for (key, same) in Dictionary(grouping: elements, by: \.key).sorted(by: { $0.key < $1.key }) {
            let entityID = same[0].entityID
            func leave(_ reason: Gap.Reason) { gaps.append(.init(entityID: entityID, name: readable.subject(entityID), reason: reason)) }
            let isNamed = same.contains { element in script.names(element) || names.contains { element.isNamed($0.entityID) } }
            if !isNamed { leave(storyboard.contains(key) ? .approvedInStoryboard : .notInScript); continue }
            let asked = same.first(where: \.needsLettering) ?? same[0]
            guard scope == .shotPlanning, content(for: asked) == nil else { continue }
            if contents.contains(where: { $0.key == key && $0.source == .idea }) { leave(.waitsForUser) }
            else if asked.needsLettering { leave(.withoutLettering) }
            else if same.contains(where: \.carriesContent) { leave(.withoutContent) }
        }
        checks.removeAll { $0.scope == scope }
        checks.append(.init(scope: scope, sha256: sha256, gaps: gaps))
    }
}

/// A planned element: the base entity, whatever state of it is shown.
struct StoryElement: Sendable, Equatable {
    let entityID: String
    /// The entity, one of its states, or the name an obligation gives it.
    let subject: String
    let kind: StoryNameMatcher.Kind
    /// Nil when no continuity row shows it.
    let rowKind: ContinuityRowV1.Kind?

    var key: String { StoryNameMatcher.normalized(entityID) }
    var names: [String] { entityID == subject ? [subject] : [subject, entityID] }
    var carriesContent: Bool { kind == .object && names.contains { StoryPictureSurface.isCarried(by: $0) } }

    /// Every location says which signs it has, or why it has none.
    var needsLettering: Bool { kind == .location || kind == .object && names.contains { StoryPictureSurface.isLettered($0) } }

    func isSettled(by content: StoryEvidenceV2.Content) -> Bool {
        if !needsLettering || content.source == .user || !content.texts.isEmpty || content.blankBecause != nil { return true }
        return content.shows.contains { "\"“„".contains($0) }
    }

    /// A thing people recognize by its words is blank only when the Script or the user says so. Any other reason is the agent's own and stays on record.
    fileprivate func problem(with content: StoryEvidenceV2.Content, script: StoryScript?) -> String? {
        guard needsLettering, content.lettering?.isEmpty != false else { return nil }
        if content.source == .user {
            return !content.isBlank || content.answeredAfter != nil || content.blankBecause == .saidSo ? nil
                : "the userQuote does not say that its signs or text are blank. Quote the user's words that do, or give its lettering."
        }
        let isPlace = kind == .location, hasReason = (content.reason ?? "").count >= 10
        let noReason = "say in blankReason, in one sentence, why nothing readable belongs in the picture."
        switch content.blankBecause {
        case nil:
            return "give in lettering the exact text and place of each sign, headline or place name people need to recognize it, for example "
                + "\"SALOON\" on \"the sign above the porch\". If it has none, say why in blankBecause."
        case .saidSo:
            if let passage = content.reason, let script, script.quotes(passage), StoryPictureSurface.saysUnlettered(passage) { return nil }
            return "blankBecause saidSo needs the Script passage that says its signs or text are blank, word for word in blankReason, or the user's own words "
                + "in userQuote. Otherwise give its lettering."
        case .notVisible:
            guard isPlace else {
                return "blankBecause notVisible is only for a location. If one view does not show the text, name it in hiddenLettering of that image."
            }
            return hasReason ? nil : noReason
        case .nothingToRead where isPlace:
            guard !names.contains(where: { StoryPictureSurface.bearsSigns($0) }) else {
                return "people recognize this place by its signs, so give their lettering. Only signs that are never in the picture are notVisible."
            }
            return hasReason ? nil : noReason
        case .nothingToRead:
            guard !content.isBlank, !names.contains(where: { StoryPictureSurface.isText($0) }) else {
                return "people recognize this thing by its words, so give its lettering. It is blank only when the Script or the user says so."
            }
            return hasReason ? nil : noReason
        }
    }

    func isNamed(_ name: String) -> Bool { names.contains { StoryNameMatcher.normalized($0) == StoryNameMatcher.normalized(name) } }

    init(_ item: ContinuityRowV1.Appearance) {
        entityID = item.entityID
        subject = item.shownEntityID
        kind = Self.kind(item.kind)
        rowKind = item.kind
    }

    /// Nil for looks, geometry and source footage.
    init?(_ obligation: ShotPlanningDraftV1.Obligation, items: [ContinuityRowV1.Appearance]) {
        let item = items.first { ProductionIdentifierNormalizerV1.matches($0.shownEntityID, obligation.subject) }
        switch obligation.kind {
        case .characterIdentity: kind = .character
        case .locationAppearance: kind = .location
        case .prop: kind = .object
        case .stateVariant: kind = item.map { Self.kind($0.kind) } ?? .object
        case .look, .geometry, .sourceFootage: return nil
        }
        entityID = item?.entityID ?? obligation.subject
        subject = obligation.subject
        rowKind = item?.kind
    }

    private static func kind(_ kind: ContinuityRowV1.Kind) -> StoryNameMatcher.Kind {
        switch kind {
        case .character, .ensemble: .character
        case .location: .location
        case .prop: .object
        }
    }
}

/// The approved Script, the only proof that an element is in the film.
struct StoryScript: Sendable {
    private let passages: [String]
    private let texts: [StoryNameMatcher.Text]

    init(_ script: ScriptV1) {
        var passages = [script.summary]
        for scene in script.scenes {
            passages += [scene.title, scene.adaptation]
            for event in scene.events { passages += [event.action, event.dialogue].compactMap { $0 } }
        }
        self.passages = passages
        texts = passages.map { StoryNameMatcher.Text($0) }
    }

    func names(_ element: StoryElement) -> Bool {
        element.names.contains { name in texts.contains { StoryNameMatcher.names(name, kind: element.kind, in: $0) } }
    }

    func quotes(_ passage: String) -> Bool { passages.contains { StoryContext.isQuoted(passage, in: $0) } }
}

struct StoryUserTexts: Sendable {
    struct Message: Sendable {
        let id: UUID
        let text: String
        /// Typed on the card about an object, so it is already that object's content.
        var isCardAnswer = false
        /// The object a card answer is about, by its readable name.
        var about: String? = nil
    }

    /// The user's own story; nil when the AI develops it.
    let story: String?
    let others: [String]
    /// What the user wrote, in order, for each chat.
    var chats: [[Message]] = []

    static func load(dataRoot: URL, chats: [[Message]]) throws -> Self {
        func text(_ path: String) -> String? { try? String(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot), encoding: .utf8) }
        let source = try PlanningWriterIO.read(StorySourceV1.self, at: StorySourceV1.currentPath, dataRoot: dataRoot).source
        return .init(story: source.flatMap { text($0.path) }, others: [text("lyrics/lyrics.txt"), text(PipelineLayout.briefFile)].compactMap { $0 }, chats: chats)
    }

    /// A checked quote makes it the user's content. An earlier answer on the card stays unless the user wrote the quote after it.
    func content(_ claim: StoryContentClaim, earlier: [StoryEvidenceV2.Content] = [], label: String = "objectContents") throws -> StoryEvidenceV2.Content {
        func reject(_ text: String) -> ToolError { ToolError(label + ": " + text) }
        var lettering = try (claim.lettering ?? []).map { item in
            let text = StoryContext.collapsed(item.text), place = StoryContext.collapsed(item.place)
            guard !text.isEmpty, text.count <= StoryContentClaim.maximumTextLength, !text.contains(where: { "\"“”„".contains($0) }) else {
                throw reject("each lettering text of \"\(claim.entityID)\" is the exact text without quotation marks, in at most \(StoryContentClaim.maximumTextLength) characters.")
            }
            guard !place.isEmpty, place.count <= StoryContentClaim.maximumTextLength, !place.contains(where: { "\"“”„;".contains($0) }) else {
                throw reject("say in place where \"\(text)\" stands on \"\(claim.entityID)\", for example the sign above the porch.")
            }
            return StoryEvidenceV2.Lettering(text: text, place: place)
        }
        guard lettering.count <= StoryContentClaim.maximumTexts else {
            throw reject("\"\(claim.entityID)\" has more than \(StoryContentClaim.maximumTexts) texts. Keep only those people need to recognize it.")
        }
        guard lettering.isEmpty || claim.blankBecause == nil else {
            throw reject("\"\(claim.entityID)\" has lettering and blankBecause. Give only one of them.")
        }
        var shows = StoryContext.collapsed(claim.shows ?? "")
        if shows.isEmpty, claim.blankBecause != nil { shows = StoryEvidenceV2.Content.blank }
        guard shows.count <= StoryContentClaim.maximumLength, !shows.isEmpty || !lettering.isEmpty else {
            throw reject("say in at most \(StoryContentClaim.maximumLength) characters what \"\(claim.entityID)\" shows, or \"\(StoryEvidenceV2.Content.blank)\".")
        }
        guard lettering.isEmpty || !StoryPictureSurface.isBlank(shows) else {
            throw reject("\"\(claim.entityID)\" is blank and has lettering. Give only one of them.")
        }
        let reason = claim.blankReason.map(StoryContext.collapsed).flatMap { $0.isEmpty ? nil : $0 }
        guard (reason?.count ?? 0) <= StoryContentClaim.maximumLength else {
            throw reject("give the blankReason for \"\(claim.entityID)\" in at most \(StoryContentClaim.maximumLength) characters.")
        }
        var quotes: [String] = [], textQuotes: [Int: String] = [:], isShowsQuoted = false
        func value(_ source: StoryEvidenceV2.Content.Source, because: StoryEvidenceV2.Content.BlankReason?, after: [UUID]? = nil) -> StoryEvidenceV2.Content {
            .init(entityID: claim.entityID, shows: shows, source: source, answeredAfter: after,
                lettering: lettering.isEmpty ? nil : lettering, blankBecause: because, reason: reason,
                userShows: source == .user || shows.isEmpty || !isShowsQuoted ? nil : shows)
        }
        func quoted(_ quote: String?) throws -> String? {
            guard let quote = quote.map(StoryContext.collapsed), !quote.isEmpty else { return nil }
            let texts = [story].compactMap { $0 } + others + chats.joined().map(\.text)
            guard quote.count >= 3, texts.contains(where: { StoryContext.isQuoted(quote, in: $0) }) else {
                throw reject("the userQuote for \"\(claim.entityID)\" is not in the user's story, lyrics, Brief or messages word for word. Copy it exactly, or leave it out.")
            }
            quotes.append(quote)
            return quote
        }
        if let quote = try quoted(claim.userQuote) {
            guard shows.isEmpty || Self.says(quote, shows) else {
                throw reject("the userQuote for \"\(claim.entityID)\" does not say that it shows \"\(shows)\". Copy the user's own words from it into shows, or leave userQuote out.")
            }
            guard !shows.isEmpty || lettering.contains(where: { StoryContext.isQuoted($0.text, in: quote) }) else {
                throw reject("the userQuote for \"\(claim.entityID)\" contains none of its lettering. Copy the user's exact text, or leave userQuote out.")
            }
            isShowsQuoted = !shows.isEmpty
            for index in lettering.indices where StoryContext.isQuoted(lettering[index].text, in: quote) {
                lettering[index].isUsers = true
                textQuotes[index] = quote
            }
        }
        for (index, item) in (claim.lettering ?? []).enumerated() {
            guard let quote = try quoted(item.userQuote) else { continue }
            let text = lettering[index].text
            guard StoryContext.isQuoted(text, in: quote) else {
                throw reject("the userQuote for \"\(text)\" does not contain that text. Use the user's exact text, or leave userQuote out.")
            }
            lettering[index].isUsers = true
            textQuotes[index] = quote
        }
        if let known = earlier.first(where: { $0.key == StoryNameMatcher.normalized(claim.entityID) }) {
            let given = Set(lettering.map(\.text)), gone = known.texts.filter { !given.contains($0.text) }
            for (index, quote) in textQuotes where !known.texts.contains(where: { $0.text == lettering[index].text }) {
                let place = lettering[index].place
                let there = gone.filter { $0.place.caseInsensitiveCompare(place) == .orderedSame }
                if there.count == 1, isNewer(quote, than: there[0].text) { lettering[index].replaces = there[0].text }
            }
        }
        guard !quotes.isEmpty else { return value(.agent, because: claim.blankBecause) }
        let saysSo = StoryPictureSurface.isBlank(shows) && quotes.contains(where: StoryPictureSurface.saysUnlettered)
        let because: StoryEvidenceV2.Content.BlankReason? = saysSo ? .saidSo : nil
        // One quote proves only its own words; what the agent adds beside them stays its own.
        let source: StoryEvidenceV2.Content.Source = (shows.isEmpty || isShowsQuoted) && lettering.allSatisfy { $0.isUsers == true } ? .user : .agent
        guard let answer = earlier.first(where: { $0.key == StoryNameMatcher.normalized(claim.entityID) }),
              let last = answer.answeredAfter ?? cardAnswers(to: answer) else {
            return value(source, because: because)
        }
        let later = quotes.map { messages(with: $0, after: last) }
        return later.contains(where: \.isEmpty) ? answer : value(source, because: because, after: last + later.joined())
    }

    func storyNames(_ entityID: String, names: [StoryEvidenceV2.Name]) -> Bool {
        let known = [entityID] + names.filter { $0.key == StoryNameMatcher.normalized(entityID) }.map(\.word)
        return story.map { text in known.contains { StoryNameMatcher.names($0, kind: .object, in: text) } } == true
    }

    /// Where the chats hold the card answer behind content saved before 0.8.1, which did not record it; nil when they hold none.
    private func cardAnswers(to content: StoryEvidenceV2.Content) -> [UUID]? {
        guard content.source == .user else { return nil }
        let names = [content.key, StoryNameMatcher.normalized(ProductionReferenceNames().subject(content.entityID))]
        let found = chats.compactMap { chat in
            chat.last { message in
                message.isCardAnswer && (message.about.map { names.contains(StoryNameMatcher.normalized($0)) } == true
                    || !message.text.isEmpty && StoryContext.collapsed(message.text) == content.shows)
            }?.id
        }
        return found.isEmpty ? nil : found
    }

    /// The newest message of each chat with this quote that the user wrote after the given ones.
    private func messages(with quote: String, after last: [UUID]) -> [UUID] {
        chats.compactMap { chat in
            let start = chat.lastIndex { last.contains($0.id) }.map { $0 + 1 } ?? 0
            return chat[start...].last { !$0.isCardAnswer && StoryContext.isQuoted(quote, in: $0.text) }?.id
        }
    }

    /// Whether the user wrote the quote after every mention of the text, or in the message that takes the text up again. Chats have no order
    /// among each other, so a chat that only has the text leaves it open.
    private func isNewer(_ quote: String, than text: String) -> Bool {
        let isInSources = ([story].compactMap { $0 } + others).contains { StoryContext.isQuoted(text, in: $0) }
        var isLater = false, isKnown = isInSources
        for chat in chats {
            let mentions = chat.indices.filter { StoryContext.isQuoted(text, in: chat[$0].text) }
            let quoted = chat.lastIndex { !$0.isCardAnswer && StoryContext.isQuoted(quote, in: $0.text) }
            guard let last = mentions.last else {
                if quoted != nil { isLater = true }
                continue
            }
            isKnown = true
            guard let quoted, quoted > last || quoted == last && (isInSources || mentions.count > 1) else { return false }
            isLater = true
        }
        return isLater || !isKnown
    }

    /// The user's own words, because a paraphrase can say something else.
    private static func says(_ quote: String, _ shows: String) -> Bool {
        if StoryPictureSurface.isBlank(shows) { return StoryPictureSurface.namesBlank(quote) }
        return StoryContext.isQuoted(shows.lowercased(), in: quote.lowercased())
    }
}

struct StoryContentClaim: Codable, Sendable, Equatable {
    struct Lettering: Codable, Sendable, Equatable {
        let text: String
        let place: String
        var userQuote: String? = nil
    }

    static let maximumLength = 200
    static let maximumTextLength = 80
    static let maximumTexts = 8
    let entityID: String
    var shows: String? = nil
    var lettering: [Lettering]? = nil
    var blankBecause: StoryEvidenceV2.Content.BlankReason? = nil
    var blankReason: String? = nil
    var userQuote: String? = nil
}

/// What one image request must show, stored beside the generation batch so the batch keeps its bytes and ID.
struct StoryImageRequestV1: Codable, Sendable, Equatable {
    static let schemaVersion = "story-image-request/v1"

    var schema = schemaVersion
    let expected: String
    var referenceShotID: String?
    var obligationID: String?
    var obligationSHA256: String?
    /// The obligation's subject, and the readable name the image is made under.
    var subject: String?
    var name: String?
    var kind: String?
    var stateID: String?
    var view: String?
    var depicts: String?
    /// Planned lettering this view does not show.
    var hiddenLettering: [String]?
    /// The approved Production Design image a look without an obligation comes from.
    var designReference: String?
    /// The name of the look a Production Design image sets.
    var look: String?
    /// The planned texts and user's answers a sketch or frame shows where their place is in view. Nil in older records.
    var lettering: [String]?

    /// A sketch or planned frame, which has to show its planned lettering.
    static func planned(_ text: String, showing lettering: StoryContext.Lettering?) -> Self {
        let texts = lettering.map { $0.texts + $0.described } ?? []
        return .init(expected: StoryContext.collapsed(expected(text, showing: lettering)), lettering: texts.isEmpty ? nil : texts)
    }

    /// The sentence the result is checked against, with every readable text it must show.
    static func expected(_ text: String, showing lettering: StoryContext.Lettering?) -> String {
        ([expected(text, showing: lettering?.texts ?? [], isPartial: true)] + (lettering?.answers ?? [])).joined(separator: " ")
    }

    static func expected(_ text: String, showing texts: [String], isPartial: Bool = false) -> String {
        let missing = texts.filter { !StoryContext.isQuoted($0, in: text) }
        guard !missing.isEmpty else { return text }
        let list = missing.map { "“\($0)”" }.joined(separator: ", ")
        return text + " " + (isPartial ? String(localized: "Lettering, where in view: \(list).") : String(localized: "Lettering: \(list)."))
    }

    /// An image of References.
    var isReference: Bool { obligationID != nil || designReference != nil }
}

enum StoryEvidenceStore {
    /// The project's evidence; empty before the first Storyboard.
    static func load(projectID: String, dataRoot: URL) throws -> StoryEvidenceV2 {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(StoryEvidenceV2.path).path) else { return .init(projectID: projectID) }
        let value = try PlanningWriterIO.read(StoryEvidenceV2.self, at: StoryEvidenceV2.path, dataRoot: dataRoot)
        guard value.schema == StoryEvidenceV2.schemaVersion, value.projectID == projectID else {
            throw GateBlocked("The story evidence belongs to another project.")
        }
        return value
    }

    static func file(_ evidence: StoryEvidenceV2) throws -> (path: String, bytes: Data) { (StoryEvidenceV2.path, try PlanningWriterIO.json(evidence)) }

    /// Reads the stored comparison only, because gates run on every tool call.
    static func requireSettled(_ scope: ContinuityLedgerV1.Scope, projectID: String, dataRoot: URL) throws {
        let path = scope == .storyboard ? StoryboardTimingV1.currentPath : ShotPlanningDraftV1.currentPath
        let digest = try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
        guard let check = try load(projectID: projectID, dataRoot: dataRoot).checks.first(where: { $0.scope == scope }), check.sha256 == digest else {
            let name = scope == .storyboard ? "Storyboard" : "Shot Planning"
            throw GateBlocked("The current \(name) was not compared with the Script. Write it again; if \(name) is already approved, rewind to it first.")
        }
        guard check.gaps.isEmpty else { throw GateBlocked(check.gaps.map(\.detail).joined(separator: " ")) }
    }

    static func decide(_ content: StoryEvidenceV2.Content, for element: StoryElement, projectID: String, access: PipelinePlanningWriteAccess) throws {
        var evidence = try load(projectID: projectID, dataRoot: access.dataRoot)
        try evidence.settle([content], elements: [element], script: StoryScript(PlanningWriterIO.script(dataRoot: access.dataRoot)))
        try access.publishSupporting([file(evidence)]) {
            guard try load(projectID: projectID, dataRoot: access.dataRoot) == evidence else { throw GateBlocked("The story evidence could not be saved.") }
        }
    }

    // MARK: - Image requests

    /// The stored request of a generated image, or nil when none was recorded. With a batch the item decides, because a new
    /// price or route changes the package and batch IDs while the item stays the same.
    static func imageRequest(packageID: String, batch: GenerationBatchAuthorization?, dataRoot: URL) throws -> StoryImageRequestV1? {
        let path = try requestPath(batch?.itemID ?? packageID)
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return nil }
        let value = try PlanningWriterIO.read(StoryImageRequestV1.self, at: path, dataRoot: dataRoot)
        guard value.schema == StoryImageRequestV1.schemaVersion else { throw GateBlocked("This image request was saved by another version.") }
        return value
    }

    static func save(_ request: StoryImageRequestV1, id: String, dataRoot: URL) throws {
        let path = try requestPath(id)
        _ = try ProjectLocalFile.ensureDirectory((path as NSString).deletingLastPathComponent, dataRoot: dataRoot)
        try PlanningWriterIO.json(request).write(to: dataRoot.appendingPathComponent(path), options: .atomic)
    }

    private static func requestPath(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else {
            throw GateBlocked("The image request has no valid identity.")
        }
        return "shot-planning/image-requests/" + id + ".v1.json"
    }
}

/// The current Shot Planning and what the host knows about its elements.
struct StoryContext: Sendable {
    let draft: ShotPlanningDraftV1
    /// They say which base element a state belongs to.
    let items: [ContinuityRowV1.Appearance]
    let evidence: StoryEvidenceV2
    /// What each shot shows; nil for a plan without continuity.
    var rows: [ContinuityRowV1]? = nil

    static func load(dataRoot: URL) throws -> StoryContext {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let rows = try PipelineContinuityStore.shotRows(draft, dataRoot: dataRoot)
        return try StoryContext(draft: draft, items: (rows ?? []).flatMap { $0.shows + $0.ends } + boardItems(board, dataRoot: dataRoot),
            evidence: StoryEvidenceStore.load(projectID: draft.header.projectID, dataRoot: dataRoot), rows: rows)
    }

    static func boardItems(_ board: StoryboardBundleSnapshot, dataRoot: URL) throws -> [ContinuityRowV1.Appearance] {
        (try PipelineContinuityStore.storyboardRows(board.timing, dataRoot: dataRoot) ?? []).flatMap { $0.shows + $0.ends }
    }

    func obligation(shotID: String, id: String) throws -> ShotPlanningDraftV1.Obligation {
        guard let value = draft.shots.first(where: { $0.shotID == shotID })?.obligations.first(where: { $0.id == id }) else {
            throw ToolError("referenceShotID and obligationID name no obligation of the current Shot Planning.")
        }
        return value
    }

    func element(of obligation: ShotPlanningDraftV1.Obligation) -> StoryElement? { StoryElement(obligation, items: items) }

    struct Lettering: Sendable, Equatable {
        var directive: String?
        var texts: [String] = []
        /// What the user said is on an object, where nothing marks it as readable text.
        var answers: [String] = []
        /// The same answers in the user's own words only.
        var described: [String] = []
    }

    /// What is visible in the moment, or at the start or end of the shot. An empty list says that nothing is; nil that the plan does not say.
    func shown(shotID: String, momentID: String? = nil, frameRole: String? = nil, moments: [ContinuityRowV1]? = nil) -> [ContinuityRowV1.Appearance]? {
        if let momentID, let row = moments?.first(where: { $0.targetID == momentID }) { return row.shows }
        return rows?.first { $0.targetID == shotID }?.appearances(role: frameRole)
    }

    /// The readable words, the user's own answers and the signs left blank on purpose, of what a sketch or frame of this shot shows. Any other
    /// content comes with the reference images. Without continuity the obligations the user did not skip say what is visible.
    func lettering(shotID: String, shown: [ContinuityRowV1.Appearance]?, skipped: Set<String> = [], names: ProductionReferenceNames) -> Lettering {
        let planned = draft.shots.first { $0.shotID == shotID }?.obligations.filter { !skipped.contains(shotID + ":" + $0.id) } ?? []
        let elements = shown.map { $0.map { StoryElement($0) } } ?? planned.compactMap { element(of: $0) }
        var seen = Set<String>(), result = Lettering(), directives: [String] = []
        for element in elements where seen.insert(element.key).inserted {
            let name = names.subject(element.entityID)
            guard let content = evidence.content(for: element),
                  content.source == .user || !content.texts.isEmpty || element.needsLettering && content.isBlank,
                  let directive = content.directive(name: name, isPlace: element.kind == .location, isPartial: true) else { continue }
            directives.append(directive)
            result.texts += content.texts.map(\.text)
            if content.texts.isEmpty, !content.isBlank {
                result.answers.append(String(localized: "“\(name)”, where in view: \(content.shows)."))
                result.described.append(content.shows)
            }
        }
        if !directives.isEmpty { result.directive = directives.joined(separator: ". ") }
        return result
    }

    /// Nil before Shot Planning is written.
    static func lettering(shotID: String, momentID: String? = nil, frameRole: String? = nil, workflow: HostWorkflowKey?, dataRoot: URL) -> Lettering? {
        let board = momentID.flatMap { _ in try? PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false).timing }
        return PlannedLettering(board: board, workflow: workflow, dataRoot: dataRoot)?.lettering(shotID: shotID, momentID: momentID, frameRole: frameRole)
    }

    /// The lettering of many planned images of one unchanged story, which is read once.
    final class PlannedLettering {
        private let context: StoryContext
        private let moments: [ContinuityRowV1]?
        private let names: ProductionReferenceNames
        private let workflow: HostWorkflowKey?
        private let dataRoot: URL
        private lazy var skipped: Set<String> = workflow.map { StoryImageRequestCheck.skippedObligations(workflow: $0, dataRoot: dataRoot) } ?? []

        /// Nil before Shot Planning is written.
        init?(board: StoryboardTimingV1?, workflow: HostWorkflowKey?, dataRoot: URL) {
            guard let context = try? StoryContext.load(dataRoot: dataRoot) else { return nil }
            self.context = context
            moments = board.flatMap { try? PipelineContinuityStore.storyboardRows($0, dataRoot: dataRoot) }
            self.workflow = workflow
            self.dataRoot = dataRoot
            names = (try? ProductionReferenceNames.bible(dataRoot: dataRoot)) ?? .init()
        }

        func lettering(shotID: String, momentID: String? = nil, frameRole: String? = nil) -> Lettering? {
            let shown = context.shown(shotID: shotID, momentID: momentID, frameRole: frameRole, moments: moments)
            return context.lettering(shotID: shotID, shown: shown, skipped: shown == nil ? skipped : [], names: names)
        }
    }

    /// The Ledger objects whose locked decisions this obligation's reference image must state: the base element, then the shown state.
    func ledgerSubjects(of obligation: ShotPlanningDraftV1.Obligation, dataRoot: URL) throws -> [LedgerDirectives.ShotRefs] {
        guard let element = self.element(of: obligation),
              let ledger = try? YAMLArtifactStore(dataRoot: dataRoot).load(Ledger.self, at: PipelineLayout.ledgerFile) else { return [] }
        let prefixes: [String] = switch obligation.kind {
        case .characterIdentity: ["character", "ensemble"]
        case .locationAppearance: ["location"]
        case .prop: ["prop"]
        case .stateVariant, .look, .geometry, .sourceFootage: ["character", "ensemble", "location", "prop"]
        }
        let known = ledger.objects.keys.sorted().compactMap { key -> String? in
            let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
            return parts.count == 2 && prefixes.contains(parts[0]) ? parts[1] : nil
        }
        let canon = try PipelineContinuityStore.canon(dataRoot: dataRoot)
        var ids: [String] = []
        for name in element.names.reversed().map(StoryNameMatcher.normalized) {
            for id in known where StoryNameMatcher.normalized(id) == name || StoryNameMatcher.normalized(canon.name(of: id)) == name {
                for shown in [canon.families.root(of: id), id] where !ids.contains(shown) { ids.append(shown) }
            }
        }
        return ids.map { .init(id: nil, characterRefs: [$0], locationRef: $0, propRefs: [$0]) }
    }

    /// Whole words only: "a hat" is no quote from "a hatch". A script without spaces has no word borders to check.
    static func isQuoted(_ passage: String, in text: String) -> Bool {
        guard let first = passage.first, let last = passage.last else { return false }
        let text = collapsed(text)
        func continuesWord(_ character: Swift.Character) -> Bool {
            (character.isLetter || character.isNumber) && character.unicodeScalars.first?.properties.isIdeographic != true
        }
        var start = text.startIndex
        while let range = text.range(of: passage, range: start..<text.endIndex) {
            let isOpen = range.lowerBound == text.startIndex || !continuesWord(first) || !continuesWord(text[text.index(before: range.lowerBound)])
            let isClosed = range.upperBound == text.endIndex || !continuesWord(last) || !continuesWord(text[range.upperBound])
            if isOpen, isClosed { return true }
            start = text.index(after: range.lowerBound)
        }
        return false
    }

    static func collapsed(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
