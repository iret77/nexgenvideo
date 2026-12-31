import Foundation
import Testing
@testable import NexGenEngine
@testable import NexGenVideo

@MainActor
@Suite("Take evidence for required results")
struct TakeRequirementTests {
    private let action = TakeReview.Requirement(kind: .acceptance, id: "lands", requirement: "Mara lands the jump", severity: "error")
    private let sling = TakeReview.Requirement(kind: .fixedSide, id: "mara/sling/left", requirement: "sling, on mara's own left side", severity: "error")

    private func result(_ requirement: TakeReview.Requirement, _ verdict: TakeReview.RequirementVerdict,
                        _ start: Double = 1.5, _ end: Double = 2.5) -> TakeReview.RequirementResult {
        verdict == .open ? .init(requirement: requirement)
            : .init(requirement: requirement, verdict: verdict, observation: "Observed.", startSeconds: start, endSeconds: end)
    }

    private func passes(_ count: Int = 6, seconds: Double = 4) -> [TakeReview.Finding] {
        TakeReview.Pass.allCases.prefix(count).map {
            .init(pass: $0, verdict: .conforms, observation: "Observed \($0.rawValue).", startSeconds: 0, endSeconds: seconds)
        }
    }

    private func review(_ results: [TakeReview.RequirementResult]?, findings: [TakeReview.Finding]? = nil,
                        takeID: String = "take", sha256: String = "output") -> TakeReview {
        .init(schema: "take-review/v1", takeID: takeID, outputSHA256: sha256, durationValue: 4, durationTimescale: 1,
              reviewer: "native-user", requirements: results, findings: findings ?? passes(), reviewedAt: "fixture")
    }

    @Test func onlyATakeWithEveryRequiredResultSeenIsAccepted() throws {
        let complete = review([result(action, .seen), result(sling, .seen)])
        try complete.validate()
        #expect(complete.accepted)

        let unfinished = review([result(action, .seen), result(sling, .open)], findings: [])
        try unfinished.validate()
        #expect(unfinished.state == .open)
        #expect(!unfinished.accepted)
        #expect(unfinished.rejectedAxis == nil)
        #expect(review([result(action, .seen)], findings: passes(3)).state == .open)

        let missing = review([result(action, .missing), result(sling, .open)], findings: [])
        try missing.validate()
        #expect(missing.state == .rejected)
        #expect(missing.rejectedAxis == .timing)
        #expect(review([result(action, .seen), result(sling, .missing)]).rejectedAxis == .continuity)
    }

    @Test func aDecidedResultNeedsAnObservationAndARangeInsideTheTake() {
        var unobserved = result(action, .seen)
        unobserved.observation = " "
        #expect(throws: (any Error).self) { try review([unobserved]).validate() }
        #expect(throws: (any Error).self) { try review([result(action, .seen, 3, 5)]).validate() }
        #expect(throws: (any Error).self) { try review([result(action, .missing, 2, 2)]).validate() }
    }

    @Test func aRecordedRejectionCanBeTakenBackToUndecided() {
        let open = [result(action, .open), result(sling, .open)]
        let rejected = review([result(action, .missing), result(sling, .open)], findings: [])
        #expect(TakeReview.canSave(open, findings: [], duration: 4, over: rejected))
        #expect(!TakeReview.canSave(open, findings: [], duration: 4, over: nil))
        #expect(!TakeReview.canSave(open, findings: [], duration: 4, over: review(open, findings: [])))
        #expect(TakeReview.canSave([result(action, .missing)], findings: [], duration: 4, over: nil))
        #expect(!TakeReview.canSave([result(action, .missing, 3, 5)], findings: [], duration: 4, over: rejected))
    }

    @Test func aSavedRangeNamesTheResultALaterTakeReviewPutsOutsideIt() {
        let range = ReviewedTakeRange.Range(startFrame: 24, endFrame: 72, fps: 24)
        var saved = TakeRangeReviewView.Saved()
        #expect(saved.problem(with: range) == nil)
        saved.isChecked = true
        #expect(saved.problem(with: range) != nil)
        saved.takeReview = review([result(action, .seen, 1.5, 2.5)])
        #expect(saved.problem(with: range) == nil)
        saved.takeReview = review([result(action, .seen, 2.5, 3.5)])
        #expect(saved.problem(with: range)?.contains(action.requirement) == true)
    }

    @Test func aSavedRangeStandsForItsShotOnlyOnceTheLengthIsKnown() {
        let range = ReviewedTakeRange.Range(startFrame: 0, endFrame: 100, fps: 25)
        var saved = TakeRangeReviewView.Saved()
        #expect(!saved.canStandForShot(range, timelineFPS: 25))
        saved.isChecked = true
        saved.shotLength = .init(frames: 100, fps: 25)
        #expect(saved.canStandForShot(range, timelineFPS: 25))
        saved.shotLength = .init(frames: 125, fps: 25)
        #expect(!saved.canStandForShot(range, timelineFPS: 25))
        // A plan that cannot be read says so instead of offering the range.
        let unread = ReviewedTakeRange.ShotLength.read(shotID: "shot",
            dataRoot: FileManager.default.temporaryDirectory.appendingPathComponent("no-plan-" + UUID().uuidString))
        saved.shotLength = unread.length
        saved.lengthProblem = unread.problem
        #expect(saved.shotProblem(with: range, timelineFPS: 25) != nil)
        #expect(!saved.canStandForShot(range, timelineFPS: 25))
    }

    @Test func aReviewWithoutRequiredResultsKeepsItsMeaningAndItsBytes() throws {
        let older = review(nil)
        try older.validate()
        #expect(older.accepted)
        #expect(older.checked(against: nil).accepted)
        #expect(throws: (any Error).self) { try review(nil, findings: passes(3)).validate() }
        let stored = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(older)) as? [String: Any])
        #expect(Set(stored.keys) == ["schema", "takeID", "outputSHA256", "durationValue", "durationTimescale", "reviewer", "findings", "reviewedAt"])
    }

    @Test func aChangedPlanMakesTheStoredResultStale() {
        let reviewed = review([result(action, .seen)])
        #expect(reviewed.checked(against: [action]).accepted)
        let reworded = TakeReview.Requirement(kind: .acceptance, id: "lands", requirement: "Mara lands on both feet", severity: "error")
        for current in [[reworded], [action, sling], []] {
            let stale = reviewed.checked(against: current)
            #expect(stale.state == .planChanged)
            #expect(!stale.accepted)
        }
        #expect(review(nil).checked(against: [action]).state == .planChanged)
    }

    @Test func aTrimNamesTheRequiredResultItWouldCutOff() {
        func problem(_ review: TakeReview?, _ start: Double, _ end: Double) -> String? {
            TakeReview.rangeProblem(review: review, startSeconds: start, endSeconds: end, tolerance: 1.0 / 24)
        }
        let seen = review([result(action, .seen), result(sling, .seen, 0, 4)])
        #expect(problem(seen, 1, 3) == nil)
        #expect(problem(seen, 2, 4)?.contains(action.requirement) == true)
        #expect(problem(seen, 0, 2)?.contains(action.requirement) == true)
        #expect(problem(review([result(sling, .seen, 0, 1)]), 2, 3)?.contains(sling.requirement) == true)
        #expect(problem(review([result(action, .missing)]), 1, 3)?.contains(action.requirement) == true)
        #expect(problem(review([result(action, .open)]), 1, 3) != nil)
        #expect(problem(nil, 1, 3) != nil)
    }

    @Test func aTrimKeepsEveryFrameOfAnActionAndOneFrameOfASide() {
        func problem(_ requirement: TakeReview.Requirement, _ start: Double, _ end: Double, used: [Range<Double>],
                     frameSeconds: Double = 1.0 / 25) -> String? {
            TakeReview.rangeProblem(review: review([result(requirement, .seen, start, end)]), usedSeconds: used, frameSeconds: frameSeconds)
        }
        #expect(problem(action, 2, 2.03, used: [0..<2]) != nil)
        #expect(problem(action, 2, 2.03, used: [0..<2.04]) == nil)
        #expect(problem(action, 0, 2.04, used: [0..<2]) != nil)
        #expect(problem(action, 0.04, 2, used: [0.08..<2]) != nil)
        #expect(problem(sling, 2, 2.03, used: [0..<2]) != nil)
        #expect(problem(sling, 2, 2.03, used: [2..<3]) == nil)

        let ntsc = 1001.0 / 30000
        #expect(problem(action, 0.1 + 0.2, 90 * ntsc, used: [0..<(90 * ntsc)], frameSeconds: ntsc) == nil)
        #expect(problem(action, 0, 90 * ntsc, used: [0..<(89 * ntsc)], frameSeconds: ntsc) != nil)

        #expect(problem(action, 1, 3, used: [2..<4, 0..<2]) == nil)
        #expect(problem(action, 1, 3, used: [0..<1.96, 2..<4])?.contains(action.requirement) == true)
        #expect(problem(sling, 1, 3, used: [0..<1, 2.96..<4]) == nil)
        #expect(problem(action, 1, 3, used: [])?.contains(action.requirement) == true)
    }

    @Test func aResultThatHoldsThroughoutSurvivesAShorterCut() {
        func problem(throughout: Bool, used: Range<Double>) -> String? {
            var light = result(.init(kind: .acceptance, id: "light", requirement: "Low side light", severity: "error"), .seen, 0, 4)
            light.holdsThroughout = throughout
            return TakeReview.rangeProblem(review: review([light]), usedSeconds: [used], frameSeconds: 1.0 / 25)
        }
        #expect(problem(throughout: true, used: 1..<3) == nil)
        #expect(problem(throughout: false, used: 1..<3)?.contains("Low side light") == true)
        #expect(problem(throughout: true, used: 4..<5)?.contains("Low side light") == true)
    }

    @Test func aTakeIsNotReviewedWithDamagedOrMissingFormatSettings() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makeScript(presentation: .editorSession)
        defer { fixture.document.close() }
        let editor = fixture.document.editorViewModel
        let home = try #require(editor.workingRoot)
        #expect(editor.declaredProductionContract == .current)
        for settings in [#"{"productionContract":{"id":"core.production.v2"}}"#, "{}"] {
            try Data(settings.utf8).write(to: home.appendingPathComponent(ProjectPluginSettings.filename))
            await #expect(throws: ProjectFormatSettingsUnavailableError.self) {
                _ = try await TakeReview.capture(takeID: "take", home: home, editor: editor)
            }
        }
    }

    @Test func theCurrentPlanDecidesWhatAStoredTakeStillNeeds() async throws {
        let fixture = try await ProductionPlanningAcceptanceFixture.makePromotion(knowledge: .v3_6_0)
        defer { fixture.document.close() }
        let root = fixture.dataRoot
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: root)
        let shot = try #require(projection.shots.first)
        #expect(try TakeReview.requiredResults(shotID: shot.id, dataRoot: root) == nil)

        try ProductionPlanningAcceptanceFixture.pin(.v3_8_2, dataRoot: root)
        let withoutPlan = try TakeReview.requiredResults(shotID: shot.id, dataRoot: root)
        #expect(withoutPlan?.map(\.id) == shot.acceptance.map(\.id))
        let revision = projection.header.revision
        let plan = SceneContinuityPlanV1(projectID: projection.header.projectID, planRevision: revision,
            planSHA256: try FileDigest.sha256(of: ProjectLocalFile.resolve(ProductionPlanProjectionV1.versionPath(revision), dataRoot: root)),
            scenes: [.init(sceneID: "scene", groundPlan: "One room.", timeAndLight: "Midday.", shots: [
                .init(shotID: shot.id, framingSize: .wide, cameraPosition: "At the door.", background: "The wall.",
                      fixedSides: [.init(subjectID: "mara", detail: "sling", side: .left)])])], boundaries: [])
        try write(JSONEncoder().encode(plan), at: SceneContinuityPlanV1.versionPath(revision), root: root)
        let required = try #require(try TakeReview.requiredResults(shotID: shot.id, dataRoot: root))
        #expect(required.map(\.kind) == Array(repeating: TakeReview.Requirement.Kind.acceptance, count: shot.acceptance.count) + [.fixedSide])

        var takes: [PipelineRenderTakeV1] = []
        for _ in 0..<4 { takes.append(try makeTake(shotID: shot.id, root: root)) }
        for take in takes {
            try store(review(required.map { result($0, .missing) }, findings: [], takeID: take.id, sha256: take.output.sha256), root: root)
        }
        let last = takes[3]
        try store(review(required.map { result($0, .open) }, findings: [], takeID: last.id, sha256: last.output.sha256), root: root)
        let pending = try TakeRepairPlan.assessment(input: last.generationInput, dataRoot: root, policy: .init())
        #expect(pending.iterations.first?.pendingReviews == 1)
        #expect(pending.iterations.first?.failedAxis == nil)
        try store(review(required.map { result($0, .missing) }, findings: [], takeID: last.id, sha256: last.output.sha256), root: root)
        #expect(try TakeRepairPlan.assessment(input: last.generationInput, dataRoot: root, policy: .init()).iterations.first?.failedAxis == "timing")

        try store(review(required.map { result($0, .seen) }, takeID: last.id, sha256: last.output.sha256), root: root)
        #expect(try TakeReview.load(take: last, dataRoot: root)?.accepted == true)
        let inside = try storeRange(take: last, frames: 24..<72, root: root)
        #expect(try ReviewedTakeRange.load(id: inside, dataRoot: root).takeID == last.id)
        let cutting = try storeRange(take: last, frames: 0..<48, root: root)
        do {
            _ = try ReviewedTakeRange.load(id: cutting, dataRoot: root)
            Issue.record("A range that cuts off a required result must not stand for the shot.")
        } catch let error as ToolError {
            #expect(error.message.contains(required[0].requirement))
        }

        try store(review(shot.acceptance.map {
            result(.init(kind: .acceptance, id: $0.id, requirement: $0.requirement, severity: $0.severity), .seen)
        }, takeID: last.id, sha256: last.output.sha256), root: root)
        #expect(try TakeReview.load(take: last, dataRoot: root)?.state == .planChanged)
    }

    @Test func aKnowledge360ProjectAsksForNoRequiredResults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ProjectPluginSettings.setProductionContract(.current, projectURL: root)
        try ProductionPlanningAcceptanceFixture.pin(.v3_6_0, dataRoot: root)
        let take = try makeTake(shotID: "s001", project: "demo", root: root)
        try store(review(nil, takeID: take.id, sha256: take.output.sha256), root: root)
        #expect(try TakeReview.requiredResults(shotID: "s001", dataRoot: root) == nil)
        #expect(try TakeReview.load(take: take, dataRoot: root)?.accepted == true)
        #expect(try ReviewedTakeRange.load(id: storeRange(take: take, frames: 0..<24, root: root), dataRoot: root).takeID == take.id)
    }

    private func write(_ data: Data, at path: String, root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func store(_ review: TakeReview, root: URL) throws {
        let bytes = try JSONEncoder().encode(review)
        try write(bytes, at: "renders/takes/reviews/\(review.takeID)/\(FileDigest.sha256(of: bytes)).v1.json", root: root)
        try write(bytes, at: TakeReview.path(takeID: review.takeID), root: root)
    }

    private func storeRange(take: PipelineRenderTakeV1, frames: Range<Int>, root: URL) throws -> String {
        let range = ReviewedTakeRange(schema: "reviewed-take-range/v1", takeID: take.id, source: take.output,
            range: .init(startFrame: frames.lowerBound, endFrame: frames.upperBound, fps: 24), sourceDurationValue: 4,
            sourceDurationTimescale: 1, reviewer: "native-user", findings: passes(seconds: Double(frames.count) / 24), reviewedAt: "fixture")
        let bytes = try JSONEncoder().encode(range)
        let id = FileDigest.sha256(of: bytes)
        try write(bytes, at: ReviewedTakeRange.path(id: id), root: root)
        return id
    }

    private func makeTake(shotID: String, project: String? = nil, root: URL) throws -> PipelineRenderTakeV1 {
        let project = try project ?? YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        var input = GenerationInput(prompt: "Mara jumps across the gap.", model: "fixture-model", duration: 4, aspectRatio: "16:9")
        input.promptShotId = shotID
        input.promptShotFingerprint = "plan"
        let event = UUID().uuidString
        var manifest = RenderManifest(project: project, phase: "final")
        record(&manifest, shotId: shotID, output: "media/\(event).mp4", costEur: 1, phase: "final")
        let output = RenderPublishedArtifactV1(path: "media/\(event).mp4", sha256: FileDigest.sha256(of: Data(event.utf8)))
        let proof = RenderShotProvenanceProofV1(project: project, phase: "final", shotID: shotID,
            renderEntry: try #require(manifest.entries[shotID]),
            renderProofEntry: .init(shotId: shotID, output: output.path, outputSha256: output.sha256,
                providerPrompt: input.prompt, generationModel: input.model), routingProofEntry: nil,
            frames: nil, lastFrame: nil, outputs: [output])
        let bytes = try JSONEncoder().encode(proof)
        let artifact = RenderPublishedArtifactV1(path: "proofs/\(event).json", sha256: FileDigest.sha256(of: bytes))
        try write(bytes, at: artifact.path, root: root)
        let prepared = try PipelineRenderTakeStore.prepare(completed: .init(eventID: event, generationInput: input),
            provenance: artifact, shotProof: proof, manifest: manifest, shotID: shotID, dataRoot: root)
        for file in prepared.files { try write(file.data, at: file.path, root: root) }
        return try PipelineRenderTakeStore.take(id: #require(prepared.takeID), dataRoot: root)
    }
}
