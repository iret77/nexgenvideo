import Foundation
import Testing
@testable import NexGenEngine

/// Skill 3.6.0 rule 16 / story-structures 23g: the change lint blocks the agent's own proposals on
/// items 1, 2, 5, 6 and 8, names items 3, 4 and 7, and gives the director's material one note, never a block.
@Suite("Story change lint by beat author")
struct StoryCausalityAuthorshipTests {
    private let body = "A key falls. A storm breaks. The mouse opens the door."

    @Test func agentProposalWithAnUncausedBeatIsBlocked() {
        let report = StoryChangeLintV1.evaluate(episodic(), authors: [:], changeAuthor: .agent,
                                                previous: nil, previouslyNotedKeys: [])
        #expect(report.blocks)
        #expect(Set(report.blocking.map(\.key)) == ["thereforeBut:storm", "visibleCause:storm", "deletionRipple:storm"])
        #expect(report.directorNotes.isEmpty)
    }

    @Test func directorMaterialGetsOneNoteAndNeverBlocks() {
        let first = StoryChangeLintV1.evaluate(episodic(), authors: [:], changeAuthor: .director,
                                               previous: nil, previouslyNotedKeys: [])
        #expect(!first.blocks)
        #expect(first.blocking.isEmpty && first.namedForDirector.isEmpty)
        #expect(Set(first.directorNotes.map(\.key)) == ["thereforeBut:storm", "visibleCause:storm", "deletionRipple:storm"])
        let again = StoryChangeLintV1.evaluate(episodic(), authors: [:], changeAuthor: .director,
                                               previous: nil, previouslyNotedKeys: Set(first.directorNotes.map(\.key)))
        #expect(again.directorNotes.isEmpty)
        #expect(Set(again.acknowledgedNoteKeys) == Set(first.directorNotes.map(\.key)))
    }

    @Test func agentRevisionBlocksOnlyItsOwnBeats() {
        let report = StoryChangeLintV1.evaluate(episodic(), authors: ["storm": .director], changeAuthor: .agent,
                                                previous: nil, previouslyNotedKeys: [])
        #expect(!report.blocks)
        #expect(report.directorNotes.contains { $0.key == "visibleCause:storm" && $0.responsible == .director })
    }

    @Test func craftConventionsAreNamedWhileDriftItemsBlock() {
        let named = StoryChangeLintV1.evaluate(chain(concerns: [.endingTurn, .coincidenceDirection, .sceneTurn]),
            authors: [:], changeAuthor: .agent, previous: nil, previouslyNotedKeys: [])
        #expect(!named.blocks)
        #expect(Set(named.namedForDirector.map(\.item)) == [.endingTurn, .coincidenceDirection, .sceneTurn])
        let blocked = StoryChangeLintV1.evaluate(chain(concerns: [.plantPayoff]),
            authors: [:], changeAuthor: .agent, previous: nil, previouslyNotedKeys: [])
        #expect(blocked.blocking.map(\.item) == [.plantPayoff])
    }

    @Test func agentUseOfAnUnplantedElementBlocks() {
        let report = StoryChangeLintV1.evaluate(chain(keyIntroducedAt: "open", keyUsedAt: "fall"),
            authors: [:], changeAuthor: .agent, previous: nil, previouslyNotedKeys: [])
        #expect(report.blocking.contains { $0.item == .plantPayoff && $0.beatID == "fall" })
    }

    @Test func removingACauseOrphansItsConsequenceAndBlocksTheAgent() {
        let previous = chain()
        let revised = plan(beats: [beat("fall", "A key falls."), beat("open", "The mouse opens the door.")],
                           edges: [], revision: 2)
        let report = StoryChangeLintV1.evaluate(revised, authors: ["fall": .director, "open": .director],
                                                changeAuthor: .agent, previous: previous, previouslyNotedKeys: [])
        #expect(report.blocking.contains { $0.item == .removalRewiring && $0.beatID == "open" && $0.responsible == .agent })
        let rewired = plan(beats: revised.beats, edges: [edge("fall", "open")], revision: 2)
        let fixed = StoryChangeLintV1.evaluate(rewired, authors: ["fall": .director, "open": .director],
                                               changeAuthor: .agent, previous: previous, previouslyNotedKeys: [])
        #expect(!fixed.blocking.contains { $0.item == .removalRewiring })
    }

    @Test func nonNarrativeConceptsCarryNoCausalChain() {
        let report = StoryChangeLintV1.evaluate(episodic(mode: .abstract), authors: [:], changeAuthor: .agent,
                                                previous: nil, previouslyNotedKeys: [])
        #expect(!report.blocks)
    }

    @Test func authorshipRecordFollowsTheChangeAuthorAndTreatsVariantsAsAgentProposals() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try ProjectScaffold.initProject(home: home, name: "authorship")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("treatment"), withIntermediateDirectories: true)
        let variants = #"{"schema":"treatment-variants/v1","variants":[{"id":"a","title":"Storm","logline":"A storm breaks.","approach":"x","song_use":"y","key_images":["rain"]},{"id":"b","title":"Calm","logline":"Calm.","approach":"x","song_use":"y","key_images":["sun"]}]}"#
        try Data(variants.utf8).write(to: root.appendingPathComponent(StoryCausalityAuthorshipStoreV1.treatmentVariantsPath))
        let causality = chain(origin: .userSupplied)
        let bytes = Data("{}".utf8)

        let supplied = try StoryCausalityAuthorshipStoreV1.make(causality: causality, causalityBytes: bytes,
            treatment: try treatment(.userSupplied), claims: nil, previous: nil, knowledge: .current, dataRoot: root)
        #expect(supplied.changeAuthor == .director)
        #expect(supplied.author(of: "fall") == .director)
        #expect(supplied.author(of: "storm") == .agent)
        #expect(supplied.beatAuthors.first { $0.beatID == "fall" }?.quoteSource == .directorTreatment)

        let proposed = try StoryCausalityAuthorshipStoreV1.make(causality: chain(), causalityBytes: bytes,
            treatment: try treatment(.agentProposal), claims: nil, previous: nil, knowledge: .current, dataRoot: root)
        #expect(proposed.beatAuthors.allSatisfy { $0.author == .agent })

        #expect(throws: GateBlocked.self) {
            _ = try StoryCausalityAuthorshipStoreV1.make(causality: chain(), causalityBytes: bytes,
                treatment: try treatment(.agentProposal),
                claims: [.init(beatID: "storm", author: .director, directorQuote: "A storm breaks.")],
                previous: nil, knowledge: .current, dataRoot: root)
        }
        #expect(throws: GateBlocked.self) {
            _ = try StoryCausalityAuthorshipStoreV1.make(causality: episodic(), causalityBytes: bytes,
                treatment: try treatment(.agentProposal), claims: nil, previous: nil, knowledge: .current, dataRoot: root)
        }
    }

    @Test func storedRecordIsRecomputedAndCannotHideAgentGaps() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = try ProjectScaffold.initProject(home: home, name: "authorship-current")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("treatment/causality"), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func store(_ causality: TreatmentCausalityV2, _ record: StoryCausalityAuthorshipV1) throws {
            try encoder.encode(causality).write(to: root.appendingPathComponent(TreatmentCausalityV2.versionPath(1)))
            let bytes = try encoder.encode(record)
            try bytes.write(to: root.appendingPathComponent(StoryCausalityAuthorshipV1.versionPath(1)))
            try bytes.write(to: root.appendingPathComponent(StoryCausalityAuthorshipV1.currentPath))
        }
        let agent = try treatment(.agentProposal)

        let causal = chain()
        let record = try StoryCausalityAuthorshipStoreV1.make(causality: causal, causalityBytes: try encoder.encode(causal),
            treatment: agent, claims: nil, previous: nil, knowledge: .current, dataRoot: root)
        try store(causal, record)
        #expect(try StoryCausalityAuthorshipStoreV1.requireCurrent(causality: causal, prior: nil, treatment: agent, dataRoot: root) == record)
        #expect(throws: GateBlocked.self) {
            try StoryCausalityAuthorshipStoreV1.requireCurrent(causality: causal, prior: nil, treatment: try treatment(.userRevision), dataRoot: root)
        }

        let pin = root.appendingPathComponent(ProductionKnowledgePinV1.filename)
        try FileManager.default.removeItem(at: pin)
        #expect(throws: ProductionKnowledgeErrorV1.missingResource(ProductionKnowledgePinV1.filename)) {
            try StoryCausalityAuthorshipStoreV1.requireCurrent(causality: causal, prior: nil, treatment: agent, dataRoot: root)
        }
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: root)

        let drifting = episodic()
        let forged = StoryCausalityAuthorshipV1(knowledgeRevision: .current, revision: 1, changeAuthor: .agent,
            causalityReference: .init(id: "treatment.causality", role: "core.treatment-causality",
                                      path: TreatmentCausalityV2.versionPath(1), sha256: FileDigest.sha256(of: try encoder.encode(drifting))),
            beatAuthors: drifting.beats.map { StoryCausalityAuthorshipV1.BeatAuthor(beatID: $0.id, author: .agent) },
            lint: .init(blocking: [], namedForDirector: [], directorNotes: [], acknowledgedNoteKeys: []))
        try store(drifting, forged)
        #expect(throws: GateBlocked.self) {
            try StoryCausalityAuthorshipStoreV1.requireCurrent(causality: drifting, prior: nil, treatment: agent, dataRoot: root)
        }
    }

    private func episodic(mode: StoryCausalityDraftV1.Mode = .narrative) -> TreatmentCausalityV2 {
        plan(beats: [beat("fall", "A key falls."), beat("storm", "A storm breaks."), beat("open", "The mouse opens the door.")],
             edges: [edge("fall", "open")], mode: mode)
    }

    private func chain(concerns: Set<StoryCausalityDraftV1.ReviewQuestion> = [], keyIntroducedAt: String = "fall",
                       keyUsedAt: String = "open", origin: PlanningArtifactHeaderV1.Origin = .agentProposal) -> TreatmentCausalityV2 {
        let keyed: (String, String) -> TreatmentCausalityV2.Beat = { id, excerpt in
            beat(id, excerpt, elements: [keyIntroducedAt, keyUsedAt].contains(id) ? ["key"] : [])
        }
        return plan(beats: [keyed("fall", "A key falls."), keyed("storm", "A storm breaks."), keyed("open", "The mouse opens the door.")],
                    edges: [edge("fall", "storm"), edge("storm", "open")],
                    elements: [.init(id: "key", label: "Door key", introductionBeatID: keyIntroducedAt,
                                     payoffBeatIDs: [keyUsedAt], noPayoffReason: nil)],
                    concerns: concerns, origin: origin)
    }

    private func plan(beats: [TreatmentCausalityV2.Beat], edges: [TreatmentCausalityV2.CausalEdge],
                      elements: [StoryCausalityDraftV1.Element] = [], concerns: Set<StoryCausalityDraftV1.ReviewQuestion> = [],
                      mode: StoryCausalityDraftV1.Mode = .narrative, revision: Int = 1,
                      origin: PlanningArtifactHeaderV1.Origin = .agentProposal) -> TreatmentCausalityV2 {
        let refs = [reference("treatment", PipelineLayout.treatmentVersionFile(revision)),
                    reference("brief", PipelineLayout.briefFile), reference("source", StorySourceV1.currentPath)]
        let review = StoryCausalityDraftV1.ChangeReview(reviewer: "fixture", upstreamCause: "The fallen key.",
            downstreamConsequence: "The door opens.", affectedBeatIDs: beats.map(\.id),
            checks: StoryCausalityDraftV1.ReviewQuestion.allCases.map {
                .init(question: $0, verdict: concerns.contains($0) ? .concern : .satisfied, explanation: "Checked for the fixture.")
            })
        return TreatmentCausalityV2(header: .init(projectID: "fixture", revision: revision, origin: origin, inputs: refs),
            treatmentReference: refs[0], briefReference: refs[1], storySourceReference: refs[2], mode: mode,
            applicationReason: "The key motivates entry.", beats: beats, edges: edges, temporalRelations: [],
            elements: elements, stateChanges: [], unresolvedDecisions: [], changeReview: review)
    }

    private func beat(_ id: String, _ excerpt: String, elements: [String] = []) -> TreatmentCausalityV2.Beat {
        .init(id: id, sceneID: "door", excerpt: excerpt, elementIDs: elements)
    }

    private func edge(_ cause: String, _ consequence: String) -> TreatmentCausalityV2.CausalEdge {
        .init(cause: cause, consequence: consequence, relation: .therefore, reason: "\(cause) leads to \(consequence).")
    }

    private func treatment(_ origin: TreatmentOrigin) throws -> Treatment {
        Treatment(meta: try .init(project: "fixture", version: 1, generated: "2026-12-11T00:00:00Z", origin: origin,
                                  generator: "test", summaryOneline: "The key permits entry."), bodyMarkdown: body)
    }

    private func reference(_ id: String, _ path: String) -> CanonicalArtifactReferenceV1 {
        .init(id: id, role: "core.fixture", path: path, sha256: String(repeating: "0", count: 64))
    }
}
