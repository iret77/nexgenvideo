import Foundation
import Testing
@testable import NexGenEngine

@Suite("Partial Treatment chronology")
struct TreatmentCausalityV2Tests {
    @Test func temporalChangeMarksBothAffectedBeatsWithoutInventingOrder() {
        let previous = plan(relations: [])
        let revised = plan(relations: [.init(firstBeatID: "a", secondBeatID: "b", kind: .parallel, reason: "Same world time")])
        #expect(revised.affectedBeats(comparedWith: previous) == Set(["a", "b"]))
    }

    @Test func parallelEventsNeedNoInventedTotalOrder() throws {
        let value = plan(relations: [.init(firstBeatID: "a", secondBeatID: "b", kind: .parallel, reason: "Independent simultaneous events")])
        try value.validate(treatmentBody: "Event A. Event B. Event C.", approval: true)
    }

    @Test func knownBeforeCycleIsRejected() throws {
        let value = plan(relations: [
            .init(firstBeatID: "a", secondBeatID: "b", kind: .before, reason: "First relation"),
            .init(firstBeatID: "b", secondBeatID: "c", kind: .before, reason: "Second relation"),
            .init(firstBeatID: "c", secondBeatID: "a", kind: .before, reason: "Cycle"),
        ])
        #expect(throws: ProductionPlanningError.self) { try value.validate(treatmentBody: "Event A. Event B. Event C.") }
    }

    @Test func unknownRelationCannotContradictTransitiveKnownOrder() throws {
        let value = plan(relations: [
            .init(firstBeatID: "a", secondBeatID: "c", kind: .before, reason: "A before C"),
            .init(firstBeatID: "c", secondBeatID: "b", kind: .before, reason: "C before B"),
            .init(firstBeatID: "a", secondBeatID: "b", kind: .unknown, reason: "Cannot be unknown"),
        ])
        #expect(throws: ProductionPlanningError.self) { try value.validate(treatmentBody: "Event A. Event B. Event C.") }
    }

    @Test func aBeatMustQuoteTheTreatment() {
        #expect(throws: ProductionPlanningError.invalid("treatmentCausality.beat.exactExcerpt")) {
            try plan(relations: []).validate(treatmentBody: "Event A. Event B. Something else.")
        }
    }

    @Test func anOpenDecisionStaysADraftButNeverPassesApproval() throws {
        let value = plan(relations: [], decisions: [.init(id: "ending", affectedBeatIDs: ["c"], question: "Which ending?", alternatives: ["Open", "Closed"])])
        try value.validate(treatmentBody: "Event A. Event B. Event C.")
        #expect(throws: ProductionPlanningError.invalid("treatmentCausality.unresolvedDecisions")) {
            try value.validate(treatmentBody: "Event A. Event B. Event C.", approval: true)
        }
    }

    @Test func aChangeReachesEveryConsequenceAndTheReviewMustCoverIt() throws {
        let edges: [TreatmentCausalityV2.CausalEdge] = [
            .init(cause: "a", consequence: "b", relation: .therefore, reason: "A leads to B"),
            .init(cause: "b", consequence: "c", relation: .therefore, reason: "B leads to C")]
        let previous = plan(relations: [], edges: edges)
        func revised(reviewed: [String]) -> TreatmentCausalityV2 {
            plan(relations: [], edges: edges, revision: 2, firstExcerpt: "New event A.", reviewed: reviewed)
        }
        #expect(revised(reviewed: []).affectedBeats(comparedWith: previous) == ["a", "b", "c"])
        try revised(reviewed: ["a", "b", "c"]).validate(treatmentBody: "New event A. Event B. Event C.", previous: previous)
        #expect(throws: ProductionPlanningError.invalid("treatmentCausality.review.rippleCoverage")) {
            try revised(reviewed: ["a"]).validate(treatmentBody: "New event A. Event B. Event C.", previous: previous)
        }
    }

    private func plan(
        relations: [TreatmentCausalityV2.TemporalRelation], edges: [TreatmentCausalityV2.CausalEdge] = [],
        decisions: [StoryCausalityDraftV1.Decision] = [], revision: Int = 1, firstExcerpt: String = "Event A.",
        reviewed: [String] = ["a", "b", "c"]
    ) -> TreatmentCausalityV2 {
        let refs = [reference("treatment", PipelineLayout.treatmentVersionFile(revision)),
                    reference("brief", PipelineLayout.briefFile), reference("source", StorySourceV1.currentPath)]
        let header = PlanningArtifactHeaderV1(projectID: "fixture", revision: revision, origin: .agentProposal, inputs: refs)
        let review = StoryCausalityDraftV1.ChangeReview(reviewer: "fixture", upstreamCause: "Approved source",
            downstreamConsequence: "Preserved events", affectedBeatIDs: reviewed,
            checks: StoryCausalityDraftV1.ReviewQuestion.allCases.map {
                .init(question: $0, verdict: .satisfied, explanation: "Explicitly checked")
            })
        return TreatmentCausalityV2(header: header, treatmentReference: refs[0], briefReference: refs[1], storySourceReference: refs[2],
            mode: .abstract, applicationReason: "Independent imagery", beats: [
                .init(id: "a", sceneID: "scene-a", excerpt: firstExcerpt, elementIDs: []),
                .init(id: "b", sceneID: "scene-b", excerpt: "Event B.", elementIDs: []),
                .init(id: "c", sceneID: "scene-c", excerpt: "Event C.", elementIDs: []),
            ], edges: edges, temporalRelations: relations, elements: [], stateChanges: [], unresolvedDecisions: decisions, changeReview: review)
    }

    private func reference(_ id: String, _ path: String) -> CanonicalArtifactReferenceV1 {
        .init(id: id, role: "core.fixture", path: path, sha256: String(repeating: "0", count: 64))
    }
}
