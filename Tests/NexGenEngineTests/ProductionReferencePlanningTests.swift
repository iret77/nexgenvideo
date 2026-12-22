import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production reference planning 3.6.0")
struct ProductionReferencePlanningTests {
    private let framing = StoryboardTimingV1.FramingIntent(scale: "medium", composition: "center", cameraView: "front")

    @Test func subjectReferenceOutsideIdentityLocksBlocksOn360() throws {
        let (graph, demands) = fixture()
        let requirement = GenerationRequirementV1(modalityID: "video", modeIDs: ["reference"], visibleEntityCount: 1,
            identityLockAssetIDs: ["asset-anna-sheet"], referenceDemandIDs: demands.map(\.id))
        let found = ProductionReferenceIdentityPolicyV1.violations(demands: demands, requirement: requirement,
                                                                   graph: graph, subjects: subjects, revision: .v3_6_0)
        #expect(found == [ProductionReferenceIdentityViolationV1(demandID: "demand-composition", assetID: "asset-composition",
                                                                 entityID: "anna", semanticJobID: "core.reference-anchor")])
        #expect(throws: GateBlocked.self) {
            try ProductionReferenceIdentityPolicyV1.requireIdentityReferences(demands: demands, requirement: requirement,
                                                                               graph: graph, subjects: subjects, revision: .v3_6_0)
        }
    }

    @Test func subjectReferencePlannedAsIdentityPassesOn360() throws {
        let (graph, demands) = fixture()
        let requirement = GenerationRequirementV1(modalityID: "video", modeIDs: ["reference"], visibleEntityCount: 1,
            identityLockAssetIDs: ["asset-anna-sheet", "asset-composition"], referenceDemandIDs: demands.map(\.id))
        try ProductionReferenceIdentityPolicyV1.requireIdentityReferences(demands: demands, requirement: requirement,
                                                                           graph: graph, subjects: subjects, revision: .v3_6_0)
    }

    @Test func referencesWithoutSubjectNeedNoIdentityLock() throws {
        let graph = AssetGraphV1(id: "graph", projectID: "fixture", assets: [
            asset("asset-mood", modality: .image, entityID: nil),
            asset("asset-voice", modality: .audio, entityID: "anna"),
            asset("asset-kitchen", modality: .image, entityID: "kitchen"),
        ])
        let demands = [
            demand("demand-mood", asset: "asset-mood", modality: .image, job: "core.style-reference"),
            demand("demand-voice", asset: "asset-voice", modality: .audio, job: "core.voice-reference"),
            demand("demand-kitchen", asset: "asset-kitchen", modality: .image, job: "core.reference-anchor"),
        ]
        let requirement = GenerationRequirementV1(modalityID: "video", modeIDs: ["reference"], visibleEntityCount: 1,
                                                  referenceDemandIDs: demands.map(\.id))
        #expect(ProductionReferenceIdentityPolicyV1.violations(demands: demands, requirement: requirement,
                                                               graph: graph, subjects: subjects, revision: .v3_6_0).isEmpty)
    }

    @Test func legacyProjectKeepsSubjectReferencesOutsideIdentityLocks() throws {
        let (graph, demands) = fixture()
        let requirement = GenerationRequirementV1(modalityID: "video", modeIDs: ["reference"], visibleEntityCount: 1,
            identityLockAssetIDs: ["asset-anna-sheet"], referenceDemandIDs: demands.map(\.id))
        #expect(ProductionReferenceIdentityPolicyV1.violations(demands: demands, requirement: requirement,
                                                               graph: graph, subjects: subjects, revision: .v3_1_1).isEmpty)
        try ProductionReferenceIdentityPolicyV1.requireIdentityReferences(demands: demands, requirement: requirement,
                                                                           graph: graph, subjects: subjects, revision: .v3_1_1)
    }

    @Test func sheetsAreOrderedOnlyForRecurringElementsOn360() {
        let draft = shotPlanning([
            ("shot-1", [("anna", .characterIdentity), ("lamp", .prop), ("kitchen", .locationAppearance)]),
            ("shot-2", [("Anna", .characterIdentity)]),
            ("shot-3", [("courier", .characterIdentity)]),
        ])
        let appearances = ProductionSheetOrderPolicyV1.appearances(in: draft)
        #expect(appearances["kitchen"] == nil)
        let decisions = ProductionSheetOrderPolicyV1.decisions(appearances: appearances, revision: .v3_6_0)
        #expect(decisions.map(\.entityID) == ["anna", "courier", "lamp"])
        #expect(decisions.map(\.ordersSheet) == [true, false, false])
        #expect(decisions.first?.shotIDs == ["shot-1", "shot-2"])
    }

    @Test func legacyProjectOrdersSheetsForEveryElement() {
        let draft = shotPlanning([("shot-1", [("anna", .characterIdentity), ("lamp", .prop)])])
        let decisions = ProductionSheetOrderPolicyV1.decisions(
            appearances: ProductionSheetOrderPolicyV1.appearances(in: draft), revision: .v3_1_1)
        #expect(decisions.map(\.ordersSheet) == [true, true])
    }

    @Test func unrecurringSheetsNameOneShotCharactersAndProps() throws {
        let bible = try Bible(project: "fixture", generated: "2026-12-11", generator: "test",
            characters: [
                Character(id: "anna", name: "Anna", visualPrompt: "a", sheets: ["front": "anna-front.png"]),
                Character(id: "courier", name: "Courier", visualPrompt: "c", sheets: ["front": "courier-front.png"]),
                Character(id: "guard", name: "Guard", visualPrompt: "g", referenceImages: ["guard.png"]),
            ],
            props: [Prop(id: "lamp", name: "Lamp", visualPrompt: "l", sheets: ["front": "lamp-front.png"])])
        let appearances: [String: Set<String>] = ["anna": ["shot-1", "shot-2"], "courier": ["shot-3"], "guard": ["shot-3"]]
        #expect(ProductionSheetOrderPolicyV1.unrecurringSheets(bible: bible, appearances: appearances,
                                                               revision: .v3_6_0) == ["courier", "lamp"])
        #expect(ProductionSheetOrderPolicyV1.unrecurringSheets(bible: bible, appearances: appearances,
                                                               revision: .v3_1_1).isEmpty)
    }

    @Test func requiredObligationsNeedAnAnchoredBibleEntity() throws {
        let draft = shotPlanning([
            ("shot-1", [("anna", .characterIdentity), ("The old lamp, lit", .prop), ("kitchen", .locationAppearance)]),
            ("shot-2", [("Anna", .characterIdentity), ("anna in the red coat", .stateVariant), ("warm light", .look)]),
        ])
        #expect(BibleAnchorCoverageV1.missing(bible: nil, draft: draft) == [
            "anna (character, not in the Bible)", "The old lamp, lit (prop, not in the Bible)", "kitchen (location, not in the Bible)",
            "Anna (character, not in the Bible)", "anna in the red coat (state, not in the Bible)"])
        func bible(lamp: [String: String]) throws -> Bible {
            try Bible(project: "fixture", generated: "2026-12-21", generator: "test",
                characters: [Character(id: "anna", name: "Anna", visualPrompt: "a", sheets: ["front": "anna-front.png"])],
                props: [Prop(id: "old_lamp", name: "Lamp", visualPrompt: "l", sheets: lamp)],
                locations: [Location(id: "kitchen", name: "Kitchen", visualPrompt: "k", referenceImages: ["kitchen.png"])])
        }
        #expect(BibleAnchorCoverageV1.missing(bible: try bible(lamp: [:]), draft: draft) == ["The old lamp, lit (prop, no approved image)"])
        #expect(throws: BibleAnchorCoverageV1.Missing(gaps: [.init(subject: "The old lamp, lit", name: "Lamp", kind: .prop, isInBible: true)])) {
            try BibleAnchorCoverageV1.requireCovered(bible: bible(lamp: [:]), draft: draft)
        }
        try BibleAnchorCoverageV1.requireCovered(bible: bible(lamp: ["front": "lamp.png"]), draft: draft)
        let similar = shotPlanning([("shot-1", [("old_lamp", .prop), ("the old lamp on the table", .prop)])])
        let lamps = try Bible(project: "fixture", generated: "2026-12-21", generator: "test", props: [
            Prop(id: "lamp", name: "Lamp", visualPrompt: "l", sheets: ["front": "lamp.png"]),
            Prop(id: "spare", name: "Old lamp", visualPrompt: "s", sheets: ["front": "spare.png"]),
            Prop(id: "old_lamp", name: "Antique lamp", visualPrompt: "o")])
        #expect(BibleAnchorCoverageV1.missing(bible: lamps, draft: similar)
            == ["old_lamp (prop, no approved image)"])
    }

    @Test func subjectsAreTheBibleCharactersEnsemblesAndProps() throws {
        let bible = try Bible(project: "fixture", generated: "2026-12-11", generator: "test",
            characters: [Character(id: "anna", name: "Anna", visualPrompt: "a", referenceImages: ["anna.png"])],
            ensembles: [Ensemble(id: "choir", name: "Choir", visualPrompt: "c", memberCount: 4, referenceImages: ["choir.png"])],
            props: [Prop(id: "old_lamp", name: "Lamp", visualPrompt: "l")],
            locations: [Location(id: "kitchen", name: "Kitchen", visualPrompt: "k", referenceImages: ["kitchen.png"])])
        #expect(ProductionReferenceIdentityPolicyV1.subjectEntityIDs(bible: bible) == ["anna", "choir", "old-lamp"])
        #expect(ProductionReferenceIdentityPolicyV1.subjectEntityID(of: asset("asset-lamp", modality: .image, entityID: "old_lamp"),
                                                                    subjects: subjects) == nil)
        #expect(ProductionReferenceIdentityPolicyV1.subjectEntityID(of: asset("asset-lamp", modality: .image, entityID: "old_lamp"),
            subjects: ProductionReferenceIdentityPolicyV1.subjectEntityIDs(bible: bible)) == "old_lamp")
    }

    private let subjects: Set<String> = ["anna"]

    private func fixture() -> (AssetGraphV1, [ReferenceDemandV1]) {
        let graph = AssetGraphV1(id: "graph", projectID: "fixture", assets: [
            asset("asset-anna-sheet", modality: .image, entityID: "anna"),
            asset("asset-composition", modality: .image, entityID: "anna"),
        ])
        let demands = [
            demand("demand-anna", asset: "asset-anna-sheet", modality: .image, job: "core.reference-anchor"),
            demand("demand-composition", asset: "asset-composition", modality: .image, job: "core.reference-anchor"),
        ]
        return (graph, demands)
    }

    private func asset(_ id: String, modality: AssetPhysicalModalityV1, entityID: String?) -> AssetGraphNodeV1 {
        AssetGraphNodeV1(id: id, version: 1, path: "refs/\(id).bin", sha256: String(repeating: "a", count: 64),
                         modality: modality, entityID: entityID, approval: .approved,
                         provenance: AssetProvenanceV1(kindID: "fixture.import", recordedAt: "2026-12-11T00:00:00Z"),
                         allowedUseIDs: [])
    }

    private func demand(_ id: String, asset: String, modality: AssetPhysicalModalityV1, job: String) -> ReferenceDemandV1 {
        ReferenceDemandV1(id: id, assetID: asset, modality: modality, semanticJobID: job, isRequired: true, priority: 100,
                          inputSlotID: "core.input.reference-image", modeID: "reference")
    }

    @Test func referenceImagesJoinTheBibleLineageOnlyOnceTheWriterMarksIt() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("reference-lineage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let root = try ProjectScaffold.initProject(home: home, name: "lineage")
        let reference = "bible/anna/reference.png"
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bible/anna"), withIntermediateDirectories: true)
        try Data("anna".utf8).write(to: root.appendingPathComponent(reference))
        let bible = try Bible(project: "lineage", generated: "2026-12-22", generator: "test",
            characters: [Character(id: "anna", name: "Anna", visualPrompt: "a", referenceImages: [reference])])
        try YAMLArtifactStore(dataRoot: root).save(bible, to: PipelineLayout.bibleFile)
        // A Bible approved before the marker keeps exactly its recorded paths.
        let before = try ProductionPlanningLineageV2.artifactPaths(phase: "bible", dataRoot: root)
        #expect(!before.contains(reference))
        try BibleReferenceLineageV1.bytes.write(to: root.appendingPathComponent(BibleReferenceLineageV1.path))
        let after = try ProductionPlanningLineageV2.artifactPaths(phase: "bible", dataRoot: root)
        #expect(Set(after) == Set(before + [reference, BibleReferenceLineageV1.path]))
    }

    private func shotPlanning(_ shots: [(String, [(String, ShotPlanningDraftV1.Obligation.Kind)])]) -> ShotPlanningDraftV1 {
        let header = PlanningArtifactHeaderV1(projectID: "fixture", revision: 1, origin: .agentProposal, inputs: [])
        let intents = shots.map { shot -> ShotPlanningDraftV1.ShotIntent in
            let obligations = shot.1.enumerated().map { item -> ShotPlanningDraftV1.Obligation in
                ShotPlanningDraftV1.Obligation(id: "\(shot.0)-\(item.offset)", kind: item.element.1,
                    subject: item.element.0, requirement: "Show \(item.element.0)", required: true)
            }
            return ShotPlanningDraftV1.ShotIntent(shotID: shot.0, sourceMode: .generated,
                camera: ShotPlanningDraftV1.CameraIntent(framing: framing, movement: .static), obligations: obligations)
        }
        return ShotPlanningDraftV1(header: header, storyboardRevision: 1, shots: intents)
    }
}
