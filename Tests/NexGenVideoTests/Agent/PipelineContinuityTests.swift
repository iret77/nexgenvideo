import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Continuity between moments, shots and their references")
struct PipelineContinuityTests {
    private typealias Frame = PipelineFrameContinuity.ApprovedFrame

    private let variants = [BibleIdentityVariantV1(baseEntityID: "parcel", variantEntityID: "parcel_torn",
        changedAttributes: ["wrapping": "torn"], inheritedIdentityPaths: ["bible/parcel/front.png"])]
    private let states = [
        BibleEntityStateV1(stateID: "parcel", entityID: "parcel", description: "Brown paper parcel", condition: "intact"),
        BibleEntityStateV1(stateID: "parcel_torn", entityID: "parcel", description: "The same parcel ripped open", condition: "string missing"),
    ]

    private func bible(project: String = "demo", tornSheets: [String: String] = ["front": "bible/parcel-torn/front.png"]) throws -> Bible {
        try Bible(project: project, generated: "2026-12-21T00:00:00Z", generator: "test",
            characters: [try .init(id: "mara", name: "Mara", visualPrompt: "A courier.", sheets: ["front": "bible/mara/front.png"]),
                         try .init(id: "jon", name: "Jon", visualPrompt: "A baker.", sheets: ["front": "bible/jon/front.png"])],
            props: [try .init(id: "parcel", name: "Parcel", visualPrompt: "A parcel.", attributes: ["wrapping": "closed"],
                              sheets: ["front": "bible/parcel/front.png"]),
                    try .init(id: "parcel_torn", name: "Torn parcel", visualPrompt: "A torn parcel.", attributes: ["wrapping": "torn"],
                              referenceImages: ["bible/parcel/front.png"], sheets: tornSheets)],
            locations: [try .init(id: "kitchen", name: "Kitchen", visualPrompt: "A kitchen.", sheets: ["wide": "bible/kitchen/wide.png"])])
    }

    private func canon() throws -> ContinuityCanonV1 { .init(bible: try bible(), variants: variants, states: states) }

    private func opening(_ id: String) -> ContinuityRowV1 {
        .init(targetID: id, shows: [.init(kind: .character, entityID: "mara"), .init(kind: .location, entityID: "kitchen"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel", holderEntityID: "mara", holding: .held)])
    }

    private func handedOver(_ id: String, cause: String? = "beat-blue") -> ContinuityRowV1 {
        .init(targetID: id, shows: [.init(kind: .character, entityID: "mara"), .init(kind: .character, entityID: "jon"),
            .init(kind: .location, entityID: "kitchen"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel_torn", holderEntityID: "jon", holding: .held)],
            changes: cause.map { [.init(entityID: "parcel", causeBeatID: $0, reason: "Jon takes the parcel and rips it open.")] } ?? [])
    }

    private func binding(_ entity: String, path: String, required: Bool = true, role: String = "characterIdentity") -> FrameReferenceBindingV1 {
        .init(path: path, sha256: String(repeating: "a", count: 64), role: role, entityID: entity, viewID: "front", purpose: "Identity",
            requirementIDs: ["obligation-" + entity], isRequired: required, priority: 0)
    }

    /// Shot 1 is approved; shot 2 shows the same courier and kitchen, a new holder and the torn parcel.
    private func handoverBindings() throws -> [FrameReferenceBindingV1] {
        let planned = [binding("mara", path: "bible/mara/front.png"), binding("jon", path: "bible/jon/front.png")]
        let sheet = PipelineContinuityRequirements.Subject(kind: .prop, entityID: "parcel", shownEntityID: "parcel_torn", holderEntityID: "jon",
            isStateSheet: true, viewID: "front", path: "bible/parcel-torn/front.png", sha256: String(repeating: "b", count: 64))
        let sheets = PipelineFrameContinuity.stateSheets(.init(isEnforced: true, stateText: "", subjects: [sheet], predecessor: nil),
            canon: try canon(), planned: planned)
        let anchors = PipelineFrameContinuity.anchors(shotID: "shot-2", role: "start", rows: [opening("shot-1"), handedOver("shot-2")],
            order: ["shot-1", "shot-2"], predecessorShotID: "shot-1", canon: try canon(), planned: planned + sheets) { shotID, role in
                shotID == "shot-1" && role == "start"
                    ? Frame(shotID: shotID, role: role, path: "frames/shot-1.png", sha256: String(repeating: "c", count: 64)) : nil
            }
        return planned + sheets + anchors
    }

    @Test func handoverFrameCarriesStateSheetAndPredecessorWithinTheBudget() throws {
        let plan = PipelineFrameContinuity.plan(shotID: "shot-2", capacity: 4, bindings: try handoverBindings(), deficits: [])
        #expect(plan.isExecutable)
        #expect(plan.bindings.map(\.path) == ["bible/mara/front.png", "bible/jon/front.png", "bible/parcel-torn/front.png", "frames/shot-1.png"])
        #expect(plan.bindings.map(\.isRequired) == [true, true, true, false])
        let predecessor = try #require(plan.bindings.last)
        #expect(predecessor.role == PipelineFrameContinuity.predecessorRole)
        #expect(predecessor.purpose.contains("take Torn parcel from its own state sheet"))
    }

    @Test func anOverBudgetPlanNamesTheRequiredReferenceThatDoesNotFit() throws {
        let optionalDropped = PipelineFrameContinuity.plan(shotID: "shot-2", capacity: 3, bindings: try handoverBindings(), deficits: [])
        #expect(optionalDropped.isExecutable)
        #expect(optionalDropped.optionalDrops.map(\.path) == ["frames/shot-1.png"])
        let overBudget = PipelineFrameContinuity.plan(shotID: "shot-2", capacity: 2, bindings: try handoverBindings(), deficits: [])
        #expect(!overBudget.isExecutable)
        #expect(overBudget.deficits.map(\.requirementID) == ["state-sheet-parcel_torn"])
        #expect(overBudget.deficits.first?.detail.contains("parcel_torn") == true)
        #expect(overBudget.optionalDrops.map(\.path) == ["frames/shot-1.png"])
    }

    @Test func aFrameOfAnotherPropStateNeverBecomesAnIdentityAnchor() throws {
        let rows = [opening("shot-1"), handedOver("shot-2"), opening("shot-3"), handedOver("shot-4")]
        let anchors = PipelineFrameContinuity.anchors(shotID: "shot-4", role: "start", rows: rows, order: rows.map(\.targetID),
            predecessorShotID: nil, canon: try canon(), planned: []) { shotID, role in
                role == "start" && shotID != "shot-4" ? Frame(shotID: shotID, role: role, path: "frames/\(shotID).png", sha256: "") : nil
            }
        #expect(anchors.map(\.path) == ["frames/shot-2.png"])
        #expect(anchors.allSatisfy { !$0.isRequired })
    }

    @Test func eachBoundaryFrameUsesOnlyTheStateItShows() throws {
        let row = ContinuityRowV1(targetID: "shot-1", shows: opening("shot-1").shows, ends: [handedOver("shot-1").shows[3]])
        let bindings = [binding("mara", path: "bible/mara/front.png"), binding("parcel", path: "bible/parcel/front.png", role: "prop"),
                        binding("parcel", path: "bible/parcel-torn/front.png", role: "stateVariant")]
        let start = PipelineFrameContinuity.shownAtBoundary(bindings, row: row, role: "start", canon: try canon())
        let end = PipelineFrameContinuity.shownAtBoundary(bindings, row: row, role: "end", canon: try canon())
        #expect(start.map(\.path) == ["bible/mara/front.png", "bible/parcel/front.png"])
        #expect(end.map(\.path) == ["bible/mara/front.png", "bible/parcel-torn/front.png"])
    }

    @Test func rowsSurfaceAsRequiredObligationsWithoutDuplicates() {
        let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "center", cameraView: "frontal")
        func intent(_ obligations: [ShotPlanningDraftV1.Obligation], mode: SourceMode = .generated) -> ShotPlanningDraftV1.ShotIntent {
            .init(shotID: "shot-2", sourceMode: mode, camera: .init(framing: framing, movement: .static), obligations: obligations)
        }
        let own = ShotPlanningDraftV1.Obligation(id: "courier", kind: .characterIdentity, subject: "mara", requirement: "Same courier.", required: true)
        let first = PipelineContinuityStore.surfacingObligations([intent([own])], rows: [handedOver("shot-2")])
        #expect(first[0].obligations.map(\.id) == ["courier", "continuity.jon", "continuity.kitchen", "continuity.parcel_torn"])
        #expect(first[0].obligations.map(\.kind) == [.characterIdentity, .characterIdentity, .locationAppearance, .stateVariant])
        #expect(first[0].obligations.allSatisfy(\.required))
        #expect(PipelineContinuityStore.surfacingObligations(first, rows: [handedOver("shot-2")]) == first)
        #expect(PipelineContinuityStore.surfacingObligations([intent([], mode: .imported)], rows: [handedOver("shot-2")])[0].obligations.isEmpty)
    }

    @Test func aSplitShotKeepsTheRowOfItsCopiedMomentAndCarriesTheStateForward() {
        func shot(_ id: String, _ moments: [(String, String)]) -> StoryboardTimingV1.PlannedShot {
            .init(id: id, primaryStepID: "step", startTicks: 0, durationTicks: 100,
                framing: .init(scale: "wide", composition: "center", cameraView: "frontal"),
                moments: moments.enumerated().map { .init(id: $1.0, offsetTicks: Int64($0), intent: $1.1) })
        }
        let before = [shot("a", [("m1", "Mara enters."), ("m2", "Jon takes the parcel.")])]
        let after = [shot("a", [("m1", "Mara enters."), ("m4", "Mara waits.")]), shot("b", [("m3", "Jon takes the parcel.")])]
        let rows = PipelineContinuityStore.carriedRows([opening("m1"), handedOver("m2")], from: before, to: after)
        #expect(rows == [opening("m1"), .init(targetID: "m4", shows: opening("m1").shows), handedOver("m3")])
    }

    @Test func onlyWorkflowsPublishedWithTheLedgerRequireIt() {
        func key(_ version: String?) -> HostWorkflowKey {
            .init(packID: version == nil ? nil : "musicvideo", packVersion: version, projectSchema: "musicvideo/3.0.0", manifestSchema: "",
                contractID: version == nil ? "core.production.v2" : "musicvideo.pipeline.v2", engineContract: 12)
        }
        #expect(!key("0.6.0").requiresContinuityLedger)
        #expect(key("0.7.0").requiresContinuityLedger)
        #expect(key(nil).requiresContinuityLedger)
    }

    /// The real Storyboard writer, approval check and generation check on one project.
    @Test func storyboardRowsAreStoredCheckedAndRequiredBeforeGeneration() async throws {
        let context = try await ProductionPlanningAcceptanceFixture.makeScript()
        defer { context.document.close() }
        try await ProductionPlanningAcceptanceFixture.approve("script", in: context)
        let board = try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: context)
        let root = context.dataRoot
        try PipelineContinuityStore.requireComplete(.storyboard, dataRoot: root)

        try write([opening("moment-1"), handedOver("moment-2", cause: nil)], board: board, in: context)
        #expect(throws: GateBlocked.self) { try PipelineContinuityStore.requireComplete(.storyboard, dataRoot: root) }
        try write([opening("moment-1")], board: try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false), in: context)
        #expect(throws: GateBlocked.self) { try PipelineContinuityStore.requireComplete(.storyboard, dataRoot: root) }
        let complete = try write([opening("moment-1"), handedOver("moment-2")],
            board: try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false), in: context)
        try PipelineContinuityStore.requireComplete(.storyboard, dataRoot: root)
        #expect(complete.references.contains { $0.role == ContinuityLedgerV1.artifactRole })
        // Rows survive a revision that does not mention them.
        let kept = try write(nil, board: complete, in: context)
        #expect(try PipelineContinuityStore.storyboardRows(kept.timing, dataRoot: root) == [opening("moment-1"), handedOver("moment-2")])

        #expect(throws: GateBlocked.self) { try PipelineContinuityStore.requirements(for: .moment("moment-2"), dataRoot: root) }
        try saveBible(tornSheets: [:], project: complete.storyboard.header.projectID, root: root)
        #expect(throws: GateBlocked.self) { try PipelineContinuityStore.requirements(for: .moment("moment-2"), dataRoot: root) }
        try saveBible(tornSheets: ["front": "bible/parcel-torn/front.png"], project: complete.storyboard.header.projectID, root: root)
        let result = try PipelineContinuityStore.requirements(for: .moment("moment-2"), dataRoot: root)
        #expect(result.isEnforced)
        #expect(result.subjects.map(\.path) == ["bible/mara/front.png", "bible/jon/front.png", "bible/kitchen/wide.png", "bible/parcel-torn/front.png"])
        #expect(result.stateText == "Torn parcel: The same parcel ripped open; condition: string missing; held by Jon.")
        #expect(result.predecessor?.momentID == "moment-1")
    }

    @discardableResult
    private func write(_ rows: [ContinuityRowV1]?, board: StoryboardBundleSnapshot,
                       in context: ProductionPlanningAcceptanceFixture.Context) throws -> StoryboardBundleSnapshot {
        let editor = context.editor
        guard let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: context.dataRoot, label: "Storyboard") else {
            throw GateBlocked("The Storyboard writer is busy.")
        }
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: context.dataRoot, id: lease) }
        let access = try PipelinePlanningWriteAccess(dataRoot: context.dataRoot, declaration: .init(packName: editor.declaredPluginName,
            binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract), phase: "storyboard")
        let timing = board.timing
        let proposal = PipelineStoryboardBundleWriter.Proposal(summary: board.storyboard.summary, steps: board.storyboard.steps,
            bindings: board.causality.bindings, timebase: timing.timebase, mode: timing.mode, rangeStartTicks: timing.rangeStartTicks,
            rangeDurationTicks: timing.rangeDurationTicks, audio: timing.audio, shots: timing.shots.map {
                .init(id: $0.id, primaryStepID: $0.primaryStepID, additionalStepIDs: $0.additionalStepIDs, startTicks: $0.startTicks,
                    durationTicks: $0.durationTicks, cameraID: $0.cameraID, framing: $0.framing, moments: $0.moments)
            }, continuity: rows)
        return try PipelineStoryboardBundleWriter.write(proposal, origin: .agentRevision, access: access)
    }

    private func saveBible(tornSheets: [String: String], project: String, root: URL) throws {
        for path in ["bible/mara/front.png", "bible/jon/front.png", "bible/parcel/front.png", "bible/parcel-torn/front.png", "bible/kitchen/wide.png"] {
            _ = try ProjectLocalFile.ensureDirectory((path as NSString).deletingLastPathComponent, dataRoot: root)
            try ProductionPlanningAcceptanceFixture.imageBytes(index: 0).write(to: root.appendingPathComponent(path))
        }
        let bible = try bible(project: project, tornSheets: tornSheets)
        try YAMLArtifactStore(dataRoot: root).save(bible, to: PipelineLayout.bibleFile)
        try JSONArtifactStore(dataRoot: root).save(BibleIdentityVariantsV1(project: project, revision: 1, variants: variants),
            to: PipelineLayout.bibleIdentityVariantsFile)
        try BibleEntityStateStoreV1.save(.init(project: project, revision: 1, states: states), bible: bible, variants: variants, dataRoot: root)
    }
}
