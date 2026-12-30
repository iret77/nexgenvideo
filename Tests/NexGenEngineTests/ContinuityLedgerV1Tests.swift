import Foundation
import Testing
@testable import NexGenEngine

@Suite("Continuity ledger")
struct ContinuityLedgerV1Tests {
    typealias Appearance = ContinuityRowV1.Appearance

    private let sequence = [
        ContinuitySlotV1(targetID: "shot-1", shotID: "shot-1", sceneID: "kitchen-scene", beatIDs: ["beat-arrival"]),
        ContinuitySlotV1(targetID: "shot-2", shotID: "shot-2", sceneID: "kitchen-scene", beatIDs: ["beat-tear"]),
        ContinuitySlotV1(targetID: "shot-3", shotID: "shot-3", sceneID: "street-scene", beatIDs: ["beat-leave"]),
    ]
    private let variants = [BibleIdentityVariantV1(baseEntityID: "parcel", variantEntityID: "parcel_torn",
        changedAttributes: ["wrapping": "torn"], inheritedIdentityPaths: ["bible/parcel/front.png"])]
    private let states = [
        BibleEntityStateV1(stateID: "parcel", entityID: "parcel", description: "Brown paper parcel tied with string", condition: "intact"),
        BibleEntityStateV1(stateID: "parcel_torn", entityID: "parcel", description: "The same parcel with its corner ripped open", condition: "string missing"),
    ]

    private func canon(tornSheets: [String: String] = ["front": "bible/parcel-torn/front.png"]) throws -> ContinuityCanonV1 {
        ContinuityCanonV1(bible: try bible(tornSheets: tornSheets), variants: variants, states: states)
    }

    private func bible(tornSheets: [String: String] = ["front": "bible/parcel-torn/front.png"]) throws -> Bible {
        try Bible(project: "demo", generated: "2026-12-21T00:00:00Z", generator: "test", look: LookGuide(style: "film still"),
            characters: [try Character(id: "mara", name: "Mara", visualPrompt: "A courier.", sheets: ["front": "bible/mara/front.png"]),
                         try Character(id: "jon", name: "Jon", visualPrompt: "A baker.", sheets: ["front": "bible/jon/front.png"])],
            props: [try Prop(id: "parcel", name: "Parcel", visualPrompt: "A parcel.", attributes: ["wrapping": "closed"],
                             sheets: ["front": "bible/parcel/front.png"]),
                    try Prop(id: "parcel_torn", name: "Torn parcel", visualPrompt: "A torn parcel.", attributes: ["wrapping": "torn"],
                             referenceImages: ["bible/parcel/front.png"], sheets: tornSheets)],
            locations: [try Location(id: "kitchen", name: "Kitchen", visualPrompt: "A kitchen.", sheets: ["wide": "bible/kitchen/wide.png"])])
    }

    private var opening: ContinuityRowV1 {
        .init(targetID: "shot-1", shows: [.init(kind: .character, entityID: "mara"), .init(kind: .location, entityID: "kitchen"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel", holderEntityID: "mara", holding: .held)])
    }

    private func handedOver(changes: [ContinuityRowV1.Change] = []) -> ContinuityRowV1 {
        .init(targetID: "shot-2", shows: [.init(kind: .character, entityID: "jon"), .init(kind: .location, entityID: "kitchen"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel_torn", holderEntityID: "jon", holding: .held)], changes: changes)
    }

    private func codes(_ rows: [ContinuityRowV1], target: String, canon: ContinuityCanonV1) -> [ContinuityDeficitV1.Code] {
        ContinuityLedgerValidatorV1.deficits(targetID: target, rows: rows, sequence: sequence, canon: canon).map(\.code)
    }

    private let tear = ContinuityRowV1.Change(entityID: "parcel", causeBeatID: "beat-tear", reason: "Jon grabs the parcel and rips it open.")

    @Test func explainedHandoverWithItsStateSheetIsComplete() throws {
        #expect(codes([opening, handedOver(changes: [tear])], target: "shot-2", canon: try canon()).isEmpty)
    }

    @Test func stateAndHolderChangeWithoutCausingBeatAreRefused() throws {
        let found = ContinuityLedgerValidatorV1.deficits(targetID: "shot-2", rows: [opening, handedOver()], sequence: sequence, canon: try canon())
        #expect(found.map(\.code) == [.stateChangeWithoutCause, .holderChangeWithoutCause])
        #expect(found.allSatisfy { $0.entityID == "parcel" })
        #expect(found[1].detail.contains("mara") && found[1].detail.contains("jon"))
    }

    @Test func aBeatThatBecomesVisibleOnlyLaterCannotCauseTheChange() throws {
        let later = ContinuityRowV1.Change(entityID: "parcel", causeBeatID: "beat-leave", reason: "Too late.")
        #expect(codes([opening, handedOver(changes: [later])], target: "shot-2", canon: try canon()) == [.causeNotVisible])
    }

    @Test func aStateWithoutItsOwnSheetIsRefusedEvenWithAnInheritedReference() throws {
        #expect(codes([opening, handedOver(changes: [tear])], target: "shot-2", canon: try canon(tornSheets: [:])) == [.missingStateSheet])
    }

    @Test func aMissingRowAndAnUnnamedStateAreRefused() throws {
        #expect(codes([opening], target: "shot-2", canon: try canon()) == [.missingRow])
        let unnamed = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .prop, entityID: "parcel")])
        #expect(codes([unnamed], target: "shot-1", canon: try canon()) == [.stateNotNamed])
    }

    @Test func unknownEntityStateAndHolderAreNamed() throws {
        let row = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .character, entityID: "nora"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel_burnt")])
        #expect(codes([row], target: "shot-1", canon: try canon()) == [.unknownEntity, .unknownState])
        let held = ContinuityRowV1(targetID: "shot-1", shows: [
            .init(kind: .prop, entityID: "parcel", stateID: "parcel", holderEntityID: "parcel_torn", holding: .held)])
        #expect(codes([held], target: "shot-1", canon: try canon()) == [.unknownHolder])
    }

    @Test func aPropVariantIsAStateOnlyWithItsStructuredDeclaration() throws {
        let undeclared = ContinuityCanonV1(bible: try bible(), variants: variants)
        let row = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .prop, entityID: "parcel", stateID: "parcel_torn")])
        #expect(codes([row], target: "shot-1", canon: undeclared) == [.unknownState])
        #expect(codes([row], target: "shot-1", canon: try canon()).isEmpty)
    }

    @Test func aMomentRowIsStoredWithoutShotOnlyFields() throws {
        let row = ContinuityRowV1(targetID: "moment-1", shows: [])
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        #expect(Set(object.keys) == ["targetID", "shows"])
        #expect(try JSONDecoder().decode(ContinuityRowV1.self, from: JSONEncoder().encode(handedOver(changes: [tear]))) == handedOver(changes: [tear]))
    }

    @Test func aDerivedObligationAcceptsOnlyItsExactEntity() throws {
        func asset(_ entityID: String, _ path: String) -> AssetGraphNodeV1 {
            .init(id: "asset-" + entityID, version: 1, path: path, sha256: String(repeating: "a", count: 64), modality: .image, entityID: entityID,
                approval: .approved, provenance: .init(kindID: "core.planning-asset", recordedAt: "2026-12-21T00:00:00Z"), allowedUseIDs: [])
        }
        let obligation = ShotPlanningDraftV1.Obligation(id: "continuity.mara", kind: .characterIdentity, subject: "mara", requirement: "Show mara.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("mara", "bible/mara/front.png"), for: obligation, bible: try bible())
        #expect(throws: (any Error).self) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("jon", "bible/jon/front.png"), for: obligation, bible: try bible())
        }
    }

    @Test func aDerivedStateObligationAcceptsOnlyTheSheetOfThatState() throws {
        func asset(_ path: String) -> AssetGraphNodeV1 {
            .init(id: "asset-parcel", version: 1, path: path, sha256: String(repeating: "a", count: 64), modality: .image, entityID: "parcel",
                stateID: "parcel_torn", approval: .approved, provenance: .init(kindID: "core.planning-asset", recordedAt: "2026-12-21T00:00:00Z"), allowedUseIDs: [])
        }
        let obligation = ShotPlanningDraftV1.Obligation(id: "continuity.parcel_torn", kind: .stateVariant, subject: "parcel_torn",
            requirement: "Show parcel in state parcel_torn.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("bible/parcel-torn/front.png"), for: obligation, bible: try bible())
        #expect(throws: (any Error).self) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("bible/parcel/front.png"), for: obligation, bible: try bible())
        }
    }

    @Test func anOwnObligationNamingABibleEntityAcceptsOnlyThatEntityAndState() throws {
        func asset(_ entityID: String, state: String? = nil, _ path: String) -> AssetGraphNodeV1 {
            .init(id: "asset-" + entityID, version: 1, path: path, sha256: String(repeating: "a", count: 64), modality: .image, entityID: entityID,
                stateID: state, approval: .approved, provenance: .init(kindID: "core.planning-asset", recordedAt: "2026-12-21T00:00:00Z"), allowedUseIDs: [])
        }
        let courier = ShotPlanningDraftV1.Obligation(id: "courier", kind: .characterIdentity, subject: "Mara", requirement: "Same courier.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("mara", "bible/mara/front.png"), for: courier, bible: try bible())
        #expect(throws: ProductionPlanningError.invalid("promotion.exactEntity")) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("jon", "bible/jon/front.png"), for: courier, bible: try bible())
        }
        let torn = ShotPlanningDraftV1.Obligation(id: "torn", kind: .stateVariant, subject: "parcel_torn", requirement: "The torn parcel.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel", state: "parcel_torn", "bible/parcel-torn/front.png"), for: torn, bible: try bible())
        #expect(throws: ProductionPlanningError.invalid("promotion.stateSheet")) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel", state: "parcel_torn", "bible/parcel/front.png"), for: torn, bible: try bible())
        }
        // A Bible name binds its entity, and a state's inherited reference never proves it.
        let named = ShotPlanningDraftV1.Obligation(id: "torn-prop", kind: .prop, subject: "Torn parcel", requirement: "The torn parcel.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel", state: "parcel_torn", "bible/parcel-torn/front.png"), for: named, bible: try bible())
        #expect(throws: ProductionPlanningError.invalid("promotion.entityAnchor")) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel", state: "parcel_torn", "bible/parcel/front.png"), for: named, bible: try bible())
        }
        #expect(throws: ProductionPlanningError.invalid("promotion.exactEntity")) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel", "bible/parcel/front.png"), for: named, bible: try bible())
        }
        // Registered as the state entity itself, the inherited image still does not prove the state.
        let tornID = ShotPlanningDraftV1.Obligation(id: "torn-id", kind: .prop, subject: "parcel_torn", requirement: "The torn parcel.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel_torn", "bible/parcel-torn/front.png"), for: tornID, bible: try bible())
        #expect(throws: ProductionPlanningError.invalid("promotion.entityAnchor")) {
            try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel_torn", "bible/parcel/front.png"), for: tornID, bible: try bible())
        }
        // The base keeps its own sheet even though the state lists it as inherited.
        let base = ShotPlanningDraftV1.Obligation(id: "base", kind: .prop, subject: "parcel", requirement: "The parcel.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("parcel", "bible/parcel/front.png"), for: base, bible: try bible())
        // A subject that describes rather than names an entity keeps the kind check only.
        let described = ShotPlanningDraftV1.Obligation(id: "someone", kind: .characterIdentity, subject: "a courier at the door",
            requirement: "A courier.", required: true)
        try ShotPlanningPromotionValidatorV1.requireAsset(asset("jon", "bible/jon/front.png"), for: described, bible: try bible())
    }

    @Test func aChangeOfAnElementFirstShownAtTheEndIsExplainedAtTheEnd() throws {
        let arrival = ContinuityRowV1(targetID: "shot-2", shows: [.init(kind: .character, entityID: "jon")],
            changes: [.init(entityID: "parcel", causeBeatID: "beat-tear", reason: "Jon brings the torn parcel in.", at: .end)],
            ends: [.init(kind: .prop, entityID: "parcel", stateID: "parcel_torn", holderEntityID: "jon", holding: .held)])
        #expect(codes([opening, arrival], target: "shot-2", canon: try canon()).isEmpty)
        let unexplained = ContinuityRowV1(targetID: "shot-2", shows: arrival.shows, ends: arrival.ends)
        #expect(codes([opening, unexplained], target: "shot-2", canon: try canon()) == [.stateChangeWithoutCause, .holderChangeWithoutCause])
    }

    @Test func anImplicitHoldingIsHeldOnBothSidesOfTheComparison() throws {
        let declared = [BibleEntityStateV1(stateID: "parcel", entityID: "parcel", description: "Brown paper parcel", condition: "intact",
                                           holderEntityID: "mara"), states[1]]
        let canon = ContinuityCanonV1(bible: try bible(), variants: variants, states: declared)
        let worn = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .character, entityID: "mara"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel", holderEntityID: "mara", holding: .worn)])
        let implicit = ContinuityRowV1(targetID: "shot-2", shows: [.init(kind: .character, entityID: "mara"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel")])
        #expect(ContinuityTextV1.lines(implicit.shows, canon: canon) == ["Parcel: Brown paper parcel; condition: intact; held by Mara."])
        let change = ContinuityLedgerValidatorV1.deficits(targetID: "shot-2", rows: [worn, implicit], sequence: sequence, canon: canon)
        #expect(change.map(\.code) == [.holderChangeWithoutCause])
        #expect(change.first?.detail.contains("parcel changes from worn to held with the same holder mara") == true)
        let explicit = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .character, entityID: "mara"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel", holderEntityID: "mara", holding: .held)])
        #expect(codes([explicit, implicit], target: "shot-2", canon: canon).isEmpty)
    }

    @Test func aPropWithDeclaredStatesNeedsItsDeclaredInitialState() throws {
        let row = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .prop, entityID: "parcel", stateID: "parcel_torn")])
        let withoutInitial = ContinuityCanonV1(bible: try bible(), variants: variants, states: [states[1]])
        let found = ContinuityLedgerValidatorV1.deficits(targetID: "shot-1", rows: [row], sequence: sequence, canon: withoutInitial)
        #expect(found.map(\.code) == [.unknownState])
        #expect(found.first?.detail.contains("initial state of parcel") == true)
        #expect(ContinuityLedgerValidatorV1.initialStateDeficits(canon: withoutInitial).map(\.entityID) == ["parcel"])
        #expect(ContinuityLedgerValidatorV1.initialStateDeficits(canon: try canon()).isEmpty)
        #expect(codes([row], target: "shot-1", canon: try canon()).isEmpty)
    }

    @Test func unexplainedChangeIsRefusedBeforeTheBibleExists() {
        let planned = ContinuityCanonV1(bible: nil)
        #expect(codes([opening, handedOver()], target: "shot-2", canon: planned) == [.stateChangeWithoutCause, .holderChangeWithoutCause])
        #expect(codes([opening, handedOver(changes: [tear])], target: "shot-2", canon: planned).isEmpty)
    }

    @Test func theNextShotContinuesTheEndStateOfItsPredecessor() throws {
        let torn = Appearance(kind: .prop, entityID: "parcel", stateID: "parcel_torn", holderEntityID: "mara", holding: .held)
        let inside = ContinuityRowV1.Change(entityID: "parcel", causeBeatID: "beat-tear", reason: "Mara rips it open.", at: .end)
        let inShot = ContinuityRowV1(targetID: "shot-2", shows: opening.shows, changes: [inside], ends: [torn])
        let after = ContinuityRowV1(targetID: "shot-3", shows: [torn])
        let rows = [opening, inShot, after]
        #expect(codes(rows, target: "shot-2", canon: try canon()).isEmpty)
        #expect(codes(rows, target: "shot-3", canon: try canon()).isEmpty)
        let reverted = ContinuityRowV1(targetID: "shot-3", shows: opening.shows)
        #expect(codes([opening, inShot, reverted], target: "shot-3", canon: try canon()) == [.stateChangeWithoutCause])
        // A cause for the step into the shot does not explain a second change inside it.
        let unexplained = ContinuityRowV1(targetID: "shot-2", shows: opening.shows, changes: [tear], ends: [torn])
        #expect(codes([opening, unexplained], target: "shot-2", canon: try canon()) == [.stateChangeWithoutCause])
    }

    @Test func aShotMustMatchItsStoryboardMoments() throws {
        let moments = [ContinuityRowV1(targetID: "moment-1", shows: opening.shows), ContinuityRowV1(targetID: "moment-2", shows: handedOver().shows)]
        let whole = ContinuityRowV1(targetID: "shot-1", shows: opening.shows + [.init(kind: .character, entityID: "jon")],
            ends: [handedOver().shows[2]])
        #expect(ContinuityLedgerValidatorV1.storyboardDeficits(shot: whole, moments: moments, canon: try canon()).isEmpty)
        let found = ContinuityLedgerValidatorV1.storyboardDeficits(shot: opening, moments: moments, canon: try canon())
        #expect(found.map(\.entityID) == ["parcel", "jon"])
        #expect(found.allSatisfy { $0.code == .storyboardMismatch })
    }

    @Test func theContinuedShotSharesSettingAndElementBeforeProximity() throws {
        let elsewhere = ContinuityRowV1(targetID: "shot-2", shows: [.init(kind: .character, entityID: "jon")])
        let back = ContinuityRowV1(targetID: "shot-3", shows: opening.shows)
        let found = ContinuityLedgerValidatorV1.continuedTarget(targetID: "shot-3", rows: [opening, elsewhere, back], sequence: sequence, canon: try canon())
        #expect(found?.targetID == "shot-1")
        #expect(found?.sharedEntityIDs == ["mara", "parcel"])
        #expect(ContinuityLedgerValidatorV1.continuedTarget(targetID: "shot-1", rows: [opening], sequence: sequence, canon: try canon())?.targetID == nil)
    }

    @Test func promptTextNamesStateConditionAndHolder() throws {
        let text = ContinuityTextV1.lines(handedOver().shows, canon: try canon())
        #expect(text == ["Torn parcel: The same parcel with its corner ripped open; condition: string missing; held by Jon."])
    }

    @Test func aBibleStateMustBeTheBaseEntityOrItsVariant() throws {
        func artifact(_ values: [BibleEntityStateV1]) -> BibleEntityStatesV1 { .init(project: "demo", revision: 1, states: values) }
        try BibleEntityStateStoreV1.validate(artifact(states), bible: try bible(), variants: variants)
        #expect(throws: GateBlocked.self) { try BibleEntityStateStoreV1.validate(artifact(states), bible: try bible(), variants: []) }
        let heldByProp = BibleEntityStateV1(stateID: "parcel", entityID: "parcel", description: "Parcel", condition: "intact", holderEntityID: "parcel_torn")
        #expect(throws: GateBlocked.self) { try BibleEntityStateStoreV1.validate(artifact([heldByProp]), bible: try bible(), variants: variants) }
    }

    @Test func ledgerRejectsUnknownTargetsAndMomentsWithAnEnd() throws {
        try ContinuityLedgerV1(projectID: "demo", revision: 1, scope: .shotPlanning, rows: [opening]).validate(targetIDs: ["shot-1"])
        #expect(throws: (any Error).self) {
            try ContinuityLedgerV1(projectID: "demo", revision: 1, scope: .shotPlanning, rows: [opening]).validate(targetIDs: ["shot-9"])
        }
        let moment = ContinuityRowV1(targetID: "shot-1", shows: opening.shows, ends: opening.shows)
        #expect(throws: (any Error).self) {
            try ContinuityLedgerV1(projectID: "demo", revision: 1, scope: .storyboard, rows: [moment]).validate(targetIDs: ["shot-1"])
        }
    }
}
