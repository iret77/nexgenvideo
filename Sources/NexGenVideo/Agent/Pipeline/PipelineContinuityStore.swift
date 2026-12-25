import Foundation
import NexGenEngine

extension HostWorkflowKey {
    /// Music Video 0.6.0 was published without continuity rows; its projects are not held to them.
    var requiresContinuityLedger: Bool { isProductionV2 && !isSupersededMusicvideo }
}

/// What one Storyboard moment or shot must stay consistent with.
struct PipelineContinuityRequirements: Sendable, Equatable {
    struct Subject: Sendable, Equatable {
        let kind: ContinuityRowV1.Kind
        /// The base Bible entity.
        let entityID: String
        /// The exact Bible entity whose sheet is referenced; equals `entityID` for an element without states.
        let shownEntityID: String
        let holderEntityID: String?
        let isStateSheet: Bool
        let viewID: String
        let path: String
        let sha256: String
    }

    struct Predecessor: Sendable, Equatable {
        let shotID: String
        /// Set when the target is a moment.
        let momentID: String?
        let sharedEntityIDs: [String]
        /// The predecessor moment's current sketch; nil until it exists.
        let sketch: StoryboardTimingV1.SketchAsset?
    }

    /// False for a project whose Storyboard or Shot Planning predates continuity rows; every other field is then empty.
    let isEnforced: Bool
    let stateText: String
    /// Characters and ensembles first, then the location, then props.
    let subjects: [Subject]
    let predecessor: Predecessor?
    /// Identifies what the row shows. A sketch made for another value shows an outdated state.
    var shownSHA256 = ""
    /// Set for a shot whose elements end in another state or with another holder.
    var endStateText = ""

    func directives(boundaryRole: String?) -> [String] {
        [stateText, boundaryRole == nil && !endStateText.isEmpty ? "At the end: " + endStateText : ""].filter { !$0.isEmpty }
    }

    static let notEnforced = Self(isEnforced: false, stateText: "", subjects: [], predecessor: nil)
}

enum PipelineContinuityStore {
    enum Target: Sendable, Equatable {
        case moment(String)
        case shot(String)

        var id: String {
            switch self { case .moment(let id), .shot(let id): id }
        }
    }

    struct Context: Sendable {
        let board: StoryboardBundleSnapshot
        let moments: [ContinuityRowV1]?
        let shots: [ContinuityRowV1]?
        let canon: ContinuityCanonV1
        var obligations: [String: [ShotPlanningDraftV1.Obligation]] = [:]
        /// The shot each chained shot continues from.
        var predecessors: [String: String] = [:]
    }

    // MARK: - Requirements before a generation

    /// The continuity state text and reference subjects of a moment or shot. Throws the named deficits when a state
    /// sheet is missing or a difference to the predecessor is unexplained.
    static func requirements(for target: Target, dataRoot: URL) throws -> PipelineContinuityRequirements {
        try requirements(for: target, board: PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false), dataRoot: dataRoot)
    }

    static func requirements(for target: Target, board: StoryboardBundleSnapshot, dataRoot: URL,
                             frameRole: String? = nil) throws -> PipelineContinuityRequirements {
        let context = try context(board: board, dataRoot: dataRoot)
        guard let rows = rows(target, in: context) else { return .notEnforced }
        guard context.canon.bible != nil else { throw GateBlocked("Save and approve the Bible before generating: continuity has no approved sheets yet.") }
        try refuse(deficits(target: target, context: context))
        guard let row = rows.first(where: { $0.targetID == target.id }) else { throw changed() }
        let shown = row.appearances(role: frameRole)
        let order: [ContinuityRowV1.Kind] = [.character, .ensemble, .location, .prop]
        let subjects = try order.flatMap { kind in
            try shown.filter { $0.kind == kind }.map { try subject($0, canon: context.canon, dataRoot: dataRoot) }
        }
        return .init(isEnforced: true, stateText: ContinuityTextV1.lines(shown, canon: context.canon).joined(separator: " "),
            subjects: subjects, predecessor: predecessor(of: target, rows: rows, context: context),
            shownSHA256: FileDigest.sha256(of: try PlanningWriterIO.json(shown)),
            endStateText: ContinuityTextV1.lines(row.ends, canon: context.canon).joined(separator: " "))
    }

    // MARK: - Approval checks

    /// Storyboard and Shot Planning approval: every moment or shot has its row and explains its changes.
    static func requireComplete(_ scope: ContinuityLedgerV1.Scope, dataRoot: URL) throws {
        let current = try context(board: PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false), dataRoot: dataRoot, canon: .init(bible: nil))
        if (scope == .storyboard ? current.moments : current.shots) == nil {
            // Approved before rows existed: the approval stands until the phase is reopened.
            let phase = scope == .storyboard ? "storyboard" : "shot_planning"
            let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
            if gates.get(phase).approved { return }
        }
        try refuse(allDeficits(scope, context: current))
    }

    /// The Bible follows these phases; an older one must not judge the plan it will be written for.
    static func plannedDeficits(_ scope: ContinuityLedgerV1.Scope, board: StoryboardBundleSnapshot, dataRoot: URL) throws -> [ContinuityDeficitV1] {
        let current = try context(board: board, dataRoot: dataRoot, canon: .init(bible: nil))
        return allDeficits(scope, context: current)
    }

    /// Bible approval: the Bible holds every entity, state, state sheet and holder the approved rows name.
    static func requireBibleCoverage(dataRoot: URL) throws {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
        let context = try context(board: board, dataRoot: dataRoot)
        var found: [ContinuityDeficitV1] = []
        if context.moments != nil { found += allDeficits(.storyboard, context: context) }
        if context.shots != nil { found += allDeficits(.shotPlanning, context: context) }
        try refuse(found)
    }

    /// Shot List: each boundary names every element and state the shot's continuity row shows there and nothing else, and
    /// blocking places the shown characters and ensembles. A left-out holder is named as the holder of its prop.
    static func requirePlanAgreement(shots: [ExecutionShotV1], board: StoryboardBundleSnapshot, dataRoot: URL) throws {
        let context = try context(board: board, dataRoot: dataRoot)
        guard let rows = context.shots else { return }
        try refuse(shots.flatMap { planDeficits(shot: $0, rows: rows, canon: context.canon) })
    }

    static func planDeficits(shot: ExecutionShotV1, rows: [ContinuityRowV1], canon: ContinuityCanonV1) -> [ContinuityDeficitV1] {
        guard let row = rows.first(where: { $0.targetID == shot.id }) else { return [] }
        func deficit(_ id: String, _ detail: String) -> ContinuityDeficitV1 {
            .init(code: .planMismatch, targetID: shot.id, entityID: id, detail: "\(shot.id): " + detail)
        }
        func names(_ ids: [String]) -> String { ids.isEmpty ? "nothing" : ids.map(canon.name(of:)).joined(separator: ", ") }
        let blocked = shot.blocking.map(\.entityID)
        var out: [ContinuityDeficitV1] = []
        for (place, field, ids, shown) in [("start", "start_state", shot.startState.entityStateIDs, row.shows),
                                           ("end", "end_state", shot.endState.entityStateIDs, row.closing)] {
            let exact = shown.map(\.shownEntityID)
            for id in ids where !exact.contains(id) {
                out.append(canon.kind(of: id) == nil
                    ? deficit(id, "\(field) names \(id), which is no element or state of the Bible. Name the exact elements Shot Planning shows.")
                    : deficit(id, "\(field) names \(canon.name(of: id)), but Shot Planning shows \(names(exact)) at the \(place). Use the exact element or state."))
            }
            for id in exact where !ids.contains(id) {
                let held = shown.filter { $0.kind == .prop && canon.holder(of: $0).map(canon.families.root) == canon.families.root(of: id) }
                out.append(deficit(id, held.isEmpty
                    ? "\(field) leaves out \(canon.name(of: id)), which Shot Planning shows at the \(place)."
                    : "\(field) leaves out \(canon.name(of: id)), who holds \(names(held.map(\.shownEntityID))) at the \(place) in Shot Planning."))
            }
        }
        let shown = (row.shows + row.ends).map(\.shownEntityID)
        for id in blocked where !shown.contains(id) {
            out.append(canon.kind(of: id) == nil
                ? deficit(id, "blocking places \(id), which is no element or state of the Bible. Name the exact elements Shot Planning shows.")
                : deficit(id, "blocking places \(canon.name(of: id)), but Shot Planning shows \(names(shown)). Use the exact element or state."))
        }
        var placed = Set<String>()
        for item in row.shows + row.ends where [.character, .ensemble].contains(item.kind) && !blocked.contains(item.shownEntityID) {
            guard placed.insert(item.shownEntityID).inserted else { continue }
            out.append(deficit(item.shownEntityID, "blocking does not place \(canon.name(of: item.shownEntityID)), whom Shot Planning shows."))
        }
        var unique: [ContinuityDeficitV1] = []
        for value in out where !unique.contains(value) { unique.append(value) }
        return unique
    }

    static func deficits(target: Target, context: Context) -> [ContinuityDeficitV1] {
        guard let rows = rows(target, in: context) else { return [] }
        let timing = context.board.timing
        // Multicam shots run at the same time, so none of them precedes another.
        var sequence = self.sequence(target, board: context.board)
        if case .shot = target, timing.mode == .multicam { sequence = sequence.filter { $0.targetID == target.id } }
        var out = ContinuityLedgerValidatorV1.deficits(targetID: target.id, rows: rows, sequence: sequence, canon: context.canon)
        if case .shot(let id) = target, let row = rows.first(where: { $0.targetID == id }), let moments = context.moments,
           let shot = timing.shots.first(where: { $0.id == id }) {
            out += ContinuityLedgerValidatorV1.storyboardDeficits(shot: row,
                moments: shot.moments.compactMap { moment in moments.first { $0.targetID == moment.id } }, canon: context.canon)
        }
        if case .shot(let id) = target, let predecessor = context.predecessors[id] {
            // The take starts from this shot's last frame, whatever plays in between.
            let order = self.sequence(target, board: context.board)
            let chained = [predecessor, id].compactMap { item in order.first { $0.targetID == item } }
            let known = out
            out += ContinuityLedgerValidatorV1.deficits(targetID: id, rows: rows, sequence: chained, canon: context.canon).filter { !known.contains($0) }
        }
        if case .shot(let id) = target, let row = rows.first(where: { $0.targetID == id }) {
            out += obligationDeficits(row: row, obligations: context.obligations[id] ?? [])
        }
        return out
    }

    /// A reference to the base entity contradicts a row that shows only a derived state of it.
    static func obligationDeficits(row: ContinuityRowV1, obligations: [ShotPlanningDraftV1.Obligation]) -> [ContinuityDeficitV1] {
        let shown = row.shows + row.ends
        return obligations.filter { [.characterIdentity, .prop].contains($0.kind) }.compactMap { obligation -> ContinuityDeficitV1? in
            let subject = ProductionIdentifierNormalizerV1.canonical(obligation.subject)
            let states = shown.filter { ProductionIdentifierNormalizerV1.canonical($0.entityID) == subject }.map(\.shownEntityID)
            guard let first = states.first, !states.contains(where: { ProductionIdentifierNormalizerV1.canonical($0) == subject }) else { return nil }
            return .init(code: .planMismatch, targetID: row.targetID, entityID: obligation.subject,
                detail: "\(row.targetID): obligation \(obligation.id) asks for \(obligation.subject), but the row shows it only as \(first). Name the exact entity.")
        }
    }

    static func allDeficits(_ scope: ContinuityLedgerV1.Scope, context: Context) -> [ContinuityDeficitV1] {
        let targets = targets(scope, board: context.board)
        guard (scope == .storyboard ? context.moments : context.shots) != nil else {
            return targets.map { .init(code: .missingRow, targetID: $0.id, entityID: nil, detail: "\($0.id) has no continuity row.") }
        }
        return targets.flatMap { deficits(target: $0, context: context) }
    }

    // MARK: - Rows in the planning artifacts

    static func rows(in header: PlanningArtifactHeaderV1, scope: ContinuityLedgerV1.Scope, targetIDs: Set<String>, dataRoot: URL) throws -> [ContinuityRowV1]? {
        guard let reference = header.inputs.first(where: {
            $0.role == ContinuityLedgerV1.artifactRole && $0.path == ContinuityLedgerV1.versionPath(scope, revision: header.revision)
        }) else { return nil }
        _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot)
        let ledger = try PlanningWriterIO.read(ContinuityLedgerV1.self, at: reference.path, dataRoot: dataRoot)
        try ledger.validate(targetIDs: targetIDs)
        guard ledger.scope == scope, ledger.projectID == header.projectID, ledger.revision == header.revision else { throw changed() }
        return ledger.rows
    }

    static func storyboardRows(_ timing: StoryboardTimingV1, dataRoot: URL) throws -> [ContinuityRowV1]? {
        try rows(in: timing.header, scope: .storyboard, targetIDs: Set(timing.shots.flatMap(\.moments).map(\.id)), dataRoot: dataRoot)
    }

    static func shotRows(_ draft: ShotPlanningDraftV1, dataRoot: URL) throws -> [ContinuityRowV1]? {
        try rows(in: draft.header, scope: .shotPlanning, targetIDs: Set(draft.shots.map(\.shotID)), dataRoot: dataRoot)
    }

    /// A native edit reissues moment IDs when it splits, duplicates or reassigns a shot. A copied moment keeps the row
    /// of its origin; a moment added inside a shot carries on the state of the moment before it.
    static func carriedRows(_ rows: [ContinuityRowV1], origins: [String: String],
                            to shots: [StoryboardTimingV1.PlannedShot]) -> [ContinuityRowV1] {
        let known = Dictionary(rows.map { ($0.targetID, $0) }, uniquingKeysWith: { first, _ in first })
        return shots.flatMap { shot -> [ContinuityRowV1] in
            var carried: [ContinuityRowV1] = []
            for moment in shot.moments {
                if let row = known[moment.id] { carried.append(row) }
                else if let origin = origins[moment.id] {
                    if let row = known[origin] { carried.append(.init(targetID: moment.id, shows: row.shows, changes: row.changes)) }
                } else if let row = carried.last { carried.append(.init(targetID: moment.id, shows: row.shows)) }
            }
            return carried
        }
    }

    /// The rows of an earlier Storyboard revision for its restored shots, which keep their order but may have new IDs.
    static func restoredRows(_ desired: StoryboardTimingV1, as restored: StoryboardTimingV1, dataRoot: URL) throws -> [ContinuityRowV1]? {
        guard let rows = try storyboardRows(desired, dataRoot: dataRoot) else { return nil }
        let pairs = zip(restored.shots.flatMap(\.moments), desired.shots.flatMap(\.moments)).map { ($0.id, $1.id) }
        return carriedRows(rows, origins: Dictionary(pairs, uniquingKeysWith: { first, _ in first }), to: restored.shots)
    }

    /// A sketch proves the state it was made for. Changing what a moment shows needs a new sketch, never the old one.
    static func requireSketchesMatch(_ rows: [ContinuityRowV1], previous: [ContinuityRowV1]?, before: StoryboardTimingV1?,
                                     after: [StoryboardTimingV1.PlannedShot]) throws {
        guard let previous, let before else { return }
        let old = Dictionary(previous.map { ($0.targetID, $0.shows) }, uniquingKeysWith: { first, _ in first })
        let new = Dictionary(rows.map { ($0.targetID, $0.shows) }, uniquingKeysWith: { first, _ in first })
        let images = Dictionary(before.shots.flatMap(\.moments).compactMap { moment in moment.asset.map { (moment.id, $0.image.sha256) } },
            uniquingKeysWith: { first, _ in first })
        let stale = after.flatMap(\.moments).filter { moment in
            guard let image = moment.asset?.image.sha256, images[moment.id] == image, let earlier = old[moment.id] else { return false }
            return new[moment.id] != earlier
        }
        guard stale.isEmpty else {
            throw GateBlocked("Continuity: \(stale.map(\.id).joined(separator: ", ")) now shows other elements, states or holders than its sketch. "
                + "Omit the asset of that moment and make or attach a new sketch.")
        }
    }

    /// The ledger a revision publishes: the supplied rows, otherwise the earlier rows whose target still exists. A workflow
    /// published without the ledger stores none, so writing, approval and generation agree that its rows do not apply.
    static func ledgerFile(_ scope: ContinuityLedgerV1.Scope, supplied: [ContinuityRowV1]?, previous: [ContinuityRowV1]?,
                           targetIDs: [String], projectID: String, revision: Int, workflowKeepsLedger: Bool)
        throws -> (rows: [ContinuityRowV1], file: (path: String, bytes: Data), reference: CanonicalArtifactReferenceV1)? {
        guard workflowKeepsLedger else { return nil }
        let known = Set(targetIDs)
        let rows = supplied ?? (previous ?? []).filter { known.contains($0.targetID) }
        let ledger = ContinuityLedgerV1(projectID: projectID, revision: revision, scope: scope, rows: rows)
        try ledger.validate(targetIDs: known)
        let path = ContinuityLedgerV1.versionPath(scope, revision: revision)
        let bytes = try PlanningWriterIO.json(ledger)
        return (rows, (path, bytes), PlanningWriterIO.reference(path, id: "continuity-" + scope.rawValue,
            role: ContinuityLedgerV1.artifactRole, bytes: bytes))
    }

    // MARK: - Shot Planning obligations

    /// Every element a generated shot shows becomes a required obligation naming its exact Bible entity, so reference
    /// assignment and Bible approval cover the row. The draft's own obligations stay beside it, because only the derived one
    /// is bound to the exact entity. The holder stays in the row: it can differ between the boundaries of one shot.
    static func surfacingObligations(_ shots: [ShotPlanningDraftV1.ShotIntent], rows: [ContinuityRowV1]) -> [ShotPlanningDraftV1.ShotIntent] {
        shots.map { shot in
            let own = shot.obligations.filter { !$0.id.hasPrefix(ContinuityLedgerV1.obligationPrefix) }
            var derived: [ShotPlanningDraftV1.Obligation] = []
            if shot.sourceMode == .generated, shot.chainKind != .frameContinuation, let row = rows.first(where: { $0.targetID == shot.shotID }) {
                for item in row.shows + row.ends {
                    let id = ContinuityLedgerV1.obligationPrefix + item.shownEntityID
                    guard !derived.contains(where: { $0.id == id }) else { continue }
                    derived.append(.init(id: id, kind: obligationKind(item), subject: item.shownEntityID, requirement: obligationText(item), required: true))
                }
            }
            guard own + derived != shot.obligations else { return shot }
            return .init(shotID: shot.shotID, sourceMode: shot.sourceMode, source: shot.source, sourceObligationID: shot.sourceObligationID,
                camera: shot.camera, obligations: own + derived, chainKind: shot.chainKind, predecessorShotID: shot.predecessorShotID,
                narrativeBeat: shot.narrativeBeat, sourceInputRange: shot.sourceInputRange)
        }
    }

    private static func obligationKind(_ item: ContinuityRowV1.Appearance) -> ShotPlanningDraftV1.Obligation.Kind {
        guard item.shownEntityID == item.entityID else { return .stateVariant }
        switch item.kind {
        case .character, .ensemble: return .characterIdentity
        case .location: return .locationAppearance
        case .prop: return .prop
        }
    }

    private static func obligationText(_ item: ContinuityRowV1.Appearance) -> String {
        item.stateID == nil ? "Show \(item.entityID)." : "Show \(item.entityID) in state \(item.shownEntityID)."
    }

    // MARK: - Context

    static func context(board: StoryboardBundleSnapshot, dataRoot: URL, canon planned: ContinuityCanonV1? = nil) throws -> Context {
        // Rows an earlier build stored for a Music Video 0.6.0 project do not apply, as its writer no longer stores them.
        if case .bound(let binding) = ProjectPluginSettings.bindingResolution(projectURL: FrameInventory.projectHome(of: dataRoot)),
           binding.id == "musicvideo", binding.version == HostWorkflowKey.supersededMusicvideoV2Version {
            return Context(board: board, moments: nil, shots: nil, canon: try planned ?? canon(dataRoot: dataRoot))
        }
        let shots: [ContinuityRowV1]?
        var obligations: [String: [ShotPlanningDraftV1.Obligation]] = [:]
        var predecessors: [String: String] = [:]
        if FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(ShotPlanningDraftV1.currentPath).path) {
            let draft = try PlanningWriterIO.read(ShotPlanningDraftV1.self, at: ShotPlanningDraftV1.currentPath, dataRoot: dataRoot)
            // A draft for an earlier Storyboard revision says nothing about the current shots.
            let isCurrent = draft.storyboardRevision == board.timing.header.revision
            shots = isCurrent ? try shotRows(draft, dataRoot: dataRoot) : nil
            if isCurrent {
                obligations = Dictionary(draft.shots.map { ($0.shotID, $0.obligations) }, uniquingKeysWith: { first, _ in first })
                predecessors = Dictionary(draft.shots.compactMap { shot in shot.predecessorShotID.map { (shot.shotID, $0) } },
                    uniquingKeysWith: { first, _ in first })
            }
        } else { shots = nil }
        return Context(board: board, moments: try storyboardRows(board.timing, dataRoot: dataRoot), shots: shots,
            canon: try planned ?? canon(dataRoot: dataRoot), obligations: obligations, predecessors: predecessors)
    }

    static func canon(dataRoot: URL) throws -> ContinuityCanonV1 {
        guard let bible = try loadBible(dataRoot: dataRoot) else { return .init(bible: nil) }
        let variants = try BibleIdentityVariantStoreV1.loadIfPresent(dataRoot: dataRoot)?.variants ?? []
        let states = try BibleEntityStateStoreV1.loadIfPresent(dataRoot: dataRoot)
        if let states { try BibleEntityStateStoreV1.validate(states, bible: bible, variants: variants) }
        return .init(bible: bible, variants: variants, states: states?.states ?? [])
    }

    /// Moments or shots in story order with the beats their Storyboard steps bind.
    static func sequence(_ target: Target, board: StoryboardBundleSnapshot) -> [ContinuitySlotV1] {
        let steps = Dictionary(board.storyboard.steps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beats = Dictionary(board.causality.bindings.map { ($0.stepID, $0.beatIDs) }, uniquingKeysWith: { first, _ in first })
        func slot(_ id: String, _ shot: StoryboardTimingV1.PlannedShot) -> ContinuitySlotV1 {
            .init(targetID: id, shotID: shot.id, sceneID: steps[shot.primaryStepID]?.sceneID ?? "",
                beatIDs: shot.stepIDs.flatMap { beats[$0] ?? [] })
        }
        guard case .moment = target else { return board.timing.shots.map { slot($0.id, $0) } }
        let moments = board.timing.shots.enumerated().flatMap { index, shot in
            shot.moments.map { (time: shot.startTicks + $0.offsetTicks, index: index, slot: slot($0.id, shot)) }
        }
        return moments.sorted { $0.time == $1.time ? $0.index < $1.index : $0.time < $1.time }.map(\.slot)
    }

    private static func targets(_ scope: ContinuityLedgerV1.Scope, board: StoryboardBundleSnapshot) -> [Target] {
        switch scope {
        case .storyboard: board.timing.shots.flatMap(\.moments).map { .moment($0.id) }
        case .shotPlanning: board.timing.shots.map { .shot($0.id) }
        }
    }

    private static func rows(_ target: Target, in context: Context) -> [ContinuityRowV1]? {
        switch target {
        case .moment: context.moments
        case .shot: context.shots
        }
    }

    private static func subject(_ value: ContinuityRowV1.Appearance, canon: ContinuityCanonV1, dataRoot: URL) throws -> PipelineContinuityRequirements.Subject {
        guard let anchor = canon.anchor(of: value) else { throw changed() }
        let url = try ProjectLocalFile.resolve(anchor.path, dataRoot: dataRoot)
        return .init(kind: value.kind, entityID: value.entityID, shownEntityID: value.shownEntityID,
            holderEntityID: canon.holder(of: value), isStateSheet: canon.requiresStateSheet(value),
            viewID: anchor.viewID, path: anchor.path, sha256: try FileDigest.sha256(of: url))
    }

    private static func predecessor(of target: Target, rows: [ContinuityRowV1], context: Context) -> PipelineContinuityRequirements.Predecessor? {
        if case .shot = target, context.board.timing.mode == .multicam { return nil }
        let sequence = sequence(target, board: context.board)
        guard let found = ContinuityLedgerValidatorV1.continuedTarget(targetID: target.id, rows: rows, sequence: sequence, canon: context.canon),
              let slot = sequence.first(where: { $0.targetID == found.targetID }) else { return nil }
        guard case .moment = target else {
            return .init(shotID: slot.shotID, momentID: nil, sharedEntityIDs: found.sharedEntityIDs, sketch: nil)
        }
        let moment = context.board.timing.shots.flatMap(\.moments).first { $0.id == found.targetID }
        return .init(shotID: slot.shotID, momentID: found.targetID, sharedEntityIDs: found.sharedEntityIDs, sketch: moment?.asset)
    }

    private static func refuse(_ deficits: [ContinuityDeficitV1]) throws {
        guard !deficits.isEmpty else { return }
        throw GateBlocked("Continuity: " + deficits.map(\.detail).joined(separator: " "))
    }

    private static func changed() -> GateBlocked {
        GateBlocked("The continuity rows changed. Reload the current plan before generating.")
    }
}
