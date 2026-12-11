import Foundation
import Testing
@testable import NexGenEngine

@Suite("Sheet orders only for recurring elements (3.6.0)")
struct ProductionSheetOrderGateTests {
    private let framing = StoryboardTimingV1.FramingIntent(scale: "medium", composition: "center", cameraView: "front")

    @Test func aOneShotMultiViewSheetIsRefusedOn360() throws {
        let bible = try fixtureBible(annaSheets: ["front": "bible/anna-front.png", "side": "bible/anna-side.png"])
        let draft = shotPlanning([("shot-1", ["Anna at the window"]), ("shot-2", ["The empty yard"])])
        let appearances = ProductionSheetOrderGateV1.appearances(bible: bible,
            subjectsByShot: ProductionSheetOrderGateV1.subjects(in: draft))
        #expect(appearances["anna"] == ["shot-1"])
        #expect(ProductionSheetOrderGateV1.violations(bible: bible, previous: nil, appearances: appearances, revision: .v3_6_0)
            == [ProductionSheetOrderViolationV1(entityID: "anna", views: ["front", "side"], shotIDs: ["shot-1"])])
        #expect(throws: GateBlocked.self) {
            try ProductionSheetOrderGateV1.requireRecurringSheets(bible: bible, previous: nil, appearances: appearances,
                                                                  revision: .v3_6_0)
        }
    }

    @Test func aRecurringElementGetsItsMultiViewSheet() throws {
        let bible = try fixtureBible(annaSheets: ["front": "bible/anna-front.png", "side": "bible/anna-side.png"])
        let draft = shotPlanning([("shot-1", ["Anna at the window"]), ("shot-2", ["Anna crosses the yard"])])
        let appearances = ProductionSheetOrderGateV1.appearances(bible: bible,
            subjectsByShot: ProductionSheetOrderGateV1.subjects(in: draft))
        #expect(appearances["anna"] == ["shot-1", "shot-2"])
        try ProductionSheetOrderGateV1.requireRecurringSheets(bible: bible, previous: nil, appearances: appearances,
                                                              revision: .v3_6_0)
    }

    @Test func legacyProjectOrdersSheetsForEveryElement() throws {
        let bible = try fixtureBible(annaSheets: ["front": "bible/anna-front.png", "side": "bible/anna-side.png"])
        #expect(ProductionSheetOrderGateV1.violations(bible: bible, previous: nil, appearances: ["anna": []],
                                                      revision: .v3_1_1).isEmpty)
        try ProductionSheetOrderGateV1.requireRecurringSheets(bible: bible, previous: nil, appearances: ["anna": []],
                                                              revision: .v3_1_1)
    }

    @Test func singleViewsAndUnchangedSheetsStayOpen() throws {
        let single = try fixtureBible(annaSheets: ["front": "bible/anna-front.png"])
        #expect(ProductionSheetOrderGateV1.violations(bible: single, previous: nil, appearances: ["anna": []],
                                                      revision: .v3_6_0).isEmpty)
        let sheet = try fixtureBible(annaSheets: ["front": "bible/anna-front.png", "side": "bible/anna-side.png"])
        #expect(ProductionSheetOrderGateV1.violations(bible: sheet, previous: sheet, appearances: ["anna": []],
                                                      revision: .v3_6_0).isEmpty)
        let grown = try fixtureBible(annaSheets: ["front": "bible/anna-front.png", "side": "bible/anna-side.png",
                                                  "back": "bible/anna-back.png"])
        #expect(ProductionSheetOrderGateV1.violations(bible: grown, previous: sheet, appearances: ["anna": []],
                                                      revision: .v3_6_0).map(\.entityID) == ["anna"])
    }

    @Test func subjectsNameElementsByWholeWordRuns() throws {
        let bible = try fixtureBible(annaSheets: [:])
        let draft = shotPlanning([("shot-1", ["The old lamp flickers"]), ("shot-2", ["A lampshade on the floor"]),
                                  ("shot-3", ["anna lifts the OLD-LAMP"])])
        let appearances = ProductionSheetOrderGateV1.appearances(bible: bible,
            subjectsByShot: ProductionSheetOrderGateV1.subjects(in: draft))
        #expect(appearances["old_lamp"] == ["shot-1", "shot-3"])
        #expect(appearances["anna"] == ["shot-3"])
    }

    @Test func anIdentityVariantSharesTheShotsOfItsBase() throws {
        let bible = try Bible(project: "fixture", generated: "2026-12-11", generator: "test", characters: [
            try Character(id: "shape", name: "Shape", visualPrompt: "A red circle.", referenceImages: ["bible/shape.png"]),
            try Character(id: "shape_blue", name: "Shape blue", visualPrompt: "A blue square.",
                          sheets: ["front": "bible/blue-front.png", "side": "bible/blue-side.png"]),
        ])
        let draft = shotPlanning([("shot-1", ["Shape in its blue square state"]), ("shot-2", ["Shape in its blue square state"])])
        let variant = BibleIdentityVariantV1(baseEntityID: "shape", variantEntityID: "shape_blue",
                                             changedAttributes: ["colour": "blue"], inheritedIdentityPaths: [])
        let alone = ProductionSheetOrderGateV1.appearances(bible: bible,
            subjectsByShot: ProductionSheetOrderGateV1.subjects(in: draft))
        #expect(alone["shape_blue"] == [])
        let shared = ProductionSheetOrderGateV1.appearances(bible: bible,
            subjectsByShot: ProductionSheetOrderGateV1.subjects(in: draft), variants: [variant])
        #expect(shared["shape_blue"] == ["shot-1", "shot-2"])
        try ProductionSheetOrderGateV1.requireRecurringSheets(bible: bible, previous: nil, appearances: shared,
                                                              revision: .v3_6_0)
    }

    private func fixtureBible(annaSheets: [String: String]) throws -> Bible {
        try Bible(project: "fixture", generated: "2026-12-11", generator: "test",
                  characters: [try Character(id: "anna", name: "Anna", visualPrompt: "A woman in a grey coat.",
                                             referenceImages: ["bible/anna.png"], sheets: annaSheets)],
                  props: [try Prop(id: "old_lamp", name: "Old lamp", visualPrompt: "A brass oil lamp.")])
    }

    private func shotPlanning(_ shots: [(String, [String])]) -> ShotPlanningDraftV1 {
        let header = PlanningArtifactHeaderV1(projectID: "fixture", revision: 1, origin: .agentProposal, inputs: [])
        let intents = shots.map { shot -> ShotPlanningDraftV1.ShotIntent in
            let obligations = shot.1.enumerated().map { item -> ShotPlanningDraftV1.Obligation in
                ShotPlanningDraftV1.Obligation(id: "\(shot.0)-\(item.offset)", kind: .characterIdentity,
                    subject: item.element, requirement: "Show \(item.element)", required: true)
            }
            return ShotPlanningDraftV1.ShotIntent(shotID: shot.0, sourceMode: .generated,
                camera: ShotPlanningDraftV1.CameraIntent(framing: framing, movement: .static), obligations: obligations)
        }
        return ShotPlanningDraftV1(header: header, storyboardRevision: 1, shots: intents)
    }
}
