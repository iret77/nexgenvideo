import Foundation
import Testing
@testable import NexGenEngine

@Suite("Scene continuity plan")
struct SceneContinuityPlanV1Tests {
    private struct Shot {
        var scene = "kitchen"
        var mode = ExecutionSourceModeV1.generated
        var action = "The cook lifts the lid."
    }

    private func id(_ number: Int) -> String { String(format: "shot-00000000-0000-0000-0000-%012d", number) }

    private func reference(_ id: String, _ path: String) -> CanonicalArtifactReferenceV1 {
        .init(id: id, role: "test", path: path, sha256: String(repeating: "0", count: 64))
    }

    private func projection(_ shots: [Shot], chains: [Int: Int] = [:]) -> ProductionPlanProjectionV1 {
        let draft = reference("draft", ShotPlanningDraftV1.versionPath(1)), board = reference("board", StoryboardTimingV1.versionPath(1))
        let context = reference("context", ShotPlanningPromotionV1.creativeContextPath(revision: 1))
        var executions: [ExecutionShotV1] = []
        var timings: [ProductionPlanProjectionV1.ShotTiming] = []
        var bindings: [ProductionPlanProjectionV1.EditorialBinding] = []
        for (index, shot) in shots.enumerated() {
            let shotID = id(index + 1)
            executions.append(.init(id: shotID, sourceMode: shot.mode, startState: .init(summary: "Start"),
                endState: .init(summary: "End"), primaryAction: shot.action, camera: .init(movementID: "static"), renderability: .green))
            timings.append(.init(shotID: shotID, startTicks: Int64(index) * 48, durationTicks: 48))
            bindings.append(.init(shotID: shotID, sceneID: shot.scene))
        }
        let links = chains.sorted { $0.key < $1.key }.map { chain in
            ProductionPlanProjectionV1.ChainBinding(shotID: id(chain.key), kind: .frameContinuation, predecessorShotID: id(chain.value))
        }
        return ProductionPlanProjectionV1(
            header: .init(projectID: "fixture", revision: 1, origin: .agentProposal, inputs: [draft, board]),
            timebase: .init(ticksPerSecond: 24, fpsNumerator: 24), mode: .generic,
            executionPlan: .init(id: "plan", projectID: "fixture", creativeContext: context, shots: executions),
            timings: timings, sourceBindings: [], draftReference: draft, storyboardReference: board,
            editorialBindings: bindings, chains: links)
    }

    private func line(_ number: Int, _ size: SceneFramingSizeV1 = .wide, at position: String? = nil,
                      extras: [SceneExtrasV1] = [], sides: [SceneFixedSideV1] = []) -> SceneShotContinuityV1 {
        .init(shotID: id(number), framingSize: size, cameraPosition: position ?? "Mark \(number), toward the stove",
              background: "The stove and the back door.", extras: extras, fixedSides: sides)
    }

    private func scene(_ lines: [SceneShotContinuityV1], id: String = "kitchen") -> SceneContinuityV1 {
        .init(sceneID: id, groundPlan: "The stove stands on the north wall, the door on the east wall.",
              timeAndLight: "Evening, rain, key light from the window on the west wall.", shots: lines)
    }

    private func boundary(_ outgoing: Int, _ kind: SceneBoundaryV1.Kind = .cut, angle: Bool = true,
                          exception: String? = nil) -> SceneBoundaryV1 {
        .init(outgoingShotID: id(outgoing), incomingShotID: id(outgoing + 1), kind: kind, changesCameraAngle: angle,
              handover: "The lid stays in the right hand; the lift goes on.", directedException: exception)
    }

    private func problems(_ draft: SceneContinuityDraftV1?, _ plan: ProductionPlanProjectionV1, waived: Set<String> = []) -> [String] {
        SceneContinuityPlanValidatorV1.problems(draft, projection: plan, waivedSceneIDs: waived)
    }

    private func bound(_ draft: SceneContinuityDraftV1) -> SceneContinuityPlanV1 {
        .init(projectID: "fixture", planRevision: 1, planSHA256: String(repeating: "0", count: 64),
              scenes: draft.scenes, boundaries: draft.boundaries)
    }

    private func dataRoot(_ revision: ProductionKnowledgeRevisionV1) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("shotlist"), withIntermediateDirectories: true)
        try ProductionKnowledgePinStoreV1.pinNewProject(dataRoot: url, revision: revision)
        return url
    }

    /// Writes stand-in Shot List bytes and a plan bound to them.
    private func store(_ draft: SceneContinuityDraftV1, in root: URL) throws {
        let bytes = Data("shot list".utf8)
        try bytes.write(to: root.appendingPathComponent(ProductionPlanProjectionV1.versionPath(1)))
        let plan = SceneContinuityPlanV1(projectID: "fixture", planRevision: 1, planSHA256: FileDigest.sha256(of: bytes),
            scenes: draft.scenes, boundaries: draft.boundaries)
        try JSONEncoder().encode(plan).write(to: root.appendingPathComponent(SceneContinuityPlanV1.versionPath(1)))
    }

    @Test func aFullSizeStepSkipsHalfSizes() {
        #expect(SceneFramingSizeV1.wide.isFullSizeStep(to: .full))
        #expect(SceneFramingSizeV1.medium.isFullSizeStep(to: .closeUp))
        #expect(!SceneFramingSizeV1.medium.isFullSizeStep(to: .mediumCloseUp))
        #expect(!SceneFramingSizeV1.closeUp.isFullSizeStep(to: .mediumCloseUp))
        #expect(!SceneFramingSizeV1.extremeCloseUp.isFullSizeStep(to: .insert))
        #expect(SceneFramingSizeV1.insert.isFullSizeStep(to: .closeUp))
    }

    @Test func aCompletePlanPassesAndEveryGapNamesItsRow() {
        let plan = projection([Shot(), Shot(), Shot(scene: "yard")])
        let kitchen = scene([line(1), line(2)]), yard = scene([line(3)], id: "yard")
        let complete = SceneContinuityDraftV1(scenes: [kitchen, yard], boundaries: [boundary(1), boundary(2, .ellipsis)])
        #expect(problems(complete, plan).isEmpty)

        #expect(problems(nil, plan).count == 2)
        #expect(problems(.init(scenes: [kitchen], boundaries: complete.boundaries), plan).allSatisfy { $0.contains("yard") })
        #expect(problems(.init(scenes: [scene([line(1)]), yard], boundaries: complete.boundaries), plan)
            == ["Scene kitchen has no line for Shot 2 (\(id(2)))."])
        #expect(problems(.init(scenes: [scene([line(2), line(1)]), yard], boundaries: complete.boundaries), plan).count == 1)
        #expect(problems(.init(scenes: complete.scenes, boundaries: [boundary(1)]), plan)
            == ["Shot 2 (\(id(2))) to Shot 3 (\(id(3))): this boundary has no row."])
        #expect(problems(.init(scenes: complete.scenes, boundaries: complete.boundaries + [boundary(1)]), plan).count == 1)
        let blank = SceneContinuityV1(sceneID: "yard", groundPlan: " ", timeAndLight: "", shots: [line(3, at: "  ")])
        #expect(problems(.init(scenes: [kitchen, blank], boundaries: complete.boundaries), plan).count == 3)
    }

    @Test func extrasAndFixedSidesAreConcreteAndBelongToTheBody() {
        let plan = projection([Shot()])
        func check(extras: [SceneExtrasV1] = [], sides: [SceneFixedSideV1] = []) -> Int {
            problems(.init(scenes: [scene([line(1, extras: extras, sides: sides)])], boundaries: []), plan).count
        }
        let strap = SceneFixedSideV1(subjectID: "cook", detail: "Towel over the shoulder", side: .left)
        #expect(check(extras: [.init(count: 2, place: "at the door", activity: "carrying crates")], sides: [strap]) == 0)
        #expect(check(extras: [.init(count: 0, place: "at the door", activity: "carrying crates")]) == 1)
        #expect(check(extras: [.init(count: 2, place: "at the door", activity: " ")]) == 1)
        #expect(check(sides: [.init(subjectID: "cook", detail: "Towel, camera left", side: .left)]) == 1)
        #expect(check(sides: [.init(subjectID: "cook", detail: "Towel on the shoulder nearest the camera", side: .left)]) == 1)
        #expect(check(sides: [.init(subjectID: "cook", detail: "Camera bag on the hip", side: .right)]) == 0)
        #expect(check(sides: [strap, .init(subjectID: "cook", detail: "towel over the  shoulder", side: .right)]) == 1)
    }

    @Test func aContinuationFollowsTheShotPlanningChain() {
        let chained = projection([Shot(), Shot()], chains: [2: 1]), separate = projection([Shot(), Shot()])
        func draft(_ boundary: SceneBoundaryV1) -> SceneContinuityDraftV1 { .init(scenes: [scene([line(1), line(2)])], boundaries: [boundary]) }
        #expect(problems(draft(boundary(1, .continuation, angle: false)), chained).isEmpty)
        #expect(problems(draft(boundary(1, .continuation, angle: false)), separate).count == 1)
        #expect(problems(draft(boundary(1)), chained).count == 1)
        #expect(problems(draft(boundary(1, .continuation, angle: false, exception: "Jump here.")), chained).count == 1)
    }

    @Test func aWaiverCoversOnlyTheScenesItNamesAndImportedScenesNeedNoPlan() {
        let plan = projection([Shot(), Shot(scene: "yard"), Shot(scene: "archive", mode: .imported)])
        let yard = SceneContinuityDraftV1(scenes: [scene([line(2)], id: "yard")], boundaries: [boundary(2)])
        #expect(problems(yard, plan, waived: ["kitchen"]).isEmpty)
        #expect(problems(nil, plan, waived: ["kitchen", "yard"]).isEmpty)
        #expect(problems(nil, plan, waived: ["kitchen"]).map { $0.contains("yard") } == [true])
        #expect(!problems(yard, plan).isEmpty)
        #expect(problems(nil, projection([Shot(mode: .imported)])).isEmpty)
        #expect(problems(nil, projection([Shot(mode: .aiEnhanced)])).count == 1)
    }

    @Test func aCutNeedsAFullSizeStepANewAngleOrTheDirectorsWords() {
        let plan = projection([Shot(), Shot(action: "The steam rises.")])
        func codes(_ sizes: [SceneFramingSizeV1], _ boundary: SceneBoundaryV1) -> [String] {
            let draft = SceneContinuityDraftV1(scenes: [scene([line(1, sizes[0]), line(2, sizes[1])])], boundaries: [boundary])
            return SceneContinuityAuditV1.findings(projection: plan, plan: bound(draft), videoModelByShotID: [:]).map(\.code)
        }
        #expect(codes([.medium, .mediumCloseUp], boundary(1, angle: false)) == ["CUT_WITHOUT_CHANGE"])
        #expect(codes([.medium, .medium], boundary(1, .ellipsis, angle: false)) == ["CUT_WITHOUT_CHANGE"])
        #expect(codes([.medium, .closeUp], boundary(1, angle: false)).isEmpty)
        #expect(codes([.medium, .medium], boundary(1)).isEmpty)
        #expect(codes([.medium, .medium], boundary(1, angle: false, exception: "Jump cut on the lid.")).isEmpty)
        #expect(codes([.medium, .medium], boundary(1, .continuation, angle: false)).isEmpty)

        let directed = SceneContinuityDraftV1(scenes: [scene([line(1, .medium), line(2, .medium)])],
            boundaries: [boundary(1, angle: false, exception: "Jump cut on the lid.")])
        let unapproved = SceneContinuityAuditV1.findings(projection: plan, plan: bound(directed), videoModelByShotID: [:],
                                                         shotListApproved: false)
        #expect(unapproved.map(\.code) == ["CUT_WITHOUT_CHANGE"])
        #expect(unapproved.first?.message.contains("once the Shot List is approved") == true)
    }

    @Test func theSameViewOfTheSameActionIsRepeatedCoverage() {
        let shots = [Shot(), Shot(action: "The steam rises."), Shot()]
        func findings(_ third: SceneShotContinuityV1, chains: [Int: Int] = [:]) -> [Finding] {
            let draft = SceneContinuityDraftV1(scenes: [scene([line(1, at: "At the stove"), line(2), third])], boundaries: [boundary(1), boundary(2)])
            return SceneContinuityAuditV1.findings(projection: projection(shots, chains: chains), plan: bound(draft), videoModelByShotID: [:])
        }
        let repeated = findings(line(3, at: "at the  stove"))
        #expect(repeated.map(\.code) == ["REPEATED_COVERAGE"])
        #expect(repeated.first?.level == .error)
        #expect(repeated.first?.shotId == id(3))
        #expect(repeated.first?.message.hasPrefix("Shot 3 repeats Shot 1") == true)
        #expect(findings(line(3, .closeUp, at: "At the stove")).isEmpty)
        #expect(findings(line(3, at: "At the back door")).isEmpty)
        #expect(findings(line(3, at: "At the stove"), chains: [2: 1, 3: 2]).isEmpty)
    }

    @Test func oneSceneKeepsOneVideoModelAndVersion() {
        let plan = projection([Shot(), Shot(), Shot(scene: "yard")])
        func findings(_ models: [String]) -> [Finding] {
            SceneContinuityAuditV1.findings(projection: plan, plan: nil,
                videoModelByShotID: Dictionary(uniqueKeysWithValues: models.enumerated().map { (id($0.offset + 1), $0.element) }))
        }
        let mixed = findings(["bytedance/seedance-2.5/image-to-video", "bytedance/seedance-2.6/image-to-video"])
        #expect(mixed.map(\.level) == [.warn])
        #expect(mixed.first?.message.contains("seedance-2.5") == true && mixed.first?.message.contains("seedance-2.6") == true)
        #expect(mixed.first?.message.contains("kitchen") == true)
        #expect(findings(["bytedance/seedance-2.5/image-to-video", "runway/seedance2_5", "fal-ai/veo3"]).isEmpty)
        #expect(findings(["fal-ai/bytedance/seedance/v1/pro/image-to-video", "fal-ai/kling-video/v1/pro/image-to-video"]).count == 1)
    }

    @Test func onlyAnEvidenceDoctrineProjectReadsOrRequiresThePlan() throws {
        let plan = projection([Shot()])
        let draft = SceneContinuityDraftV1(scenes: [scene([line(1)])], boundaries: [])
        let current = try dataRoot(.v3_8_2), older = try dataRoot(.v3_6_0)
        defer { for root in [current, older] { try? FileManager.default.removeItem(at: root) } }

        #expect(try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: current) == nil)
        #expect(throws: GateBlocked.self) { try SceneContinuityPlanStoreV1.requireCurrent(projection: plan, dataRoot: current) }
        #expect(try SceneContinuityPlanStoreV1.requireCurrent(projection: plan, dataRoot: older) == nil)

        for root in [current, older] { try store(draft, in: root) }
        #expect(try SceneContinuityPlanStoreV1.requireCurrent(projection: plan, dataRoot: current)?.draft == draft)
        #expect(try SceneContinuityPlanStoreV1.load(dataRoot: current).line(for: id(1))?.framingSize == .wide)
        #expect(try SceneContinuityPlanStoreV1.artifactPaths(projection: plan, dataRoot: current) == [SceneContinuityPlanV1.versionPath(1)])
        #expect(try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: older) == nil)
        #expect(try SceneContinuityPlanStoreV1.artifactPaths(projection: plan, dataRoot: older).isEmpty)

        try Data("another shot list".utf8).write(to: current.appendingPathComponent(ProductionPlanProjectionV1.versionPath(1)))
        #expect(throws: GateBlocked.self) { try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: current) }
    }

    @Test func theWaiverLogKeepsTheDirectorsDecisions() throws {
        let plan = projection([Shot(), Shot(scene: "yard")])
        let current = try dataRoot(.v3_8_2), older = try dataRoot(.v3_6_0)
        defer { for root in [current, older] { try? FileManager.default.removeItem(at: root) } }
        func waiver(_ scenes: [String], _ words: String = "Skip it, we improvise.", reviewer: String = ScenePlanWaiverV1.directorReviewer) -> ScenePlanWaiverV1 {
            .init(sceneIDs: scenes, directorWords: words, recordedAt: "2026-12-21T00:00:00Z", reviewer: reviewer)
        }
        try SceneContinuityPlanStoreV1.record([waiver(["kitchen"])], dataRoot: current)
        #expect(throws: GateBlocked.self) { try SceneContinuityPlanStoreV1.requireCurrent(projection: plan, dataRoot: current) }
        try SceneContinuityPlanStoreV1.record([waiver(["kitchen"], "Rewritten.")], dataRoot: current)
        try SceneContinuityPlanStoreV1.record([waiver(["yard"], "This one too.")], dataRoot: current)
        #expect(try SceneContinuityPlanStoreV1.requireCurrent(projection: plan, dataRoot: current) == nil)
        #expect(try SceneContinuityPlanStoreV1.waivers(dataRoot: current)?.entries.map(\.directorWords) == ["Skip it, we improvise.", "This one too."])

        // The latest decision about a scene counts, and the log keeps every step.
        let keep = ScenePlanWaiverV1(sceneIDs: ["kitchen", "attic"], directorWords: "Keep the plan.", recordedAt: "2026-12-22T00:00:00Z", revokesWaiver: true)
        #expect(try SceneContinuityPlanStoreV1.record([keep], dataRoot: current))
        #expect(try SceneContinuityPlanStoreV1.waivedSceneIDs(dataRoot: current) == ["yard"])
        #expect(throws: GateBlocked.self) { try SceneContinuityPlanStoreV1.requireCurrent(projection: plan, dataRoot: current) }
        #expect(try !SceneContinuityPlanStoreV1.record([keep], dataRoot: current))
        #expect(try SceneContinuityPlanStoreV1.record([waiver(["kitchen"], "Skip it after all.")], dataRoot: current))
        let log = try #require(try SceneContinuityPlanStoreV1.waivers(dataRoot: current))
        #expect(log.entries.count == 4 && log.inForce["kitchen"]?.directorWords == "Skip it after all.")

        // A log written before revocations existed stays readable.
        let earlier = #"{"schema":"scene-plan-waiver-log/v1","entries":[{"scene_ids":["kitchen"],"director_words":"Skip it.","recorded_at":"2026-12-21T00:00:00Z","reviewer":"native-user"}]}"#
        #expect(try JSONDecoder().decode(ScenePlanWaiverLogV1.self, from: Data(earlier.utf8)).inForce.keys.sorted() == ["kitchen"])

        for refused in [waiver([]), waiver(["cellar"], " "), waiver(["cellar"], reviewer: "agent")] {
            #expect(throws: GateBlocked.self) { try SceneContinuityPlanStoreV1.record([refused], dataRoot: current) }
        }
        #expect(throws: GateBlocked.self) { try SceneContinuityPlanStoreV1.record([waiver(["kitchen"])], dataRoot: older) }
    }
}
