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
    private func handoverBindings(extra: [FrameReferenceBindingV1] = []) throws -> [FrameReferenceBindingV1] {
        let planned = [binding("mara", path: "bible/mara/front.png"), binding("jon", path: "bible/jon/front.png")]
        let sheet = PipelineContinuityRequirements.Subject(kind: .prop, entityID: "parcel", shownEntityID: "parcel_torn", holderEntityID: "jon",
            isStateSheet: true, viewID: "front", path: "bible/parcel-torn/front.png", sha256: String(repeating: "b", count: 64))
        let bound = PipelineFrameContinuity.requiringStateSheets(.init(isEnforced: true, stateText: "", subjects: [sheet], predecessor: nil),
            canon: try canon(), planned: planned + extra)
        let anchors = PipelineFrameContinuity.anchors(shotID: "shot-2", role: "start", rows: [opening("shot-1"), handedOver("shot-2")],
            order: ["shot-1", "shot-2"], predecessorShotID: "shot-1", canon: try canon(), planned: bound) { shotID, role in
                shotID == "shot-1" && role == "start"
                    ? Frame(shotID: shotID, role: role, path: "frames/shot-1.png", sha256: String(repeating: "c", count: 64)) : nil
            }
        return bound + anchors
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

    @Test func anOptionalReferenceToTheStateSheetBecomesRequired() throws {
        let look = binding("", path: "bible/parcel-torn/front.png", required: false, role: "look")
        let plan = PipelineFrameContinuity.plan(shotID: "shot-2", capacity: 2, bindings: try handoverBindings(extra: [look]), deficits: [])
        #expect(!plan.isExecutable)
        #expect(plan.deficits.first?.requirementID.contains("state-sheet-parcel_torn") == true)
        #expect(plan.optionalDrops.allSatisfy { $0.path != "bible/parcel-torn/front.png" })
    }

    @Test func thePredecessorKeepsOnlyTheLookOfAPropWithANewHolder() throws {
        let passed = ContinuityRowV1(targetID: "shot-2", shows: [.init(kind: .character, entityID: "jon"),
            .init(kind: .prop, entityID: "parcel", stateID: "parcel", holderEntityID: "jon", holding: .held)])
        let anchors = PipelineFrameContinuity.anchors(shotID: "shot-2", role: "start", rows: [opening("shot-1"), passed], order: ["shot-1", "shot-2"],
            predecessorShotID: "shot-1", canon: try canon(), planned: []) { shotID, role in
                shotID == "shot-1" && role == "start" ? Frame(shotID: shotID, role: role, path: "frames/shot-1.png", sha256: "") : nil
            }
        #expect(anchors.first?.purpose.contains("only the look of Parcel") == true)
    }

    @Test func theShotListNamesEveryElementAndStateOfEachBoundary() throws {
        // Jon enters at the end and holds the torn parcel there.
        let row = ContinuityRowV1(targetID: "shot-1", shows: opening("shot-1").shows,
            ends: [.init(kind: .character, entityID: "jon"), handedOver("shot-1").shows[3]])
        func shot(start: [String] = ["mara", "kitchen", "parcel"], end: [String] = ["mara", "kitchen", "jon", "parcel_torn"],
                  blocking: [String] = ["mara", "jon"], mode: ExecutionSourceModeV1 = .generated) -> ExecutionShotV1 {
            .init(id: "shot-1", sourceMode: mode, startState: .init(summary: "Start", entityStateIDs: start),
                endState: .init(summary: "End", entityStateIDs: end), primaryAction: "Jon takes the parcel.",
                camera: .init(movementID: "static", framingID: "wide"), blocking: blocking.map { .init(entityID: $0, relation: "at the table") },
                renderability: .green, acceptance: [])
        }
        func deficits(_ value: ExecutionShotV1) throws -> [ContinuityDeficitV1] {
            PipelineContinuityStore.planDeficits(shot: value, rows: [row], canon: try canon())
        }
        #expect(try deficits(shot()).isEmpty)
        #expect(try deficits(shot(start: ["mara", "kitchen", "parcel_torn"], end: ["mara", "kitchen", "jon", "parcel"])).map(\.entityID)
            == ["parcel_torn", "parcel", "parcel", "parcel_torn"])
        let empty = try deficits(shot(start: [], end: []))
        #expect(empty.map(\.entityID) == ["mara", "kitchen", "parcel", "mara", "kitchen", "jon", "parcel_torn"])
        #expect(try deficits(shot(start: [], end: [], mode: .imported)) == empty)
        let unknown = try deficits(shot(start: ["mara", "kitchen", "parcel", "parcel_burnt"]))
        #expect(unknown.map(\.entityID) == ["parcel_burnt"])
        #expect(try deficits(shot(blocking: [])).map(\.entityID) == ["mara", "jon"])
        let stranger = try deficits(shot(blocking: ["mara", "jon", "bystander"]))
        #expect(stranger.map(\.entityID) == ["bystander"])
        #expect(stranger.first?.detail.contains("no element or state of the Bible") == true)
        // Leaving out the holder at a boundary names it as the holder of its prop.
        let holder = try deficits(shot(end: ["mara", "kitchen", "parcel_torn"]))
        #expect(holder.map(\.entityID) == ["jon"])
        #expect(holder.first?.detail.contains("leaves out Jon, who holds Torn parcel at the end") == true)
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

    @Test func aNeighbourWithAnotherViewIsNoReferenceForANewView() throws {
        func shot(_ id: String, view: String) -> StoryboardTimingV1.PlannedShot {
            .init(id: id, primaryStepID: "step", startTicks: 0, durationTicks: 24, cameraID: nil,
                  framing: .init(scale: "wide", composition: id, cameraView: view), moments: [])
        }
        func anchors(_ views: [String], cameras: [ExecutionCameraPlanV1]? = nil, role: String = "start",
                     ends: [String: ProductionFrameBoundaryV1] = [:]) throws -> [String] {
            let shots = views.enumerated().map { shot("shot-\($0.offset + 1)", view: $0.element) }
            let last = try #require(shots.last?.id)
            let excluded = PipelineFrameContinuity.neighboursWithAnotherView(shotID: last, role: role, shots: shots,
                cameras: Dictionary(uniqueKeysWithValues: shots.enumerated().map {
                    ($0.element.id, cameras?[$0.offset] ?? .init(movementID: CameraMovement.static.rawValue, placement: "At the door"))
                }), endBoundaries: ends)
            return PipelineFrameContinuity.anchors(shotID: last, role: role, rows: shots.map { opening($0.id) }, order: shots.map(\.id),
                predecessorShotID: shots.dropLast().last?.id, canon: try canon(), planned: [], excluding: excluded) { shotID, role in
                    shotID != last && role == (ends.isEmpty ? "start" : "end")
                        ? Frame(shotID: shotID, role: role, path: "frames/\(shotID).png", sha256: "") : nil
                }.map(\.path)
        }
        #expect(try anchors(["frontal", "Frontal"]) == ["frames/shot-1.png"])
        #expect(try anchors(["frontal", "from behind"]).isEmpty)
        // A frame that is not adjacent may still prove an identity.
        #expect(try anchors(["frontal", "frontal", "from behind"]) == ["frames/shot-1.png"])

        // The same angle from another position, endpoint or height is another view.
        func camera(_ placement: String?, to endpoint: String? = nil) -> ExecutionCameraPlanV1 {
            .init(movementID: endpoint == nil ? CameraMovement.static.rawValue : CameraMovement.dollyIn.rawValue, placement: placement, endpoint: endpoint)
        }
        func end(_ height: String?) -> ProductionFrameBoundaryV1 {
            .init(characterCount: 0, characterPositions: "", gaze: "", visibleZones: [], framing: "wide", cameraAngle: "frontal", cameraHeight: height)
        }
        let views = ["frontal", "frontal"]
        #expect(try anchors(views, cameras: [camera("At the door"), camera("At the door")]) == ["frames/shot-1.png"])
        #expect(try anchors(views, cameras: [camera("At the door"), camera("At the window")]).isEmpty)
        func endAnchors(_ cameras: [ExecutionCameraPlanV1], _ heights: [String?]) throws -> [String] {
            try anchors(views, cameras: cameras, role: "end", ends: ["shot-1": end(heights[0]), "shot-2": end(heights[1])])
        }
        let moves = [camera("At the door", to: "At the table"), camera("At the window", to: "At the table")]
        #expect(try endAnchors(moves, ["eye level", "eye level"]) == ["frames/shot-1.png"])
        #expect(try endAnchors(moves, ["eye level", "at the floor"]).isEmpty)
        #expect(try endAnchors([moves[0], camera("At the door", to: "At the stove")], ["eye level", "eye level"]).isEmpty)
        let unplanned = ExecutionCameraPlanV1(movementID: CameraMovement.dollyIn.rawValue, placement: "At the door")
        #expect(try endAnchors([unplanned, unplanned], ["eye level", "eye level"]).isEmpty)
    }

    @Test func eachBoundaryFrameUsesOnlyTheStateItShows() throws {
        let row = ContinuityRowV1(targetID: "shot-1", shows: opening("shot-1").shows, ends: [handedOver("shot-1").shows[3]])
        let bindings = [binding("mara", path: "bible/mara/front.png"), binding("parcel", path: "bible/parcel/front.png", role: "prop"),
                        binding("parcel_torn", path: "bible/parcel-torn/front.png", role: "stateVariant")]
        let start = PipelineFrameContinuity.shownAtBoundary(bindings, row: row, role: "start", canon: try canon())
        let end = PipelineFrameContinuity.shownAtBoundary(bindings, row: row, role: "end", canon: try canon())
        #expect(start.map(\.path) == ["bible/mara/front.png", "bible/parcel/front.png"])
        #expect(end.map(\.path) == ["bible/mara/front.png", "bible/parcel-torn/front.png"])
        let arrival = ContinuityRowV1(targetID: "shot-1", shows: [.init(kind: .character, entityID: "mara")], ends: [handedOver("shot-1").shows[3]])
        let empty = PipelineFrameContinuity.shownAtBoundary(bindings, row: arrival, role: "start", canon: try canon())
        #expect(empty.map(\.path) == ["bible/mara/front.png"])
    }

    @Test func aStateBindingLeavesTheBoundaryThatDoesNotShowItWhateverItsPath() throws {
        let row = ContinuityRowV1(targetID: "shot-1", shows: opening("shot-1").shows, ends: [handedOver("shot-1").shows[3]])
        let inherited = binding("parcel_torn", path: "bible/parcel/front.png", role: "stateVariant")
        let start = PipelineFrameContinuity.shownAtBoundary([binding("mara", path: "bible/mara/front.png"), inherited],
            row: row, role: "start", canon: try canon())
        #expect(start.map(\.entityID) == ["mara"])
        // The base parcel is another state of an element the row shows only torn.
        let base = PipelineFrameContinuity.shownAtBoundary([binding("parcel", path: "bible/parcel/front.png", role: "prop")],
            row: handedOver("shot-2"), role: "start", canon: try canon())
        #expect(base.isEmpty)
    }

    @Test func oneImageForTwoObligationsKeepsBothRolesInThePrompt() {
        let look = binding("mara", path: "bible/mara/front.png", role: "look")
        let identity = binding("mara", path: "bible/mara/front.png", role: "characterIdentity")
        let merged = PipelineFrameContinuity.mergingSameImage([look, identity, identity])
        #expect(merged.count == 1)
        #expect(PipelineFrameContinuity.roles(of: merged[0]) == ["look", "characterIdentity"])
        let hint = PromptComposer.frameReferenceHints(merged)
        #expect(hint == ["defines look and characterIdentity <mara>, view front; Identity"])
    }

    @Test func onlySubmittedAnchorsOfAFinishedFrameAreVerified() throws {
        let anchor = FrameReferenceBindingV1(path: "frames/gone.png", sha256: String(repeating: "c", count: 64),
            role: PipelineFrameContinuity.anchorRole, entityID: "mara", viewID: "start", purpose: "Earlier approved frame",
            requirementIDs: ["earlier-frame-shot-1-start"], isRequired: false, priority: 1)
        struct Missing: Error {}
        let omitted = FrameReferencePlanV1(shotID: "shot-2", maxReferenceImages: 1, bindings: [binding("mara", path: "bible/mara/front.png")],
            optionalDrops: [anchor], deficits: [])
        #expect(try PipelineFrameContinuity.recordedAnchors(omitted) { _ in throw Missing() } == [anchor])
        let submitted = FrameReferencePlanV1(shotID: "shot-2", maxReferenceImages: 2, bindings: [binding("mara", path: "bible/mara/front.png"), anchor],
            optionalDrops: [], deficits: [])
        #expect(throws: Missing.self) { try PipelineFrameContinuity.recordedAnchors(submitted) { _ in throw Missing() } }
    }

    @Test func aRevisionWithoutNewRowsKeepsTheEarlierOnesOfItsTargets() throws {
        let rows = [opening("shot-1"), opening("shot-2")]
        let kept = try PipelineContinuityStore.ledgerFile(.shotPlanning, supplied: nil, previous: rows, targetIDs: ["shot-1"],
            projectID: "demo", revision: 2)
        #expect(kept.rows == [opening("shot-1")])
        #expect(kept.reference.id == "continuity-shotPlanning")
    }

    @Test func theSameSheetOfTwoObligationsTakesOnePlace() {
        let own = binding("mara", path: "bible/mara/front.png"), derived = binding("mara", path: "bible/mara/front.png")
        let merged = PipelineFrameContinuity.mergingSameImage([own, binding("parcel", path: "bible/parcel/front.png", role: "prop"), derived])
        #expect(merged.map(\.path) == ["bible/mara/front.png", "bible/parcel/front.png"])
        #expect(merged[0].requirementIDs == own.requirementIDs + derived.requirementIDs)
        #expect(merged[0].purpose == own.purpose)
    }

    @Test func rowsSurfaceAsRequiredObligationsWithoutDuplicates() {
        let framing = StoryboardTimingV1.FramingIntent(scale: "wide", composition: "center", cameraView: "frontal")
        func intent(_ obligations: [ShotPlanningDraftV1.Obligation], mode: SourceMode = .generated) -> ShotPlanningDraftV1.ShotIntent {
            .init(shotID: "shot-2", sourceMode: mode, camera: .init(framing: framing, movement: .static), obligations: obligations)
        }
        let own = ShotPlanningDraftV1.Obligation(id: "courier", kind: .characterIdentity, subject: "mara", requirement: "Same courier.", required: true)
        let first = PipelineContinuityStore.surfacingObligations([intent([own])], rows: [handedOver("shot-2")])
        #expect(first[0].obligations.map(\.id) == ["courier", "continuity.mara", "continuity.jon", "continuity.kitchen", "continuity.parcel_torn"])
        let same = PipelineContinuityStore.surfacingObligations([intent([own])], rows: [opening("shot-2")])
        #expect(same[0].obligations.map(\.id) == ["courier", "continuity.mara", "continuity.kitchen", "continuity.parcel"])
        #expect(first[0].obligations.map(\.kind) == [.characterIdentity, .characterIdentity, .characterIdentity, .locationAppearance, .stateVariant])
        let everyObligationRequired = first[0].obligations.allSatisfy(\.required)
        #expect(everyObligationRequired)
        #expect(PipelineContinuityStore.surfacingObligations(first, rows: [handedOver("shot-2")]) == first)
        #expect(PipelineContinuityStore.surfacingObligations([intent([], mode: .imported)], rows: [handedOver("shot-2")])[0].obligations.isEmpty)
    }

    @Test func aSplitShotKeepsTheRowOfItsCopiedMomentAndCarriesTheStateForward() {
        func shot(_ id: String, _ moments: [(String, String)]) -> StoryboardTimingV1.PlannedShot {
            .init(id: id, primaryStepID: "step", startTicks: 0, durationTicks: 100,
                framing: .init(scale: "wide", composition: "center", cameraView: "frontal"),
                moments: moments.enumerated().map { .init(id: $1.0, offsetTicks: Int64($0), intent: $1.1) })
        }
        let after = [shot("a", [("m1", "Mara enters."), ("m4", "Mara waits.")]), shot("b", [("m3", "Jon takes the parcel.")])]
        let rows = PipelineContinuityStore.carriedRows([opening("m1"), handedOver("m2")], origins: ["m3": "m2"], to: after)
        #expect(rows == [opening("m1"), .init(targetID: "m4", shows: opening("m1").shows), handedOver("m3")])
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

        // A sketch keeps proving the state it was made for.
        let sketched = try await ProductionPlanningAcceptanceFixture.attachSketches(in: context)
        #expect(throws: PlanningProposalRejected.self) { try write([opening("moment-1"), opening("moment-2")], board: sketched, in: context) }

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
