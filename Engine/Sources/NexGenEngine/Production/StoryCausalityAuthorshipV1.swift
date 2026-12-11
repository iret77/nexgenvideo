import Foundation

/// Who wrote a story beat. Skill 3.6.0 (rule 16, story-structures ch. 23g) binds the causal change
/// lint to the agent's own proposals; the director's own material is never blocked by it.
public enum StoryBeatAuthorV1: String, Codable, Sendable, CaseIterable {
    case director
    case agent
}

extension ProductionKnowledgeRevisionV1 {
    /// True when the story change lint binds only the agent's own proposals and the director's material
    /// gets one note instead of a block (skill 3.6.0 rule 16). Treatment revisions of such projects carry a
    /// `StoryCausalityAuthorshipV1` record next to their causality.
    public var bindsStoryLintToAgentProposals: Bool {
        self != .v3_1_1
    }
}

extension StoryCausalityDraftV1.ReviewQuestion {
    /// The item number in the 3.6.0 change lint (story-structures ch. 23g).
    public var changeLintItem: Int {
        switch self {
        case .thereforeBut: 1
        case .visibleCause: 2
        case .coincidenceDirection: 3
        case .endingTurn: 4
        case .plantPayoff: 5
        case .deletionRipple: 6
        case .sceneTurn: 7
        case .removalRewiring: 8
        }
    }

    /// Items 1, 2, 5, 6 and 8 guard against episodic drift: an agent proposal that fails one is fixed or
    /// dropped. Items 3, 4 and 7 are craft conventions: a failure is named for the director, not a block.
    public var blocksAgentProposal: Bool {
        switch self {
        case .thereforeBut, .visibleCause, .plantPayoff, .deletionRipple, .removalRewiring: true
        case .coincidenceDirection, .endingTurn, .sceneTurn: false
        }
    }
}

/// One gap found by the change lint.
public struct StoryChangeLintFindingV1: Codable, Sendable, Equatable, Hashable {
    public let item: StoryCausalityDraftV1.ReviewQuestion
    /// The beat the gap is on; nil for a concern the change review names for the whole change.
    public let beatID: String?
    /// Whose material carries the gap: the agent's proposal or the director's own material.
    public let responsible: StoryBeatAuthorV1
    public let detail: String

    public init(item: StoryCausalityDraftV1.ReviewQuestion, beatID: String?, responsible: StoryBeatAuthorV1, detail: String) {
        self.item = item
        self.beatID = beatID
        self.responsible = responsible
        self.detail = detail
    }

    /// Identifies the gap across revisions, so a note on the director's material is given only once.
    public var key: String { item.rawValue + ":" + (beatID ?? "change") }

    public var line: String {
        "Item \(item.changeLintItem) (\(item.rawValue))" + (beatID.map { " at \($0)" } ?? "") + ": " + detail
    }
}

/// The change lint result of one Treatment revision.
public struct StoryChangeLintReportV1: Codable, Sendable, Equatable {
    /// Agent-proposal gaps on items 1, 2, 5, 6 or 8. A stored record never has any: they block the write.
    public let blocking: [StoryChangeLintFindingV1]
    /// Agent-proposal gaps on items 3, 4 or 7, named in the proposal for the director to decide.
    public let namedForDirector: [StoryChangeLintFindingV1]
    /// Gaps in the director's own material reported for the first time. They never block.
    public let directorNotes: [StoryChangeLintFindingV1]
    /// Keys of director-material gaps already noted in an earlier revision; they are not repeated.
    public let acknowledgedNoteKeys: [String]

    public init(blocking: [StoryChangeLintFindingV1], namedForDirector: [StoryChangeLintFindingV1],
                directorNotes: [StoryChangeLintFindingV1], acknowledgedNoteKeys: [String]) {
        self.blocking = blocking
        self.namedForDirector = namedForDirector
        self.directorNotes = directorNotes
        self.acknowledgedNoteKeys = acknowledgedNoteKeys
    }

    public var blocks: Bool { !blocking.isEmpty }

    /// What the agent tells the director with the proposal: named craft conventions and first notes.
    public var directorMessage: [String] {
        namedForDirector.map { "Named for your decision — " + $0.line }
            + directorNotes.map { "Note on your material (shown once, never a block) — " + $0.line }
    }
}

/// The deterministic part of the 3.6.0 change lint, evaluated on the causality graph.
///
/// Items 1, 2, 6 and 8 apply to narrative and hybrid concepts; item 5 and the change review apply to
/// every concept. A change made by the director (Treatment origin `user_supplied` or `user_revision`) never blocks:
/// every gap becomes a note on the director's material, once. A change made by the agent is checked
/// beat by beat: gaps on the agent's own beats block on items 1, 2, 5, 6 and 8 and are named on items
/// 3, 4 and 7; gaps on the director's beats are notes; orphaning a beat by removing or altering its
/// cause (item 8) is the agent's change and blocks it, whoever wrote the orphaned beat.
public enum StoryChangeLintV1 {
    public static func evaluate(
        _ causality: TreatmentCausalityV2,
        authors: [String: StoryBeatAuthorV1],
        changeAuthor: StoryBeatAuthorV1,
        previous: TreatmentCausalityV2?,
        previouslyNotedKeys: Set<String>
    ) -> StoryChangeLintReportV1 {
        let beats = causality.beats
        let ids = beats.map(\.id)
        var graph: [String: Set<String>] = [:]
        for edge in causality.edges { graph[edge.cause, default: []].insert(edge.consequence) }
        for relation in causality.temporalRelations where relation.kind == .before {
            graph[relation.firstBeatID, default: []].insert(relation.secondBeatID)
        }
        let caused = Set(causality.edges.map(\.consequence))
        let causing = Set(causality.edges.map(\.cause))
        func responsible(_ beatID: String) -> StoryBeatAuthorV1 {
            changeAuthor == .director ? .director : (authors[beatID] ?? changeAuthor)
        }
        var gaps: [StoryChangeLintFindingV1] = []
        // The causal chain binds story concepts; performance, abstract and documentary concepts carry
        // no causal chain (the same scope StoryCausalityPlanV1 gives its cause/consequence rule).
        let causalConcept = causality.mode == .narrative || causality.mode == .hybrid
        if causalConcept, beats.count > 1 {
            for (index, beat) in beats.enumerated() where beat.causalException == nil {
                let who = responsible(beat.id)
                if !caused.contains(beat.id) && !causing.contains(beat.id) {
                    gaps.append(.init(item: .thereforeBut, beatID: beat.id, responsible: who,
                        detail: "No \"therefore\" or \"but\" connects this beat to any other beat; only \"and then\" fits."))
                }
                if index > 0, !caused.contains(beat.id) {
                    gaps.append(.init(item: .visibleCause, beatID: beat.id, responsible: who,
                        detail: "No prior on-screen event causes this beat; it is an episodic addition."))
                }
                if index + 1 < beats.count, !causing.contains(beat.id) {
                    gaps.append(.init(item: .deletionRipple, beatID: beat.id, responsible: who,
                        detail: "Deleting this beat would leave every later beat intact; it causes nothing."))
                }
            }
        }
        let elements = Dictionary(causality.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for beat in beats {
            let who = responsible(beat.id)
            for elementID in beat.elementIDs {
                guard let element = elements[elementID] else { continue }
                if element.introductionBeatID == beat.id {
                    let reason = element.noPayoffReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if element.payoffBeatIDs.isEmpty && reason.isEmpty {
                        gaps.append(.init(item: .plantPayoff, beatID: beat.id, responsible: who,
                            detail: "Plants \(element.id) but nothing pays it off."))
                    }
                } else if !reachable(beat.id, from: element.introductionBeatID, graph: graph) {
                    gaps.append(.init(item: .plantPayoff, beatID: beat.id, responsible: who,
                        detail: "Uses \(element.id), which no earlier beat plants."))
                }
            }
        }
        if causalConcept, let previous {
            let old = Dictionary(previous.beats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let new = Dictionary(beats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let changed = Set(old.keys.filter { new[$0] != old[$0] })
            for edge in previous.edges where changed.contains(edge.cause) {
                guard let consequence = new[edge.consequence], consequence.causalException == nil,
                      consequence.id != ids.first, !caused.contains(consequence.id) else { continue }
                gaps.append(.init(item: .removalRewiring, beatID: consequence.id, responsible: changeAuthor,
                    detail: "Its cause \(edge.cause) was removed or altered and nothing re-wires it; it is left orphaned."))
            }
        }
        for check in causality.changeReview.checks where check.verdict == .concern {
            gaps.append(.init(item: check.question, beatID: nil, responsible: changeAuthor,
                detail: "The change review names a concern: " + check.explanation))
        }
        var seen = Set<String>()
        var blocking: [StoryChangeLintFindingV1] = []
        var named: [StoryChangeLintFindingV1] = []
        var notes: [StoryChangeLintFindingV1] = []
        var acknowledged: [String] = []
        for gap in gaps where seen.insert(gap.key + ":" + gap.responsible.rawValue).inserted {
            switch gap.responsible {
            case .agent:
                if gap.item.blocksAgentProposal { blocking.append(gap) } else { named.append(gap) }
            case .director:
                if previouslyNotedKeys.contains(gap.key) {
                    if !acknowledged.contains(gap.key) { acknowledged.append(gap.key) }
                } else if !notes.contains(where: { $0.key == gap.key }) {
                    notes.append(gap)
                }
            }
        }
        return .init(blocking: blocking, namedForDirector: named, directorNotes: notes,
                     acknowledgedNoteKeys: acknowledged.sorted())
    }

    private static func reachable(_ target: String, from start: String, graph: [String: Set<String>]) -> Bool {
        var pending = Array(graph[start] ?? [])
        var visited = Set<String>()
        while let next = pending.popLast() {
            if next == target { return true }
            if visited.insert(next).inserted { pending.append(contentsOf: graph[next] ?? []) }
        }
        return false
    }
}

/// The 3.6.0 story-causality artifact version: the revision's `TreatmentCausalityV2`, bound by hash, plus
/// who authored each beat and the change lint result. `TreatmentCausalityV2` and `StoryCausalityPlanV1`
/// stay unchanged; projects pinned to 3.1.1 never write or require this record.
public struct StoryCausalityAuthorshipV1: Codable, Sendable, Equatable {
    public static let schemaVersion = "story-causality-authorship/v1"
    public static let currentPath = "treatment/causality-authorship-current.v1.json"
    public static func versionPath(_ revision: Int) -> String { "treatment/causality/v\(revision).authorship.v1.json" }

    /// Where a director beat's own words come from.
    public enum QuoteSource: String, Codable, Sendable {
        /// The director's imported story (`StorySourceV1.source`).
        case storySource
        /// A Treatment revision the director supplied or revised; the quote is the beat's own excerpt.
        case directorTreatment
    }

    public struct BeatAuthor: Codable, Sendable, Equatable {
        public let beatID: String
        public let author: StoryBeatAuthorV1
        /// For a director beat: the director's own words the beat comes from, verbatim.
        public let directorQuote: String?
        public let quoteSource: QuoteSource?

        public init(beatID: String, author: StoryBeatAuthorV1, directorQuote: String? = nil, quoteSource: QuoteSource? = nil) {
            self.beatID = beatID
            self.author = author
            self.directorQuote = directorQuote
            self.quoteSource = quoteSource
        }
    }

    /// A beat authorship claim in a Treatment write. Omitted beats default to the author of the change.
    public struct Claim: Codable, Sendable, Equatable {
        public let beatID: String
        public let author: StoryBeatAuthorV1
        public let directorQuote: String?

        public init(beatID: String, author: StoryBeatAuthorV1, directorQuote: String? = nil) {
            self.beatID = beatID
            self.author = author
            self.directorQuote = directorQuote
        }
    }

    public let schema: String
    public let knowledgeRevision: ProductionKnowledgeRevisionV1
    public let revision: Int
    public let changeAuthor: StoryBeatAuthorV1
    public let causalityReference: CanonicalArtifactReferenceV1
    public let beatAuthors: [BeatAuthor]
    public let lint: StoryChangeLintReportV1

    public init(schema: String = schemaVersion, knowledgeRevision: ProductionKnowledgeRevisionV1, revision: Int,
                changeAuthor: StoryBeatAuthorV1, causalityReference: CanonicalArtifactReferenceV1,
                beatAuthors: [BeatAuthor], lint: StoryChangeLintReportV1) {
        self.schema = schema
        self.knowledgeRevision = knowledgeRevision
        self.revision = revision
        self.changeAuthor = changeAuthor
        self.causalityReference = causalityReference
        self.beatAuthors = beatAuthors
        self.lint = lint
    }

    public func author(of beatID: String) -> StoryBeatAuthorV1? {
        beatAuthors.first { $0.beatID == beatID }?.author
    }

    /// The author of a Treatment change, from the Treatment's origin. Brainstorm origins are not
    /// production Treatment revisions and have no author here.
    public static func changeAuthor(of origin: TreatmentOrigin) -> StoryBeatAuthorV1? {
        switch origin {
        case .agentProposal, .agentRevision: .agent
        case .userSupplied, .userRevision: .director
        case .brainstormClaude, .brainstormOpenai, .brainstormGemini, .brainstormSynthesis: nil
        }
    }
}

/// Writes and verifies the 3.6.0 beat authorship record next to `TreatmentCausalityV2`.
public enum StoryCausalityAuthorshipStoreV1 {
    /// The story variants an agent proposes before the first Treatment (`treatment-variants/v1`).
    /// Their text is an agent proposal: a director claim that only quotes a variant is not the director's.
    public static let treatmentVariantsPath = "treatment/variants.json"

    /// Builds the record for a new Treatment revision. Throws when the agent's own proposal fails a
    /// blocking change-lint item or a director claim does not quote the director's own words.
    public static func make(
        causality: TreatmentCausalityV2,
        causalityBytes: Data,
        treatment: Treatment,
        claims: [StoryCausalityAuthorshipV1.Claim]?,
        previous: TreatmentCausalityV2?,
        knowledge: ProductionKnowledgeRevisionV1,
        dataRoot: URL
    ) throws -> StoryCausalityAuthorshipV1 {
        guard knowledge.bindsStoryLintToAgentProposals else {
            throw GateBlocked("Knowledge \(knowledge.rawValue) records no story beat authorship.")
        }
        guard let changeAuthor = StoryCausalityAuthorshipV1.changeAuthor(of: treatment.meta.origin) else {
            throw GateBlocked("Choose a Treatment proposal or revision origin for this production workflow.")
        }
        let prior = try previous.map { try load(revision: $0.header.revision, dataRoot: dataRoot) }
        let claimsByBeat = try claimMap(claims, causality: causality)
        let script = try storySourceText(dataRoot: dataRoot)
        let variants = try variantTexts(dataRoot: dataRoot)
        let priorBeats = Dictionary((previous?.beats ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var authors: [StoryCausalityAuthorshipV1.BeatAuthor] = []
        for beat in causality.beats {
            if let prior, priorBeats[beat.id] == beat, let kept = prior.beatAuthors.first(where: { $0.beatID == beat.id }) {
                if let claim = claimsByBeat[beat.id], claim.author != kept.author {
                    throw GateBlocked("Beat \(beat.id) is unchanged and keeps its author (\(kept.author.rawValue)); change the beat to change its author.")
                }
                authors.append(kept)
                continue
            }
            let claim = claimsByBeat[beat.id]
            switch (changeAuthor, claim?.author ?? changeAuthor) {
            case (_, .agent):
                authors.append(.init(beatID: beat.id, author: .agent))
            case (.agent, .director):
                guard let quote = claim?.directorQuote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty,
                      let script, script.contains(quote) else {
                    throw GateBlocked("Beat \(beat.id) is claimed as the director's, but its directorQuote is not verbatim in the director's imported story. A beat the agent writes, including one built on a story variant the agent proposed, is the agent's proposal.")
                }
                authors.append(.init(beatID: beat.id, author: .director, directorQuote: quote, quoteSource: .storySource))
            case (.director, .director):
                let quote = claim?.directorQuote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? beat.excerpt
                if let script, !quote.isEmpty, script.contains(quote) {
                    authors.append(.init(beatID: beat.id, author: .director, directorQuote: quote, quoteSource: .storySource))
                } else if quote == beat.excerpt, variants.contains(where: { $0.contains(beat.excerpt) }) {
                    // Text taken from an agent's story variant stays the agent's proposal.
                    authors.append(.init(beatID: beat.id, author: .agent))
                } else if quote == beat.excerpt {
                    authors.append(.init(beatID: beat.id, author: .director, directorQuote: quote, quoteSource: .directorTreatment))
                } else {
                    throw GateBlocked("Beat \(beat.id): a directorQuote must be verbatim in the director's imported story or be the beat's own excerpt.")
                }
            }
        }
        let record = try assemble(causality: causality, causalityBytes: causalityBytes, authors: authors,
                                  changeAuthor: changeAuthor, previous: previous, prior: prior, knowledge: knowledge)
        guard !record.lint.blocks else {
            throw GateBlocked("Story change lint (skill 3.6.0 rule 16): the agent's proposal fails "
                + record.lint.blocking.map(\.line).joined(separator: " ")
                + " Fix or drop the change before offering it, and name its upstream cause and downstream consequence.")
        }
        return record
    }

    /// Verifies the current record against the current causality and recomputes its lint.
    @discardableResult
    public static func requireCurrent(
        causality: TreatmentCausalityV2,
        prior: TreatmentCausalityV2?,
        treatment: Treatment,
        dataRoot: URL
    ) throws -> StoryCausalityAuthorshipV1 {
        let revision = causality.header.revision
        let currentBytes = try read(StoryCausalityAuthorshipV1.currentPath, dataRoot: dataRoot)
        guard currentBytes == (try read(StoryCausalityAuthorshipV1.versionPath(revision), dataRoot: dataRoot)) else {
            throw GateBlocked("Story beat authorship does not identify Treatment v\(revision). Revise Treatment again.")
        }
        let value = try JSONDecoder().decode(StoryCausalityAuthorshipV1.self, from: currentBytes)
        let causalityBytes = try read(TreatmentCausalityV2.versionPath(revision), dataRoot: dataRoot)
        guard value.schema == StoryCausalityAuthorshipV1.schemaVersion, value.revision == revision,
              value.knowledgeRevision.bindsStoryLintToAgentProposals,
              value.changeAuthor == StoryCausalityAuthorshipV1.changeAuthor(of: treatment.meta.origin),
              value.causalityReference.path == TreatmentCausalityV2.versionPath(revision),
              value.causalityReference.sha256 == FileDigest.sha256(of: causalityBytes) else {
            throw GateBlocked("Story beat authorship is stale for Treatment v\(revision). Revise Treatment again.")
        }
        let priorRecord = try prior.map { try load(revision: $0.header.revision, dataRoot: dataRoot) }
        let script = try storySourceText(dataRoot: dataRoot)
        for author in value.beatAuthors where author.author == .director {
            let quote = author.directorQuote ?? ""
            let beat = causality.beats.first { $0.id == author.beatID }
            let grounded: Bool = switch author.quoteSource {
            case .some(.storySource): !quote.isEmpty && script?.contains(quote) == true
            case .some(.directorTreatment): !quote.isEmpty && quote == beat?.excerpt && treatment.bodyMarkdown.contains(quote)
            case .none: false
            }
            guard grounded else {
                throw GateBlocked("Beat \(author.beatID) is recorded as the director's without the director's own words.")
            }
        }
        let expected = try assemble(causality: causality, causalityBytes: causalityBytes, authors: value.beatAuthors,
                                    changeAuthor: value.changeAuthor, previous: prior, prior: priorRecord,
                                    knowledge: value.knowledgeRevision)
        guard expected == value, !value.lint.blocks else {
            throw GateBlocked("Story beat authorship or its change lint differs from Treatment v\(revision). Revise Treatment again.")
        }
        return value
    }

    /// The record of one revision.
    public static func load(revision: Int, dataRoot: URL) throws -> StoryCausalityAuthorshipV1 {
        let bytes: Data
        do {
            bytes = try read(StoryCausalityAuthorshipV1.versionPath(revision), dataRoot: dataRoot)
        } catch {
            throw GateBlocked("Story beat authorship history is missing at Treatment v\(revision). Restore it before continuing.")
        }
        let value = try JSONDecoder().decode(StoryCausalityAuthorshipV1.self, from: bytes)
        guard value.schema == StoryCausalityAuthorshipV1.schemaVersion, value.revision == revision else {
            throw GateBlocked("Story beat authorship history does not match Treatment v\(revision).")
        }
        return value
    }

    /// The current record, or nil when the project has none (3.1.1 projects, or no Treatment yet).
    public static func loadCurrentIfPresent(dataRoot: URL) throws -> StoryCausalityAuthorshipV1? {
        let url = dataRoot.appendingPathComponent(StoryCausalityAuthorshipV1.currentPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(StoryCausalityAuthorshipV1.self, from: read(StoryCausalityAuthorshipV1.currentPath, dataRoot: dataRoot))
    }

    /// Paths the Treatment phase lineage covers for a pinned revision; empty for 3.1.1 projects.
    public static func artifactPaths(revision: Int, dataRoot: URL) throws -> [String] {
        guard try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).bindsStoryLintToAgentProposals else { return [] }
        return [StoryCausalityAuthorshipV1.currentPath, StoryCausalityAuthorshipV1.versionPath(revision)]
    }

    private static func assemble(
        causality: TreatmentCausalityV2,
        causalityBytes: Data,
        authors: [StoryCausalityAuthorshipV1.BeatAuthor],
        changeAuthor: StoryBeatAuthorV1,
        previous: TreatmentCausalityV2?,
        prior: StoryCausalityAuthorshipV1?,
        knowledge: ProductionKnowledgeRevisionV1
    ) throws -> StoryCausalityAuthorshipV1 {
        guard authors.map(\.beatID) == causality.beats.map(\.id) else {
            throw GateBlocked("Story beat authorship must name every Treatment beat once, in Treatment order.")
        }
        if let previous, let prior {
            let priorBeats = Dictionary(previous.beats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for author in authors {
                guard let beat = causality.beats.first(where: { $0.id == author.beatID }), priorBeats[author.beatID] == beat,
                      let kept = prior.beatAuthors.first(where: { $0.beatID == author.beatID }) else { continue }
                guard kept == author else {
                    throw GateBlocked("Beat \(author.beatID) is unchanged and keeps its recorded author.")
                }
            }
        } else if previous != nil {
            throw GateBlocked("Story beat authorship history is missing for the previous Treatment.")
        }
        let noted = Set((prior?.lint.directorNotes.map(\.key) ?? []) + (prior?.lint.acknowledgedNoteKeys ?? []))
        let lint = StoryChangeLintV1.evaluate(causality,
            authors: Dictionary(authors.map { ($0.beatID, $0.author) }, uniquingKeysWith: { first, _ in first }),
            changeAuthor: changeAuthor, previous: previous, previouslyNotedKeys: noted)
        let reference = CanonicalArtifactReferenceV1(id: "treatment.causality", role: "core.treatment-causality",
            path: TreatmentCausalityV2.versionPath(causality.header.revision), sha256: FileDigest.sha256(of: causalityBytes))
        return .init(knowledgeRevision: knowledge, revision: causality.header.revision, changeAuthor: changeAuthor,
                     causalityReference: reference, beatAuthors: authors, lint: lint)
    }

    private static func claimMap(_ claims: [StoryCausalityAuthorshipV1.Claim]?,
                                 causality: TreatmentCausalityV2) throws -> [String: StoryCausalityAuthorshipV1.Claim] {
        let claims = claims ?? []
        let known = Set(causality.beats.map(\.id))
        guard Set(claims.map(\.beatID)).count == claims.count, Set(claims.map(\.beatID)).isSubset(of: known) else {
            throw GateBlocked("beatAuthors must name known Treatment beats at most once.")
        }
        return Dictionary(uniqueKeysWithValues: claims.map { ($0.beatID, $0) })
    }

    /// The director's imported story text, when the project has one.
    static func storySourceText(dataRoot: URL) throws -> String? {
        let url = dataRoot.appendingPathComponent(StorySourceV1.currentPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let source = try JSONDecoder().decode(StorySourceV1.self, from: read(StorySourceV1.currentPath, dataRoot: dataRoot))
        guard let reference = source.source else { return nil }
        let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot))
        return String(data: bytes, encoding: .utf8)
    }

    /// Every text field of the agent's recorded story variants.
    static func variantTexts(dataRoot: URL) throws -> [String] {
        let url = dataRoot.appendingPathComponent(treatmentVariantsPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let object = try JSONSerialization.jsonObject(with: read(treatmentVariantsPath, dataRoot: dataRoot))
        guard let root = object as? [String: Any], let variants = root["variants"] as? [[String: Any]] else { return [] }
        return variants.flatMap { variant -> [String] in
            variant.filter { $0.key != "id" }.values.flatMap { value -> [String] in
                if let text = value as? String { return [text] }
                return (value as? [Any])?.compactMap { $0 as? String } ?? []
            }
        }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func read(_ path: String, dataRoot: URL) throws -> Data {
        try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
    }
}
