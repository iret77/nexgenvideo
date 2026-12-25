import Foundation
import NexGenEngine

/// Where each planned subject occurs in the story, and what the user decided about the ones that do not. Kept beside the
/// Shot Planning draft, which never changes for it.
struct StoryEvidenceV1: Codable, Sendable, Equatable {
    static let schemaVersion = "story-evidence/v1"
    static let path = "shot-planning/story-evidence.v1.json"

    struct Source: Codable, Sendable, Equatable {
        enum Kind: String, Codable, Sendable {
            case storyboardMoment, storyboardStep, scriptScene, scriptEvent, summary, continuity, confirmedReference, chat, userDecision
        }
        let kind: Kind
        /// The moment, step, scene, event, summarized artifact, continuity target or confirmed asset; empty for a chat message.
        let id: String
        /// The shot the source belongs to; nil for a source outside the shots.
        let shotID: String?
    }

    struct Quote: Codable, Sendable, Equatable {
        let text: String
        let source: Source
    }

    struct Row: Codable, Sendable, Equatable {
        let shotID: String
        let obligationID: String
        let subject: String
        let source: Source
    }

    struct Decision: Codable, Sendable, Equatable {
        enum Topic: String, Codable, Sendable { case object, name, picture }
        enum Answer: String, Codable, Sendable { case keep, leaveOut }
        let topic: Topic
        let subject: String
        let subjectKey: String
        /// The other name or the picture that was asked about. Without a key, the picture in the user's own words.
        let value: String?
        let valueKey: String?
        let quote: Quote?
        let shotID: String
        let obligationID: String
        let draftRevision: Int
        let answer: Answer
        let decidedAt: String

        func isSameQuestion(as other: Self) -> Bool {
            topic == other.topic && subjectKey == other.subjectKey && valueKey == other.valueKey
        }
    }

    let schema: String
    let projectID: String
    let draft: CanonicalArtifactReferenceV1
    let draftRevision: Int
    let rows: [Row]
    let decisions: [Decision]
}

/// The question or answer belongs to an earlier Shot Planning draft; nothing was saved.
struct StoryPlanChanged: LocalizedError {
    var errorDescription: String? { String(localized: "Shot Planning changed in the meantime. Submit the answer again.") }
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
    static func load(projectID: String, dataRoot: URL) throws -> StoryEvidenceV1? {
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(StoryEvidenceV1.path).path) else { return nil }
        let value = try PlanningWriterIO.read(StoryEvidenceV1.self, at: StoryEvidenceV1.path, dataRoot: dataRoot)
        guard value.schema == StoryEvidenceV1.schemaVersion, value.projectID == projectID else {
            throw GateBlocked("The story evidence belongs to another project.")
        }
        return value
    }

    /// Records where the current draft's subjects were found, together with new decisions.
    @discardableResult
    static func record(_ context: StoryContext, adding decisions: [StoryEvidenceV1.Decision] = [],
                       access: PipelinePlanningWriteAccess) throws -> StoryEvidenceV1 {
        let earlier = try load(projectID: context.projectID, dataRoot: access.dataRoot)?.decisions ?? []
        let all = earlier.filter { old in !decisions.contains { $0.isSameQuestion(as: old) } } + decisions
        let value = StoryEvidenceV1(schema: StoryEvidenceV1.schemaVersion, projectID: context.projectID,
            draft: context.draftReference, draftRevision: context.draft.header.revision, rows: context.rows(decisions: all), decisions: all)
        guard try context.isCurrent(dataRoot: access.dataRoot) else { throw StoryPlanChanged() }
        try access.publishSupporting([(StoryEvidenceV1.path, try PlanningWriterIO.json(value))]) {
            guard try load(projectID: context.projectID, dataRoot: access.dataRoot) == value else {
                throw GateBlocked("The story evidence could not be saved.")
            }
        }
        return value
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

/// The approved story texts and the Shot Planning draft they are compared with.
struct StoryContext: Sendable {
    struct Passage: Sendable, Equatable {
        let text: String
        let source: StoryEvidenceV1.Source
    }

    /// A planned subject that no story source names.
    struct Open: Sendable, Equatable {
        let shotID: String
        let obligationID: String
        let subject: String
        var key: String { StoryNameMatcher.normalized(subject) }
    }

    let projectID: String
    let draft: ShotPlanningDraftV1
    let draftReference: CanonicalArtifactReferenceV1
    let passages: [Passage]
    /// Approved Storyboard appearances by shot.
    let appearances: [(shotID: String, targetID: String, item: ContinuityRowV1.Appearance)]
    /// The elements of the draft's own rows; they only say which base element a state belongs to.
    let planned: [ContinuityRowV1.Appearance]
    let confirmed: [ConfirmedIdentityAssetV1]

    static func load(dataRoot: URL, storyboard: StoryboardBundleSnapshot? = nil) throws -> StoryContext {
        let board = try storyboard ?? PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let script = try PlanningWriterIO.script(dataRoot: dataRoot)
        let rows = try PipelineContinuityStore.storyboardRows(board.timing, dataRoot: dataRoot) ?? []
        let shots = board.timing.shots
        var appearances: [(shotID: String, targetID: String, item: ContinuityRowV1.Appearance)] = []
        for shot in shots {
            for moment in shot.moments {
                guard let row = rows.first(where: { $0.targetID == moment.id }) else { continue }
                for item in row.shows + row.ends { appearances.append((shotID: shot.id, targetID: row.targetID, item: item)) }
            }
        }
        return try StoryContext(projectID: draft.header.projectID, draft: draft,
            draftReference: PlanningWriterIO.reference(ShotPlanningDraftV1.versionPath(draft.header.revision), id: "shot-planning",
                role: "core.shot-planning", dataRoot: dataRoot),
            passages: passages(script: script, board: board), appearances: appearances,
            planned: (PipelineContinuityStore.shotRows(draft, dataRoot: dataRoot) ?? []).flatMap { $0.shows + $0.ends },
            confirmed: ConfirmedIdentityAssetStoreV1.load(dataRoot: dataRoot).entries.values.sorted { $0.id < $1.id })
    }

    /// The draft on disk is still the one this context was read from.
    func isCurrent(dataRoot: URL) throws -> Bool {
        try FileDigest.sha256(of: ProjectLocalFile.resolve(ShotPlanningDraftV1.currentPath, dataRoot: dataRoot)) == draftReference.sha256
    }

    func obligation(shotID: String, id: String) throws -> ShotPlanningDraftV1.Obligation {
        guard let value = draft.shots.first(where: { $0.shotID == shotID })?.obligations.first(where: { $0.id == id }) else {
            throw ToolError("referenceShotID and obligationID name no obligation of the current Shot Planning.")
        }
        return value
    }

    static func passages(script: ScriptV1, board: StoryboardBundleSnapshot) -> [Passage] {
        var out: [Passage] = []
        var linked = Set<String>()
        func add(_ text: String?, _ kind: StoryEvidenceV1.Source.Kind, _ id: String, _ shotID: String?) {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            out.append(.init(text: text, source: .init(kind: kind, id: id, shotID: shotID)))
        }
        for shot in board.timing.shots {
            for moment in shot.moments { add(moment.intent, .storyboardMoment, moment.id, shot.id) }
            for stepID in [shot.primaryStepID] + shot.additionalStepIDs {
                guard let step = board.storyboard.steps.first(where: { $0.id == stepID }) else { continue }
                linked.insert(step.id)
                add(step.action, .storyboardStep, step.id, shot.id)
                guard let scene = script.scenes.first(where: { $0.id == step.sceneID }) else { continue }
                add(scene.title, .scriptScene, scene.id, shot.id)
                for event in scene.events where step.eventIDs.contains(event.id) {
                    add(event.action, .scriptEvent, event.id, shot.id)
                    add(event.dialogue, .scriptEvent, event.id, shot.id)
                }
                add(scene.adaptation, .scriptScene, scene.id, shot.id)
            }
        }
        for step in board.storyboard.steps where !linked.contains(step.id) { add(step.action, .storyboardStep, step.id, nil) }
        for scene in script.scenes {
            add(scene.title, .scriptScene, scene.id, nil)
            for event in scene.events {
                add(event.action, .scriptEvent, event.id, nil)
                add(event.dialogue, .scriptEvent, event.id, nil)
            }
            add(scene.adaptation, .scriptScene, scene.id, nil)
        }
        add(script.summary, .summary, "script", nil)
        add(board.storyboard.summary, .summary, "storyboard", nil)
        return out
    }

    // MARK: - Evidence

    /// Looks, geometry and source footage are no elements of the story.
    static func needsEvidence(_ kind: ShotPlanningDraftV1.Obligation.Kind) -> Bool {
        switch kind {
        case .characterIdentity, .locationAppearance, .prop, .stateVariant: true
        case .look, .geometry, .sourceFootage: false
        }
    }

    /// The element a state variant belongs to, otherwise the obligation's own subject.
    func element(of obligation: ShotPlanningDraftV1.Obligation) -> (names: [String], kind: ContinuityRowV1.Kind?) {
        let item = (planned + appearances.map(\.item)).first { ProductionIdentifierNormalizerV1.matches($0.shownEntityID, obligation.subject) }
        guard let item else { return ([obligation.subject], nil) }
        return (item.entityID == obligation.subject ? [obligation.subject] : [obligation.subject, item.entityID], item.kind)
    }

    func matcherKind(of obligation: ShotPlanningDraftV1.Obligation) -> StoryNameMatcher.Kind {
        switch obligation.kind {
        case .characterIdentity: .character
        case .locationAppearance: .location
        case .stateVariant:
            switch element(of: obligation).kind {
            case .character, .ensemble: .character
            case .location: .location
            case .prop, nil: .object
            }
        case .prop, .look, .geometry, .sourceFootage: .object
        }
    }

    /// The Ledger objects whose locked decisions this obligation's reference image must state: the base element, then the shown state.
    func ledgerSubjects(of obligation: ShotPlanningDraftV1.Obligation, dataRoot: URL) throws -> [LedgerDirectives.ShotRefs] {
        guard Self.needsEvidence(obligation.kind),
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
        for name in element(of: obligation).names.reversed().map(StoryNameMatcher.normalized) {
            for id in known where StoryNameMatcher.normalized(id) == name || StoryNameMatcher.normalized(canon.name(of: id)) == name {
                for shown in [canon.families.root(of: id), id] where !ids.contains(shown) { ids.append(shown) }
            }
        }
        return ids.map { .init(id: nil, characterRefs: [$0], locationRef: $0, propRefs: [$0]) }
    }

    /// The first source that names the subject: the shot's own texts, an approved Storyboard appearance, the user's
    /// confirmed reference, then the rest of the film.
    func source(for obligation: ShotPlanningDraftV1.Obligation, shotID: String) -> StoryEvidenceV1.Source? {
        let kind = matcherKind(of: obligation), names = element(of: obligation).names
        func isNamed(in text: String) -> Bool { names.contains { StoryNameMatcher.names($0, kind: kind, in: text) } }
        if let own = passages.first(where: { $0.source.shotID == shotID && isNamed(in: $0.text) }) { return own.source }
        let shown = appearances.filter { entry in
            names.contains { ProductionIdentifierNormalizerV1.matches(entry.item.entityID, $0)
                || ProductionIdentifierNormalizerV1.matches(entry.item.shownEntityID, $0)
                || StoryNameMatcher.isSame(entry.item.entityID, $0, kind: kind) }
        }
        if let entry = shown.first(where: { $0.shotID == shotID }) ?? shown.first {
            return .init(kind: .continuity, id: entry.targetID, shotID: entry.shotID)
        }
        if kind != .object, let entry = confirmed.first(where: { asset in
            (asset.role == .character) == (kind == .character) && names.contains { StoryNameMatcher.isSame(asset.identityName, $0, kind: kind) }
        }) { return .init(kind: .confirmedReference, id: entry.id, shotID: nil) }
        return passages.first { isNamed(in: $0.text) }?.source
    }

    /// Every subject without a story source, once, in shot order.
    var open: [Open] {
        var seen = Set<String>()
        return draft.shots.flatMap { shot in
            shot.obligations.compactMap { obligation -> Open? in
                guard Self.needsEvidence(obligation.kind), !seen.contains(StoryNameMatcher.normalized(obligation.subject)),
                      source(for: obligation, shotID: shot.shotID) == nil else { return nil }
                let value = Open(shotID: shot.shotID, obligationID: obligation.id, subject: obligation.subject)
                seen.insert(value.key)
                return value
            }
        }
    }

    static func decision(for open: Open, in decisions: [StoryEvidenceV1.Decision]) -> StoryEvidenceV1.Decision? {
        decisions.last { $0.topic == .object && $0.subjectKey == open.key }
    }

    func rows(decisions: [StoryEvidenceV1.Decision]) -> [StoryEvidenceV1.Row] {
        draft.shots.flatMap { shot in
            shot.obligations.compactMap { obligation -> StoryEvidenceV1.Row? in
                guard Self.needsEvidence(obligation.kind) else { return nil }
                let open = Open(shotID: shot.shotID, obligationID: obligation.id, subject: obligation.subject)
                var found = source(for: obligation, shotID: shot.shotID)
                if found == nil, let decided = Self.decision(for: open, in: decisions), decided.answer == .keep {
                    found = decided.quote?.source ?? .init(kind: .userDecision, id: decided.obligationID, shotID: decided.shotID)
                }
                return found.map { .init(shotID: shot.shotID, obligationID: obligation.id, subject: obligation.subject, source: $0) }
            }
        }
    }

    /// The exact place of a quoted passage in the story, or nil when it is not there word for word.
    func quote(_ text: String, shotID: String) -> StoryEvidenceV1.Quote? {
        let wanted = Self.collapsed(text)
        guard wanted.count >= 3 else { return nil }
        let found = passages.filter { Self.isQuoted(wanted, in: $0.text) }
        return (found.first { $0.source.shotID == shotID } ?? found.first).map { .init(text: wanted, source: $0.source) }
    }

    /// Whole words only: "a hat" is no quote from "a hatch".
    static func isQuoted(_ passage: String, in text: String) -> Bool {
        let text = collapsed(text)
        func continuesWord(_ character: Swift.Character) -> Bool { character.isLetter || character.isNumber }
        var start = text.startIndex
        while let range = text.range(of: passage, range: start..<text.endIndex) {
            let isOpen = range.lowerBound == text.startIndex || !continuesWord(text[text.index(before: range.lowerBound)])
            let isClosed = range.upperBound == text.endIndex || !continuesWord(text[range.upperBound])
            if isOpen, isClosed { return true }
            start = text.index(after: range.lowerBound)
        }
        return false
    }

    static func collapsed(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    // MARK: - Approval

    /// Shot Planning approval: the user has decided about every subject the story does not name.
    static func requireDecided(dataRoot: URL, storyboard: StoryboardBundleSnapshot) throws {
        let context = try load(dataRoot: dataRoot, storyboard: storyboard)
        let open = context.open
        guard !open.isEmpty else { return }
        let decisions = try StoryEvidenceStore.load(projectID: context.projectID, dataRoot: dataRoot)?.decisions ?? []
        let undecided = open.filter { decision(for: $0, in: decisions) == nil }
        guard undecided.isEmpty else {
            throw GateBlocked("Not in the story and not decided by the user: \(list(undecided)). "
                + "Call write_shot_planning_draft with origin and storyEvidence for them, without shots; the host then asks the user.")
        }
        let removed = open.filter { decision(for: $0, in: decisions)?.answer == .leaveOut }
        guard removed.isEmpty else {
            throw GateBlocked("The user left these out of the film: \(list(removed)). "
                + "Remove their obligations and continuity appearances from Shot Planning.")
        }
    }

    static func list(_ items: [Open]) -> String {
        items.map { "\"\($0.subject)\" (shotID \($0.shotID), obligationID \($0.obligationID))" }.joined(separator: "; ")
    }
}
