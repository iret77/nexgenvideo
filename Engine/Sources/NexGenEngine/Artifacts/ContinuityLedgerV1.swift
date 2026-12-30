import Foundation

/// One named state of a recurring Bible element. `stateID` is the exact Bible entity whose approved sheet shows the
/// state: the element itself for its initial state, otherwise an identity variant of it.
public struct BibleEntityStateV1: Codable, Sendable, Equatable {
    public let stateID: String
    public let entityID: String
    public let description: String
    public let condition: String
    public let holderEntityID: String?

    private enum CodingKeys: String, CodingKey {
        case stateID = "state_id"
        case entityID = "entity_id"
        case description
        case condition
        case holderEntityID = "holder_entity_id"
    }

    public init(stateID: String, entityID: String, description: String, condition: String, holderEntityID: String? = nil) {
        self.stateID = stateID
        self.entityID = entityID
        self.description = description
        self.condition = condition
        self.holderEntityID = holderEntityID
    }
}

public struct BibleEntityStatesV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "bible-entity-states/v1"

    public let schema: String
    public let project: String
    public let revision: Int
    public let states: [BibleEntityStateV1]

    public init(schema: String = schemaVersion, project: String, revision: Int, states: [BibleEntityStateV1]) {
        self.schema = schema
        self.project = project
        self.revision = revision
        self.states = states
    }
}

public enum BibleEntityStateStoreV1 {
    public static func loadIfPresent(dataRoot: URL) throws -> BibleEntityStatesV1? {
        let url = PipelineLayout.url(PipelineLayout.bibleEntityStatesFile, in: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONArtifactStore(dataRoot: dataRoot).load(BibleEntityStatesV1.self, at: PipelineLayout.bibleEntityStatesFile)
    }

    public static func save(_ artifact: BibleEntityStatesV1, bible: Bible, variants: [BibleIdentityVariantV1], dataRoot: URL) throws {
        try validate(artifact, bible: bible, variants: variants)
        try JSONArtifactStore(dataRoot: dataRoot).save(artifact, to: PipelineLayout.bibleEntityStatesFile)
    }

    public static func validate(_ artifact: BibleEntityStatesV1, bible: Bible, variants: [BibleIdentityVariantV1]) throws {
        guard artifact.schema == BibleEntityStatesV1.schemaVersion, artifact.project == bible.project, artifact.revision > 0 else {
            throw GateBlocked("The Bible states belong to another project or an unsupported version.")
        }
        guard Set(artifact.states.map(\.stateID)).count == artifact.states.count else {
            throw GateBlocked("Each Bible state needs its own Bible entity as state_id.")
        }
        let families = ContinuityFamiliesV1(variants: variants)
        for state in artifact.states {
            guard bible.lookupId(state.entityID) != nil, families.root(of: state.entityID) == state.entityID else {
                throw GateBlocked("State \(state.stateID) names \(state.entityID), which is not a base entity of the Bible.")
            }
            guard bible.lookupId(state.stateID) != nil, families.root(of: state.stateID) == state.entityID else {
                throw GateBlocked("State \(state.stateID) must be \(state.entityID) itself or one of its identity_variants with its own sheets.")
            }
            guard !ContinuityText.isBlank(state.description), !ContinuityText.isBlank(state.condition) else {
                throw GateBlocked("State \(state.stateID) needs a description and a condition.")
            }
            if let holder = state.holderEntityID, !ContinuityLedgerValidatorV1.canHold(holder, family: state.entityID, bible: bible, families: families) {
                throw GateBlocked("State \(state.stateID) is held by \(holder), which is not a character, ensemble or location of the Bible.")
            }
        }
    }
}

/// Resolves every identity variant to the base entity it derives from.
public struct ContinuityFamiliesV1: Sendable, Equatable {
    private let bases: [String: String]

    public init(variants: [BibleIdentityVariantV1]) {
        bases = Dictionary(variants.map { ($0.variantEntityID, $0.baseEntityID) }, uniquingKeysWith: { first, _ in first })
    }

    public func root(of entityID: String) -> String {
        var current = entityID
        var seen = Set<String>()
        while let base = bases[current], seen.insert(current).inserted { current = base }
        return current
    }
}

/// What one storyboard moment or shot shows. `shows` is the state at its start; `ends` lists only what differs at
/// the end of a shot. Every difference to the predecessor or inside the shot names its causing story beat.
public struct ContinuityRowV1: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case character, ensemble, location, prop
    }

    public enum Holding: String, Codable, Sendable, CaseIterable {
        case held, worn, placed
    }

    public struct Appearance: Codable, Sendable, Equatable {
        public let kind: Kind
        /// The base Bible entity.
        public let entityID: String
        /// The exact Bible entity that shows the state; omitted for an element without states.
        public let stateID: String?
        public let holderEntityID: String?
        public let holding: Holding?

        public init(kind: Kind, entityID: String, stateID: String? = nil, holderEntityID: String? = nil, holding: Holding? = nil) {
            self.kind = kind
            self.entityID = entityID
            self.stateID = stateID
            self.holderEntityID = holderEntityID
            self.holding = holding
        }

        public var shownEntityID: String { stateID ?? entityID }
    }

    public enum Boundary: String, Codable, Sendable, CaseIterable {
        case start, end
    }

    /// One explained transition: into the start state, or inside the shot to its end state.
    public struct Change: Codable, Sendable, Equatable {
        public let entityID: String
        public let causeBeatID: String
        public let reason: String
        /// Omitted means `start`.
        public let at: Boundary?

        public init(entityID: String, causeBeatID: String, reason: String, at: Boundary? = nil) {
            self.entityID = entityID
            self.causeBeatID = causeBeatID
            self.reason = reason
            self.at = at
        }

        public var boundary: Boundary { at ?? .start }
    }

    public let targetID: String
    public let shows: [Appearance]
    public let changes: [Change]
    public let ends: [Appearance]

    public init(targetID: String, shows: [Appearance], changes: [Change] = [], ends: [Appearance] = []) {
        self.targetID = targetID
        self.shows = shows
        self.changes = changes
        self.ends = ends
    }

    private enum CodingKeys: String, CodingKey { case targetID, shows, changes, ends }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        targetID = try values.decode(String.self, forKey: .targetID)
        shows = try values.decode([Appearance].self, forKey: .shows)
        changes = try values.decodeIfPresent([Change].self, forKey: .changes) ?? []
        ends = try values.decodeIfPresent([Appearance].self, forKey: .ends) ?? []
    }

    /// Empty lists stay out of the stored row, so a moment never carries shot-only fields.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(targetID, forKey: .targetID)
        try values.encode(shows, forKey: .shows)
        if !changes.isEmpty { try values.encode(changes, forKey: .changes) }
        if !ends.isEmpty { try values.encode(ends, forKey: .ends) }
    }

    /// The appearances at the end: `ends` replaces the start state of the same element.
    public var closing: [Appearance] {
        let changed = Set(ends.map(\.entityID))
        return shows.filter { !changed.contains($0.entityID) } + ends
    }

    public func appearances(role: String?) -> [Appearance] { role == "end" ? closing : shows }
}

public struct ContinuityLedgerV1: Codable, Sendable, Equatable {
    public enum Scope: String, Codable, Sendable { case storyboard, shotPlanning }

    public static let schemaVersion = "continuity-ledger/v1"
    public static let artifactRole = "core.continuity-ledger"
    /// Shot Planning obligations derived from a row; their subject is the exact Bible entity ID.
    public static let obligationPrefix = "continuity."

    public let schema: String
    public let projectID: String
    public let revision: Int
    public let scope: Scope
    public let rows: [ContinuityRowV1]

    public init(schema: String = schemaVersion, projectID: String, revision: Int, scope: Scope, rows: [ContinuityRowV1]) {
        self.schema = schema
        self.projectID = projectID
        self.revision = revision
        self.scope = scope
        self.rows = rows
    }

    public static func versionPath(_ scope: Scope, revision: Int) -> String {
        switch scope {
        case .storyboard: "storyboard/continuity-v\(revision).v1.json"
        case .shotPlanning: "shot-planning/continuity-v\(revision).v1.json"
        }
    }

    /// Structure only; the Bible may be written after the rows, so it is checked before generation.
    public func validate(targetIDs: Set<String>) throws {
        try collect(targetIDs: targetIDs).throwFirst()
    }

    /// Every rule the rows break, in the order `validate` checks them.
    public func violations(targetIDs: Set<String>) -> [PlanningViolationV1] { collect(targetIDs: targetIDs).violations }

    private func collect(targetIDs: Set<String>) -> PlanningViolationCollector {
        var found = PlanningViolationCollector()
        found.require(schema == Self.schemaVersion && revision > 0, "continuity.schema", "The continuity rows have another schema version.")
        found.text(projectID, "continuity.projectID", "The project of the continuity rows")
        found.unique(rows.map(\.targetID), "continuity.targetIDs", "The targetID values in continuity")
        for row in rows {
            let name = "Continuity row \(PlanningViolationCollector.quoted(row.targetID))"
            found.require(targetIDs.contains(row.targetID), "continuity.unknownTarget.\(row.targetID)",
                          "\(name): targetID names no \(scope == .storyboard ? "moment" : "shot") of this plan.")
            found.require(scope == .shotPlanning || (row.ends.isEmpty && row.changes.allSatisfy { $0.boundary == .start }), "continuity.momentEnds",
                          "\(name): ends and changes at the end belong to Shot Planning; a moment has neither.")
            for list in [row.shows, row.ends] {
                found.unique(list.map(\.entityID), "continuity.entityIDs", "\(name): the entityID values of one list")
                for appearance in list {
                    let label = "\(name), \(PlanningViolationCollector.quoted(appearance.entityID))"
                    for id in [appearance.entityID, appearance.stateID, appearance.holderEntityID].compactMap({ $0 }) {
                        found.identifier(id, "continuity.entityID", "\(label): an entity, state or holder ID")
                    }
                    found.require((appearance.holderEntityID == nil) == (appearance.holding == nil), "continuity.holding",
                                  "\(label): holderEntityID and holding belong together; one of them is missing.")
                    found.require(appearance.holderEntityID == nil || appearance.kind == .prop, "continuity.holderKind",
                                  "\(label) is a \(appearance.kind.rawValue) with a holder; only a prop has one.")
                }
            }
            found.unique(row.changes.map { $0.entityID + "@" + $0.boundary.rawValue }, "continuity.changes", "\(name): the changes (entity@boundary)")
            for change in row.changes {
                let label = "\(name), change of \(PlanningViolationCollector.quoted(change.entityID))"
                found.text(change.causeBeatID, "continuity.causeBeatID", "\(label): causeBeatID")
                found.text(change.reason, "continuity.changeReason", "\(label): reason")
            }
        }
        return found
    }
}

/// One moment or shot in story order with the beats that become visible in it.
public struct ContinuitySlotV1: Sendable, Equatable {
    public let targetID: String
    public let shotID: String
    public let sceneID: String
    public let beatIDs: [String]

    public init(targetID: String, shotID: String, sceneID: String, beatIDs: [String]) {
        self.targetID = targetID
        self.shotID = shotID
        self.sceneID = sceneID
        self.beatIDs = beatIDs
    }
}

public struct ContinuityDeficitV1: Codable, Sendable, Equatable {
    public enum Code: String, Codable, Sendable {
        case missingRow, unknownEntity, wrongKind, stateNotNamed, unknownState, missingStateSheet, missingAnchor
        case unknownHolder, holderDiffersFromState, stateChangeWithoutCause, holderChangeWithoutCause, causeNotVisible
        case storyboardMismatch, planMismatch
    }

    public let code: Code
    public let targetID: String
    public let entityID: String?
    public let detail: String

    public init(code: Code, targetID: String, entityID: String?, detail: String) {
        self.code = code
        self.targetID = targetID
        self.entityID = entityID
        self.detail = detail
    }
}

/// The Bible side of the ledger. Storyboard and Shot Planning are approved before the Bible exists: until then
/// `bible` is nil and only the rows themselves are compared.
public struct ContinuityCanonV1: Sendable, Equatable {
    public let bible: Bible?
    public let families: ContinuityFamiliesV1
    public let states: [String: BibleEntityStateV1]
    private let familiesWithStates: Set<String>

    public init(bible: Bible?, variants: [BibleIdentityVariantV1] = [], states: [BibleEntityStateV1] = []) {
        self.bible = bible
        families = ContinuityFamiliesV1(variants: variants)
        self.states = Dictionary(states.map { ($0.stateID, $0) }, uniquingKeysWith: { first, _ in first })
        familiesWithStates = Set(states.map(\.entityID))
    }

    public func declaresStates(_ entityID: String) -> Bool { familiesWithStates.contains(entityID) }

    /// The holder at this appearance: the row's own, otherwise the one the state declares.
    public func holder(of appearance: ContinuityRowV1.Appearance) -> String? {
        appearance.holderEntityID ?? appearance.stateID.flatMap { states[$0]?.holderEntityID }
    }

    /// How the holder has the element; an omitted holding of a held element means `held`, as the prompt text says.
    public func holding(of appearance: ContinuityRowV1.Appearance) -> ContinuityRowV1.Holding? {
        holder(of: appearance) == nil ? appearance.holding : appearance.holding ?? .held
    }

    public func sheets(of entityID: String) -> [String: String] {
        switch bible?.lookupId(entityID) {
        case .character(let item)?: item.sheets
        case .ensemble(let item)?: item.sheets
        case .prop(let item)?: item.sheets
        case .location(let item)?: item.sheets
        case nil: [:]
        }
    }

    public func referenceImages(of entityID: String) -> [String] {
        switch bible?.lookupId(entityID) {
        case .character(let item)?: item.referenceImages
        case .ensemble(let item)?: item.referenceImages
        case .prop(let item)?: item.referenceImages
        case .location(let item)?: item.referenceImages
        case nil: []
        }
    }

    public func name(of entityID: String) -> String {
        switch bible?.lookupId(entityID) {
        case .character(let item)?: item.name
        case .ensemble(let item)?: item.name
        case .prop(let item)?: item.name
        case .location(let item)?: item.name
        case nil: entityID
        }
    }

    public func kind(of entityID: String) -> ContinuityRowV1.Kind? {
        switch bible?.lookupId(entityID) {
        case .character?: .character
        case .ensemble?: .ensemble
        case .prop?: .prop
        case .location?: .location
        case nil: nil
        }
    }

    /// A state is proven only by its own sheet; an element without states may use any approved anchor.
    public func requiresStateSheet(_ appearance: ContinuityRowV1.Appearance) -> Bool { appearance.stateID != nil }

    /// The one image that anchors this appearance: a neutral overview view first, otherwise the first view by name.
    public func anchor(of appearance: ContinuityRowV1.Appearance) -> (viewID: String, path: String)? {
        let sheets = sheets(of: appearance.shownEntityID)
        for view in ["front", "wide", "group_wide"] {
            if let path = sheets[view] { return (view, path) }
        }
        if let first = sheets.min(by: { $0.key < $1.key }) { return (first.key, first.value) }
        guard !requiresStateSheet(appearance), let path = referenceImages(of: appearance.shownEntityID).first else { return nil }
        return ("reference", path)
    }
}

public enum ContinuityLedgerValidatorV1 {
    static func canHold(_ holderID: String, family: String, bible: Bible?, families: ContinuityFamiliesV1) -> Bool {
        guard families.root(of: holderID) != family else { return false }
        switch bible?.lookupId(holderID) {
        case .character?, .ensemble?, .location?: return true
        case .prop?, nil: return false
        }
    }

    /// Everything that keeps `targetID` from being generated. `sequence` is the story order; an empty result means
    /// the row matches the Bible and explains every difference to its predecessors.
    public static func deficits(targetID: String, rows: [ContinuityRowV1], sequence: [ContinuitySlotV1],
                                canon: ContinuityCanonV1) -> [ContinuityDeficitV1] {
        let byTarget = Dictionary(rows.map { ($0.targetID, $0) }, uniquingKeysWith: { first, _ in first })
        guard let row = byTarget[targetID] else {
            return [.init(code: .missingRow, targetID: targetID, entityID: nil,
                detail: "\(targetID) has no continuity row. Name every character, location and prop it shows, with prop state and holder; an empty list states that it shows none.")]
        }
        var out: [ContinuityDeficitV1] = []
        if canon.bible != nil {
            for appearance in row.shows + row.ends { out += canonDeficits(appearance, targetID: targetID, canon: canon) }
        }
        let index = sequence.firstIndex { $0.targetID == targetID }
        let opened = Set(row.shows.map(\.entityID))
        for appearance in row.shows + row.ends.filter({ !opened.contains($0.entityID) }) {
            guard let index, let prior = predecessor(of: appearance.entityID, before: index, rows: byTarget, sequence: sequence) else { continue }
            // An element first shown at the end enters there; a cause named at the start still explains it.
            let entry: [ContinuityRowV1.Boundary] = opened.contains(appearance.entityID) ? [.start] : [.end, .start]
            out += changeDeficits(from: prior.appearance, to: appearance, row: row, boundaries: entry,
                visible: sequence[prior.index...index].flatMap(\.beatIDs), place: "since \(prior.targetID)", canon: canon)
        }
        for appearance in row.ends {
            guard let start = row.shows.first(where: { $0.entityID == appearance.entityID }) else { continue }
            out += changeDeficits(from: start, to: appearance, row: row, boundaries: [.end],
                visible: index.map { sequence[$0].beatIDs } ?? [], place: "inside \(targetID)", canon: canon)
        }
        var unique: [ContinuityDeficitV1] = []
        for deficit in out where !unique.contains(deficit) { unique.append(deficit) }
        return unique
    }

    /// The last earlier appearance of the element, at the end of that moment or shot.
    static func predecessor(of entityID: String, before index: Int, rows: [String: ContinuityRowV1],
                            sequence: [ContinuitySlotV1]) -> (index: Int, targetID: String, appearance: ContinuityRowV1.Appearance)? {
        for earlier in sequence[..<index].indices.reversed() {
            let targetID = sequence[earlier].targetID
            if let appearance = rows[targetID]?.closing.first(where: { $0.entityID == entityID }) {
                return (earlier, targetID, appearance)
            }
        }
        return nil
    }

    /// The earlier moment or shot this one continues: same scene or location with a shared element first, then a prop
    /// carried in the same state, then the same scene or location. The nearest one wins within a rank.
    public static func continuedTarget(targetID: String, rows: [ContinuityRowV1], sequence: [ContinuitySlotV1],
                                       canon: ContinuityCanonV1) -> (targetID: String, sharedEntityIDs: [String])? {
        let byTarget = Dictionary(rows.map { ($0.targetID, $0) }, uniquingKeysWith: { first, _ in first })
        guard let index = sequence.firstIndex(where: { $0.targetID == targetID }), let row = byTarget[targetID] else { return nil }
        let locations = Set(row.shows.filter { $0.kind == .location }.map(\.entityID))
        let subjects = row.shows.filter { $0.kind != .location }
        var best: (rank: Int, targetID: String, shared: [String])?
        for earlier in sequence[..<index].reversed() {
            guard let prior = byTarget[earlier.targetID] else { continue }
            let before = prior.closing
            let shared = subjects.filter { subject in before.contains { $0.entityID == subject.entityID } }
            let carried = subjects.contains { subject in
                subject.kind == .prop && before.contains { $0.entityID == subject.entityID && $0.shownEntityID == subject.shownEntityID }
            }
            let setting = locations.isEmpty
                ? earlier.sceneID == sequence[index].sceneID
                : before.contains { $0.kind == .location && locations.contains($0.entityID) }
            let rank = setting && !shared.isEmpty ? 3 : carried ? 2 : setting ? 1 : 0
            guard rank > 0, rank > (best?.rank ?? 0) else { continue }
            best = (rank, earlier.targetID, shared.map(\.shownEntityID))
            if rank == 3 { break }
        }
        return best.map { ($0.targetID, $0.shared) }
    }

    /// The shot row must open and close as the storyboard moments of that shot do.
    public static func storyboardDeficits(shot row: ContinuityRowV1, moments: [ContinuityRowV1], canon: ContinuityCanonV1) -> [ContinuityDeficitV1] {
        var order: [String] = []
        for moment in moments { for item in moment.shows where !order.contains(item.entityID) { order.append(item.entityID) } }
        return order.compactMap { entityID -> ContinuityDeficitV1? in
            let shown = moments.compactMap { $0.shows.first { $0.entityID == entityID } }
            guard let first = shown.first, let last = shown.last else { return nil }
            let opening = row.shows.first { $0.entityID == entityID }
            guard let closing = row.closing.first(where: { $0.entityID == entityID }) else {
                return .init(code: .storyboardMismatch, targetID: row.targetID, entityID: entityID,
                    detail: "\(row.targetID) does not name \(entityID), which its Storyboard moments show.")
            }
            guard same(opening ?? closing, first, canon: canon), same(closing, last, canon: canon) else {
                return .init(code: .storyboardMismatch, targetID: row.targetID, entityID: entityID,
                    detail: "\(row.targetID) shows \(entityID) as \(describe(closing, canon: canon)), but its Storyboard moments show it as \(describe(last, canon: canon)).")
            }
            return nil
        }
    }

    private static func same(_ left: ContinuityRowV1.Appearance, _ right: ContinuityRowV1.Appearance, canon: ContinuityCanonV1) -> Bool {
        left.shownEntityID == right.shownEntityID && !holderDiffers(left, right, canon: canon)
    }

    /// Without a Bible an omitted holder may still come from the state it declares later, so only two named holders differ.
    private static func holderDiffers(_ left: ContinuityRowV1.Appearance, _ right: ContinuityRowV1.Appearance, canon: ContinuityCanonV1) -> Bool {
        guard left.kind == .prop else { return false }
        let first = canon.holder(of: left).map(canon.families.root), second = canon.holder(of: right).map(canon.families.root)
        if let before = canon.holding(of: left), let after = canon.holding(of: right), before != after { return true }
        return first != second && (canon.bible != nil || (first != nil && second != nil))
    }

    private static func describe(_ value: ContinuityRowV1.Appearance, canon: ContinuityCanonV1) -> String {
        value.shownEntityID + (canon.holder(of: value).map { " held by \($0)" } ?? "")
    }

    /// The props of the Bible whose declared states lack the initial one, whether or not a row shows them.
    public static func initialStateDeficits(canon: ContinuityCanonV1) -> [ContinuityDeficitV1] {
        (canon.bible?.props ?? []).map(\.id).filter { lacksInitialState($0, canon: canon) }.map { id in
            .init(code: .unknownState, targetID: id, entityID: id, detail: missingInitialState(id))
        }
    }

    private static func lacksInitialState(_ propID: String, canon: ContinuityCanonV1) -> Bool {
        canon.declaresStates(propID) && canon.states[propID] == nil
    }

    private static func missingInitialState(_ propID: String) -> String {
        "the initial state of \(propID) is missing in entity_states. Declare \(propID) itself as a state with description and condition."
    }

    private static func canonDeficits(_ value: ContinuityRowV1.Appearance, targetID: String, canon: ContinuityCanonV1) -> [ContinuityDeficitV1] {
        func deficit(_ code: ContinuityDeficitV1.Code, _ detail: String) -> ContinuityDeficitV1 {
            .init(code: code, targetID: targetID, entityID: value.entityID, detail: targetID + ": " + detail)
        }
        guard let kind = canon.kind(of: value.entityID), canon.families.root(of: value.entityID) == value.entityID else {
            return [deficit(.unknownEntity, "\(value.entityID) is not a base entity of the Bible.")]
        }
        guard kind == value.kind else { return [deficit(.wrongKind, "\(value.entityID) is a \(kind.rawValue) in the Bible, not a \(value.kind.rawValue).")] }
        var out: [ContinuityDeficitV1] = []
        if let stateID = value.stateID {
            guard canon.kind(of: stateID) != nil, canon.families.root(of: stateID) == value.entityID,
                  value.kind != .prop && !canon.declaresStates(value.entityID) || canon.states[stateID] != nil else {
                return [deficit(.unknownState, "the Bible has no state \(stateID) of \(value.entityID). Add it as an identity variant with its own sheet and, for a prop, to entity_states.")]
            }
        } else if canon.declaresStates(value.entityID) {
            out.append(deficit(.stateNotNamed, "\(value.entityID) has several states in the Bible. Name the exact state it shows."))
        }
        if value.kind == .prop, lacksInitialState(value.entityID, canon: canon) {
            out.append(deficit(.unknownState, missingInitialState(value.entityID)))
        }
        if canon.anchor(of: value) == nil {
            out.append(canon.requiresStateSheet(value)
                ? deficit(.missingStateSheet, "state \(value.shownEntityID) of \(value.entityID) has no approved state sheet in the Bible.")
                : deficit(.missingAnchor, "\(value.entityID) has no approved sheet or reference image in the Bible."))
        }
        if let holder = canon.holder(of: value),
           !canHold(holder, family: value.entityID, bible: canon.bible, families: canon.families) {
            out.append(deficit(.unknownHolder, "\(holder) cannot hold \(value.entityID); name a character, ensemble or location of the Bible."))
        }
        if let declared = value.stateID.flatMap({ canon.states[$0]?.holderEntityID }), let named = value.holderEntityID,
           canon.families.root(of: declared) != canon.families.root(of: named) {
            out.append(deficit(.holderDiffersFromState, "state \(value.shownEntityID) is held by \(declared) in the Bible, but the row names \(named)."))
        }
        return out
    }

    private static func changeDeficits(from before: ContinuityRowV1.Appearance, to after: ContinuityRowV1.Appearance, row: ContinuityRowV1,
                                       boundaries: [ContinuityRowV1.Boundary], visible: [String], place: String, canon: ContinuityCanonV1) -> [ContinuityDeficitV1] {
        let stateChanged = before.shownEntityID != after.shownEntityID
        let holderChanged = holderDiffers(before, after, canon: canon)
        guard stateChanged || holderChanged else { return [] }
        let id = after.entityID
        let boundary = boundaries[0]
        if let change = boundaries.lazy.compactMap({ at in row.changes.first { $0.entityID == id && $0.boundary == at } }).first {
            guard !visible.contains(change.causeBeatID) else { return [] }
            return [.init(code: .causeNotVisible, targetID: row.targetID, entityID: id,
                detail: "\(row.targetID): beat \(change.causeBeatID) does not become visible \(place), so it cannot cause the change of \(id).")]
        }
        var out: [ContinuityDeficitV1] = []
        if stateChanged {
            out.append(.init(code: .stateChangeWithoutCause, targetID: row.targetID, entityID: id,
                detail: "\(row.targetID): \(id) changes from \(before.shownEntityID) to \(after.shownEntityID) \(place) without a causing beat (changes, at \(boundary.rawValue))."))
        }
        if holderChanged {
            let from = canon.holder(of: before), to = canon.holder(of: after)
            let change = from.map(canon.families.root) == to.map(canon.families.root)
                ? "\(id) changes from \(canon.holding(of: before)?.rawValue ?? "not held") to \(canon.holding(of: after)?.rawValue ?? "not held")"
                    + (to.map { " with the same holder \($0)" } ?? "")
                : "the holder of \(id) changes from \(from ?? "nobody") to \(to ?? "nobody")"
            out.append(.init(code: .holderChangeWithoutCause, targetID: row.targetID, entityID: id,
                detail: "\(row.targetID): \(change) \(place) without a causing beat (changes, at \(boundary.rawValue))."))
        }
        return out
    }
}

/// The continuity state as one still-safe sentence per element, for prompts.
public enum ContinuityTextV1 {
    public static func lines(_ appearances: [ContinuityRowV1.Appearance], canon: ContinuityCanonV1) -> [String] {
        appearances.compactMap { value -> String? in
            let state = value.stateID.flatMap { canon.states[$0] }
            let holder = canon.holder(of: value)
            guard state != nil || holder != nil || value.shownEntityID != value.entityID else { return nil }
            var line = canon.name(of: value.shownEntityID)
            if let state {
                line += ": " + ContinuityText.trimmed(state.description) + "; condition: " + ContinuityText.trimmed(state.condition)
            }
            if let holder {
                let name = canon.name(of: holder)
                switch canon.holding(of: value) ?? .held {
                case .held: line += "; held by \(name)"
                case .worn: line += "; worn by \(name)"
                case .placed: line += "; placed at \(name)"
                }
            }
            return line + "."
        }
    }
}

enum ContinuityText {
    static func isBlank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".;")))
    }
}
