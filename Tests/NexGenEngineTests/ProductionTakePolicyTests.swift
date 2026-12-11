import Testing
@testable import NexGenEngine

@Suite("Knowledge 3.6.0 drafts, repairs and production take")
struct ProductionTakePolicyTests {
    @Test func theProductionTakeRendersTheApprovedDraftOnlyWhereTheRouteOffersDraftMode() {
        let draft = ProductionTakePolicyV1.ApprovedDraftV1(takeID: "draft-take", renderedInDraftMode: true)
        #expect(ProductionTakePolicyV1.productionTake(revision: .v3_6_0, routeOffersDraftToFinal: true, approvedDraft: draft)
            == .draftToFinal(draftTakeID: "draft-take"))
        let withoutDraftMode = ProductionTakePolicyV1.productionTake(revision: .v3_6_0, routeOffersDraftToFinal: false, approvedDraft: draft)
        #expect(withoutDraftMode == .newGeneration)
        #expect(withoutDraftMode?.requiresOwnApproval == true)
        let ordinaryDraft = ProductionTakePolicyV1.ApprovedDraftV1(takeID: "draft-take", renderedInDraftMode: false)
        #expect(ProductionTakePolicyV1.productionTake(revision: .v3_6_0, routeOffersDraftToFinal: true, approvedDraft: ordinaryDraft) == .newGeneration)
        #expect(ProductionTakePolicyV1.productionTake(revision: .v3_6_0, routeOffersDraftToFinal: true, approvedDraft: nil) == .newGeneration)
        #expect(ProductionTakePolicyV1.productionTake(revision: .v3_1_1, routeOffersDraftToFinal: true, approvedDraft: draft) == nil)
        #expect(ProductionTakePolicyV1.ProductionTakeV1.draftToFinal(draftTakeID: "draft-take").requiresOwnApproval == false)
    }

    @Test func draftsRunInThePlannedTakeLength() {
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_6_0, plannedSeconds: 10, requestedSeconds: 10) == nil)
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_6_0, plannedSeconds: 7.5, requestedSeconds: 8) == nil)
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_6_0, plannedSeconds: 10, requestedSeconds: 5) != nil)
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_6_0, plannedSeconds: 10, requestedSeconds: 9) != nil)
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_6_0, plannedSeconds: 10, requestedSeconds: nil) != nil)
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_6_0, plannedSeconds: nil, requestedSeconds: 4) == nil)
        #expect(ProductionTakePolicyV1.draftLengthViolation(revision: .v3_1_1, plannedSeconds: 10, requestedSeconds: 5) == nil)
    }

    @Test func aRepairNeverRaisesTheLintWordCount() {
        #expect(ProductionTakePolicyV1.wordCount("The mouse turns — left.\n- 0–2 s: it stops.") == 8)
        let failed = "The mouse turns left.\nSoft window light."
        #expect(ProductionTakePolicyV1.repairWordBudgetViolation(revision: .v3_6_0, failedPrompt: failed,
            repairedPrompt: "The mouse turns right.\nSoft window light.") == nil)
        #expect(ProductionTakePolicyV1.repairWordBudgetViolation(revision: .v3_6_0, failedPrompt: failed,
            repairedPrompt: "The mouse turns left.") == nil)
        #expect(ProductionTakePolicyV1.repairWordBudgetViolation(revision: .v3_6_0, failedPrompt: failed,
            repairedPrompt: "The small grey mouse turns left.\nSoft window light.") != nil)
        #expect(ProductionTakePolicyV1.repairWordBudgetViolation(revision: .v3_1_1, failedPrompt: failed,
            repairedPrompt: "The small grey mouse turns left.\nSoft window light.") == nil)
    }

    @Test func anAssetSwapRedraftsEveryApprovedShotThatUsedIt() {
        let inputs = [
            ProductionTakePolicyV1.ApprovedTakeInputV1(shotID: "s002", takeID: "t2", path: "bible/hero.png", recordedSHA256: "old"),
            .init(shotID: "s001", takeID: "t1", path: "bible/hero.png", recordedSHA256: "old"),
            .init(shotID: "s001", takeID: "t1", path: "bible/room.png", recordedSHA256: "room"),
            .init(shotID: "s003", takeID: "t3", path: "bible/room.png", recordedSHA256: "room"),
            .init(shotID: "s004", takeID: "t4", path: "bible/prop.png", recordedSHA256: "prop"),
        ]
        let current = ["bible/hero.png": "new", "bible/room.png": "room"]
        let redrafts = ProductionTakePolicyV1.redraftsAfterAssetSwap(revision: .v3_6_0, approvedInputs: inputs) { current[$0] }
        #expect(redrafts.map(\.shotID) == ["s001", "s002", "s004"])
        #expect(redrafts.first?.changedPaths == ["bible/hero.png"])
        #expect(redrafts.first?.takeIDs == ["t1"])
        #expect(redrafts.last?.changedPaths == ["bible/prop.png"])
        #expect(ProductionTakePolicyV1.redraftsAfterAssetSwap(revision: .v3_1_1, approvedInputs: inputs) { current[$0] }.isEmpty)
    }
}
