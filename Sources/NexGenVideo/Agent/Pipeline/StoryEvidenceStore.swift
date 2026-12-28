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

    /// What is shown on one object, the same in every state, shot and image.
    struct Content: Codable, Sendable, Equatable {
        enum Source: String, Codable, Sendable {
            case user, agent
            /// Counts only once the user answers.
            case idea
        }
        static let blank = "blank"

        let entityID: String
        let shows: String
        let source: Source
        /// Set once the user answered on the card: only what they write after these messages of their chats replaces the content.
        var answeredAfter: [UUID]? = nil
        var key: String { StoryNameMatcher.normalized(entityID) }
        var isBlank: Bool { StoryPictureSurface.isBlank(shows) }
        var text: String { isBlank ? Self.blank : shows }

        func says(_ other: String) -> Bool {
            isBlank && StoryPictureSurface.isBlank(other)
                || StoryContext.collapsed(shows).caseInsensitiveCompare(StoryContext.collapsed(other)) == .orderedSame
        }
    }

    struct Gap: Codable, Sendable, Equatable {
        enum Reason: String, Codable, Sendable { case notInScript, approvedInStoryboard, withoutContent, waitsForUser }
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

    func content(for element: StoryElement) -> Content? { contents.first { $0.key == element.key && $0.source != .idea } }

    /// What the user said stays until the user says something else.
    mutating func settle(_ new: [Content], elements: [StoryElement], readable: ProductionReferenceNames = .init()) throws {
        let ids = elements.flatMap(\.names) + readable.subjects.keys
        var given: [String: Content] = [:]
        for item in new {
            guard let element = elements.first(where: { $0.key == item.key }) else {
                throw ToolError("objectContents: \"\(item.entityID)\" is no planned object. Use the entityID of its continuity row, not a state.")
            }
            let shows = StoryContext.collapsed(item.shows)
            let value = Content(entityID: element.entityID, shows: item.source == .user ? shows : readable.text(shows, ids: ids), source: item.source,
                answeredAfter: item.answeredAfter)
            if let other = given[value.key], !other.says(value.shows) {
                throw ToolError("objectContents: \"\(item.entityID)\" has two different contents, \"\(other.shows)\" and \"\(value.shows)\". One object shows the same in every image.")
            }
            given[value.key] = value
            if value.source != .user, contents.contains(where: { $0.key == value.key && $0.source == .user }) { continue }
            contents.removeAll { $0.key == value.key }
            contents.append(value)
        }
    }

    /// What the user did not say waits for them while their own story names the object; otherwise the AI decides it.
    mutating func assign(_ texts: StoryUserTexts) {
        contents = contents.map { item in
            guard item.source != .user else { return item }
            return .init(entityID: item.entityID, shows: item.shows, source: texts.storyNames(item.entityID, names: names) ? .idea : .agent)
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
            guard scope == .shotPlanning, content(for: same[0]) == nil else { continue }
            if contents.contains(where: { $0.key == key }) { leave(.waitsForUser) }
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
    func content(_ claim: StoryContentClaim, earlier: [StoryEvidenceV2.Content] = []) throws -> StoryEvidenceV2.Content {
        let shows = StoryContext.collapsed(claim.shows)
        guard !shows.isEmpty, shows.count <= StoryContentClaim.maximumLength else {
            throw ToolError("objectContents: say in at most \(StoryContentClaim.maximumLength) characters what \"\(claim.entityID)\" shows, or \"\(StoryEvidenceV2.Content.blank)\".")
        }
        if let quote = claim.userQuote.map(StoryContext.collapsed), !quote.isEmpty {
            let texts = [story].compactMap { $0 } + others + chats.joined().map(\.text)
            guard quote.count >= 3, texts.contains(where: { StoryContext.isQuoted(quote, in: $0) }) else {
                throw ToolError("objectContents: the userQuote for \"\(claim.entityID)\" is not in the user's story, lyrics, Brief or messages word for word. Copy it exactly, or leave it out.")
            }
            guard Self.says(quote, shows) else {
                throw ToolError("objectContents: the userQuote for \"\(claim.entityID)\" does not say that it shows \"\(shows)\". Copy the user's own words from it into shows, or leave userQuote out.")
            }
            guard let answer = earlier.first(where: { $0.key == StoryNameMatcher.normalized(claim.entityID) }), let last = answer.answeredAfter else {
                return .init(entityID: claim.entityID, shows: shows, source: .user)
            }
            let later = messages(with: quote, after: last)
            return later.isEmpty ? answer : .init(entityID: claim.entityID, shows: shows, source: .user, answeredAfter: last + later)
        }
        return .init(entityID: claim.entityID, shows: shows, source: .agent)
    }

    func storyNames(_ entityID: String, names: [StoryEvidenceV2.Name]) -> Bool {
        let known = [entityID] + names.filter { $0.key == StoryNameMatcher.normalized(entityID) }.map(\.word)
        return story.map { text in known.contains { StoryNameMatcher.names($0, kind: .object, in: text) } } == true
    }

    /// The newest message of each chat with this quote that the user wrote after the given ones.
    private func messages(with quote: String, after last: [UUID]) -> [UUID] {
        chats.compactMap { chat in
            let start = chat.lastIndex { last.contains($0.id) }.map { $0 + 1 } ?? 0
            return chat[start...].last { !$0.isCardAnswer && StoryContext.isQuoted(quote, in: $0.text) }?.id
        }
    }

    /// The user's own words, because a paraphrase can say something else.
    private static func says(_ quote: String, _ shows: String) -> Bool {
        if StoryPictureSurface.isBlank(shows) { return StoryPictureSurface.namesBlank(quote) }
        return StoryContext.isQuoted(shows.lowercased(), in: quote.lowercased())
    }
}

struct StoryContentClaim: Codable, Sendable, Equatable {
    static let maximumLength = 200
    let entityID: String
    let shows: String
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
    /// The approved Production Design image a look without an obligation comes from.
    var designReference: String?
    /// The name of the look a Production Design image sets.
    var look: String?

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
        try evidence.settle([content], elements: [element])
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

    static func load(dataRoot: URL) throws -> StoryContext {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let rows = try PipelineContinuityStore.shotRows(draft, dataRoot: dataRoot) ?? []
        return try StoryContext(draft: draft, items: rows.flatMap { $0.shows + $0.ends } + boardItems(board, dataRoot: dataRoot),
            evidence: StoryEvidenceStore.load(projectID: draft.header.projectID, dataRoot: dataRoot))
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
