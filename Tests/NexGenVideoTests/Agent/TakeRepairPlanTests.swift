import Foundation
import Testing
@testable import NexGenEngine
@testable import NexGenVideo

@Suite("Actual repair-request changes")
struct TakeRepairPlanTests {
    private func input() -> GenerationInput {
        var input = GenerationInput(prompt: "Wide view.\nThe mouse turns left.", model: "first-model", duration: 4, aspectRatio: "16:9")
        input.promptShotId = "s001"; input.promptShotFingerprint = "plan"
        input.referenceImageAssetIds = ["reference-one"]
        input.compileRecipe = .init(intent: "Turn left.", setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "style")
        return input
    }

    @Test func aModelDialectChangeIsNotASecondCreativeChangeOrACleanRewrite() throws {
        let parent = input()
        var changed = parent
        changed.model = "second-model"
        changed.prompt = "Camera: wide. Action: mouse turning left."
        try TakeRepairPlan.validateChange(from: parent, to: changed, operation: .changeModel, revision: .v3_6_0)
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: changed, operation: .cleanRewriteWithModel, revision: .v3_6_0) }
        changed.compileRecipe = .init(intent: "One clear left turn, body fully visible.", setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "style")
        try TakeRepairPlan.validateChange(from: parent, to: changed, operation: .cleanRewriteWithModel, revision: .v3_6_0)
    }

    @Test func aSurgicalChangeCannotHideAnotherVariableOrBypassStop() throws {
        let parent = input()
        var changed = parent
        changed.referenceImageAssetIds = ["reference-two"]
        try TakeRepairPlan.validateChange(from: parent, to: changed, operation: .changeReference, revision: .v3_6_0)
        changed.duration = 8
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: changed, operation: .changeReference, revision: .v3_6_0) }
        try TakeRepairPlan.validateChange(from: parent, to: parent, operation: .reroll, revision: .v3_6_0)
        for operation in [TakeRepairPlan.Operation.stop, .simplifyShot, .rescueRange] {
            #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: parent, operation: operation, revision: .v3_6_0) }
        }
    }

    @Test func decisionAndCompilerMetadataCannotResetTheRollCounter() throws {
        let parent = input()
        var annotated = parent
        annotated.takeRepairPlanID = String(repeating: "a", count: 64)
        annotated.spendTransactionId = "another-transaction"
        annotated.createdAt = Date()
        annotated.intent = "An explanatory note."
        annotated.compileRecipe = nil
        #expect(try PipelineRenderTakeStore.promptRevision(parent) == PipelineRenderTakeStore.promptRevision(annotated))
        annotated.prompt += " The camera holds."
        #expect(try PipelineRenderTakeStore.promptRevision(parent) != PipelineRenderTakeStore.promptRevision(annotated))
    }

    @Test func aStoppedShotCannotLoseItsDecisionByDeletingThePointer() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let take = try fixture.take(input())
        let decision = try fixture.decision(take: take, operation: .stop)
        #expect(try TakeRepairPlan.current(shotID: "s001", dataRoot: fixture.root)?.id == decision)
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent(TakeRepairPlan.currentPath(shotID: "s001")))
        #expect(throws: (any Error).self) { try TakeRepairPlan.current(shotID: "s001", dataRoot: fixture.root) }
        #expect(try TakeRepairPlan.current(shotID: "s002", dataRoot: fixture.root) == nil)
    }

    @Test func rerollsKeepCleanRewriteEvidenceButAnUnrelatedPlanCannotClaimIt() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let parent = try fixture.take(input())
        var rewritten = input()
        rewritten.prompt = "Stable wide view. Mouse turns left."
        rewritten.model = "second-model"
        rewritten.compileRecipe = .init(intent: "One visible left turn.", setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "style")
        rewritten.takeRepairPlanID = try fixture.decision(take: parent, operation: .cleanRewriteWithModel)
        let clean = try fixture.take(rewritten)
        var repeated = rewritten
        repeated.takeRepairPlanID = try fixture.decision(take: clean, operation: .reroll)
        let reroll = try fixture.take(repeated)
        let evidence = try TakeRepairPlan.iterationEvidence(take: reroll, dataRoot: fixture.root)
        #expect(evidence.cleanRewrite)
        #expect(evidence.channel == "model")
        repeated.duration = 8
        let mismatched = try fixture.take(repeated)
        #expect(throws: (any Error).self) { try TakeRepairPlan.iterationEvidence(take: mismatched, dataRoot: fixture.root) }
    }

    @Test func aRepairMayRemoveALineButNeverRaisesTheWordCount() throws {
        let parent = input()
        var removed = parent
        removed.prompt = "The mouse turns left."
        try TakeRepairPlan.validateChange(from: parent, to: removed, operation: .revisePrompt, revision: .v3_6_0)
        var grown = parent
        grown.prompt = "Wide view.\nThe small grey mouse turns left."
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: grown, operation: .revisePrompt, revision: .v3_6_0) }
        var changed = parent
        changed.prompt = "Wide view.\nThe mouse turns right."
        try TakeRepairPlan.validateChange(from: parent, to: changed, operation: .revisePrompt, revision: .v3_6_0)
        var twoRemoved = parent
        twoRemoved.prompt = ""
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: twoRemoved, operation: .revisePrompt, revision: .v3_6_0) }
        var rewrite = parent
        rewrite.model = "second-model"
        rewrite.compileRecipe = .init(intent: "One clear left turn, body fully visible.", setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "style")
        rewrite.prompt = "Camera: wide. Action: mouse turning left."
        try TakeRepairPlan.validateChange(from: parent, to: rewrite, operation: .cleanRewriteWithModel, revision: .v3_6_0)
        rewrite.prompt = "Camera: wide and steady. Action: the mouse turning left."
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: rewrite, operation: .cleanRewriteWithModel, revision: .v3_6_0) }
    }

    @Test func aSteeringChangeIsANewRecipeContextUnlessOneFailedBatchAxisKeepsTheWordBudget() throws {
        let parent = input()
        let camera = PromptSteeringV1(axis: .camera, reason: .failedBatch, basis: "The camera drifted in three of four rolls.")
        func steered(_ prompt: String, _ steering: [PromptSteeringV1]) -> GenerationInput {
            var next = parent
            next.prompt = prompt
            next.compileRecipe = .init(intent: "Turn left.", setting: "", lighting: "", style: "", preserveComposition: false,
                                       styleFingerprint: "style", steering: steering)
            return next
        }
        let canon = steered("Wide view.\nThe mouse turns right.", [.init(axis: .camera, reason: .canon, basis: "Canon: a locked-off camera.")])
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: canon, operation: .revisePrompt, revision: .v3_6_0) }
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: steered(parent.prompt, [camera]), operation: .reroll, revision: .v3_6_0) }
        var reference = steered(parent.prompt, [camera])
        reference.referenceImageAssetIds = ["reference-two"]
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: reference, operation: .changeReference, revision: .v3_6_0) }
        let repaired = steered("The mouse turns left.\nCamera holds.", [camera])
        try TakeRepairPlan.validateChange(from: parent, to: repaired, operation: .revisePrompt, revision: .v3_6_0)
        #expect(TakeRepairPlan.failedBatchSteeringAxis(from: parent.compileRecipe, to: repaired.compileRecipe) == .camera)
        let longer = steered("The mouse turns left.\nThe camera holds perfectly still.", [camera])
        #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: longer, operation: .revisePrompt, revision: .v3_6_0) }
    }

    @Test func failedBatchSteeringNeedsAFailureOfItsOwnAxis() throws {
        try TakeRepairPlan.requireFailedBatch(for: .camera, observed: "camera")
        try TakeRepairPlan.requireFailedBatch(for: .continuityLocks, observed: "identity")
        for (axis, observed) in [(PromptSteeringAxisV1.camera, "identity"), (.continuityLocks, "camera"), (.matchActionCue, "camera"),
                                 (.rescueCut, "identity")] as [(PromptSteeringAxisV1, String)] {
            let error = #expect(throws: ToolError.self) { try TakeRepairPlan.requireFailedBatch(for: axis, observed: observed) }
            #expect(error?.message.contains("failed on \(observed)") == true)
        }
        #expect(throws: ToolError.self) { try TakeRepairPlan.requireFailedBatch(for: .camera, observed: nil) }
    }

    @Test func aRepeatedTakeQuotesTheUsersFindingOrRestsOnItsOwnLook() throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try YAMLArtifactStore(dataRoot: fixture.root).save(ProjectMeta(project: "demo", mode: .generic), to: PipelineLayout.projectFile)
        let bytes = Data("a filmed turn".utf8)
        let take = try fixture.take(input(), bytes: bytes)
        let history = GenerationRunHistory(home: fixture.root, dataRoot: fixture.root, runs: [.init(order: "one", createdAt: Date(), type: .video,
            input: input(), package: nil, delivered: true,
            outputs: [.init(assetID: take.generationEventID, url: fixture.root.appendingPathComponent(take.output.path))])])
        func refusal(_ finding: String, receipt: String? = nil) -> String? {
            var next = input()
            next.retake = .init(previousAssetID: take.generationEventID, previousSHA256: take.output.sha256, cause: .chance, finding: finding,
                change: nil, observationReceiptID: receipt)
            do { try GenerationRetake.requireChecked(target: .take(shotID: "s001"), input: next, history: history); return nil }
            catch { return error.localizedDescription }
        }
        #expect(refusal("The mouse turns too late.")?.contains("not recorded") == true)
        #expect(refusal("The mouse turns too late.", receipt: "inspected") == nil)
        try fixture.review(take)
        #expect(refusal("The mouse turns too late.", receipt: "inspected")?.contains("The face changes.") == true)
        #expect(refusal("The user saw this: the face changes.") == nil)
        // A finding longer than the field is quoted as far as the field reaches.
        let long = String(repeating: "The face changes again. ", count: 20)
        try fixture.review(take, observation: long)
        #expect(refusal(String(long.prefix(GenerationRetake.maximumFindingLength))) == nil)
    }

    @Test func withoutADecisionAKnowledge382TakeIsNotRepeatedWithALongerPrompt() throws {
        func refusal(_ prompt: String, _ revision: ProductionKnowledgeRevisionV1, plan: String = "plan", decision: String? = nil,
                     madeUnder previousDecision: String? = nil) throws -> String? {
            let fixture = try Fixture(revision)
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            try YAMLArtifactStore(dataRoot: fixture.root).save(ProjectMeta(project: "demo", mode: .generic), to: PipelineLayout.projectFile)
            let take = try fixture.take(input(), bytes: Data("a filmed turn".utf8))
            var made = input()
            made.takeRepairPlanID = previousDecision
            let history = GenerationRunHistory(home: fixture.root, dataRoot: fixture.root, runs: [.init(order: "one", createdAt: Date(), type: .video,
                input: made, package: nil, delivered: true,
                outputs: [.init(assetID: take.generationEventID, url: fixture.root.appendingPathComponent(take.output.path))])])
            var next = input()
            next.prompt = prompt
            next.promptShotFingerprint = plan
            next.retake = .init(previousAssetID: take.generationEventID, previousSHA256: take.output.sha256, cause: .wording,
                finding: "The mouse turns too late.", change: "The turn starts at once.", observationReceiptID: "inspected")
            do {
                try GenerationRetake.requireChecked(target: .take(shotID: "s001"), input: next, history: history, decisionID: decision)
                return nil
            } catch { return error.localizedDescription }
        }
        let longer = "Wide view.\nThe small grey mouse turns left at once."
        #expect(try refusal(longer, .v3_8_2)?.contains("recorded repair decision") == true)
        #expect(try refusal("Wide view.\nThe mouse turns now.", .v3_8_2) == nil)
        #expect(try refusal(longer, .v3_8_2, decision: "about-this-take") == nil)
        #expect(try refusal(longer, .v3_8_2, decision: "about-this-take", madeUnder: "an-earlier-one") == nil)
        // The checked take already ran under the decision, which was made about an older and longer prompt.
        #expect(try refusal(longer, .v3_8_2, decision: "about-an-older-take", madeUnder: "about-an-older-take")?.contains("recorded repair decision") == true)
        #expect(try refusal("Wide view.\nThe mouse turns now.", .v3_8_2, decision: "about-an-older-take", madeUnder: "about-an-older-take") == nil)
        #expect(try refusal(longer, .v3_6_0, decision: "about-an-older-take", madeUnder: "about-an-older-take") == nil)
        #expect(try refusal(longer, .v3_8_2, plan: "new-plan") == nil)
        #expect(try refusal(longer, .v3_6_0) == nil)
    }

    @Test func withoutADecisionFailedBatchSteeringRestsOnTheBatchItFollows() throws {
        let fixture = try Fixture(.v3_8_2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try YAMLArtifactStore(dataRoot: fixture.root).save(ProjectMeta(project: "demo", mode: .generic), to: PipelineLayout.projectFile)
        let take = try fixture.take(input())
        let revision = try PipelineRenderTakeStore.promptRevision(take.generationInput)
        func accepted(rejected axis: String?, steering: PromptSteeringReasonV1 = .failedBatch) throws -> Bool {
            var next = input()
            next.prompt = "Wide view.\nCamera holds."
            next.compileRecipe = .init(intent: "Turn left.", setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "style",
                steering: [.init(axis: .camera, reason: steering, basis: "The camera drifted in three of four rolls.")])
            let rolls = (0..<4).map { TakeIterationRollV1(eventID: "roll-\($0)", promptRevisionID: revision, reviewed: axis != nil, rejectedAxis: axis) }
            let result = try TakeIterationAssessmentV1.assess(rolls: rolls,
                currentPromptRevisionID: PipelineRenderTakeStore.promptRevision(next), policy: .init())
            do { try TakeRepairPlan.requireObservedSteering(next, shotID: "s001", result: result, dataRoot: fixture.root); return true }
            catch is ToolError { return false }
        }
        #expect(try accepted(rejected: "camera"))
        #expect(try !accepted(rejected: "identity"))
        #expect(try !accepted(rejected: nil))
        #expect(try accepted(rejected: nil, steering: .canon))
    }

    @Test func aKnowledge382RepairKeepsEveryProtectedPassage() throws {
        let parent = input()
        var next = parent
        next.prompt = "Wide view.\nThe mouse turns right."
        let note = TakeRepairPlan.RevisionNote(protectedPassages: ["Wide view."])
        try TakeRepairPlan.validateChange(from: parent, to: next, operation: .revisePrompt, note: note, revision: .v3_8_2)
        let turn = TakeRepairPlan.RevisionNote(protectedPassages: ["The mouse turns left."])
        do {
            try TakeRepairPlan.validateChange(from: parent, to: next, operation: .revisePrompt, note: turn, revision: .v3_8_2)
            Issue.record("A repair that lost a protected passage must not be sent.")
        } catch let error as ToolError {
            #expect(error.message.contains("The mouse turns left."))
        }
        try TakeRepairPlan.validateChange(from: parent, to: next, operation: .revisePrompt, note: turn, revision: .v3_6_0)

        var rewrite = parent
        rewrite.model = "second-model"
        rewrite.compileRecipe = .init(intent: "One clear left turn.", setting: "", lighting: "", style: "", preserveComposition: false, styleFingerprint: "style")
        rewrite.prompt = "Wide view. One clear turn."
        try TakeRepairPlan.validateChange(from: parent, to: rewrite, operation: .cleanRewriteWithModel, note: note, revision: .v3_8_2)
        #expect(throws: (any Error).self) {
            try TakeRepairPlan.validateChange(from: parent, to: rewrite, operation: .cleanRewriteWithModel, note: turn, revision: .v3_8_2)
        }
    }

    @Test func aKnowledge382VideoPromptGrowsOnlyWithARecordedNeed() throws {
        let parent = input()
        let need = TakeRepairPlan.RevisionNote(longerPromptNeed: "The trigger was never named.")
        var changed = parent
        changed.prompt = "Wide view.\nA door slams and the mouse turns left."
        var added = parent
        added.prompt = "Wide view.\nA door slams.\nThe mouse turns left."
        for grown in [changed, added] {
            try TakeRepairPlan.validateChange(from: parent, to: grown, operation: .revisePrompt, note: need, revision: .v3_8_2)
            #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: grown, operation: .revisePrompt, revision: .v3_8_2) }
            #expect(throws: (any Error).self) { try TakeRepairPlan.validateChange(from: parent, to: grown, operation: .revisePrompt, note: need, revision: .v3_6_0) }
        }
    }

    @Test func aModelOrReferenceChangeKeepsTheLengthAndTheProtectedPassagesToo() throws {
        let parent = input()
        let need = TakeRepairPlan.RevisionNote(longerPromptNeed: "The new model needs the trigger named.")
        let kept = TakeRepairPlan.RevisionNote(protectedPassages: ["The mouse turns left."])
        var model = parent
        model.model = "second-model"
        var reference = parent
        reference.referenceImageAssetIds = ["reference-two"]
        let changes: [(GenerationInput, TakeRepairPlan.Operation)] = [(model, .changeModel), (reference, .changeReference)]
        for (changed, operation) in changes {
            func validate(_ prompt: String, note: TakeRepairPlan.RevisionNote?, revision: ProductionKnowledgeRevisionV1 = .v3_8_2) throws {
                var next = changed
                next.prompt = prompt
                try TakeRepairPlan.validateChange(from: parent, to: next, operation: operation, note: note, revision: revision)
            }
            let longer = "Camera: a wide view. Action: The mouse turns left."
            try validate(longer, note: need)
            #expect(throws: (any Error).self) { try validate(longer, note: kept) }
            try validate(longer, note: nil, revision: .v3_6_0)
            try validate("Wide. The mouse turns left.", note: kept)
            #expect(throws: (any Error).self) { try validate("Wide. The mouse turning left.", note: kept) }
            try validate(parent.prompt, note: kept)
        }
    }

    @Test func aDecisionWithoutNotesKeepsItsStoredKeys() throws {
        let plan = TakeRepairPlan(schema: "take-repair-plan/v1", takeID: "take", reviewSHA256: "review", operation: .reroll,
            reason: "Roll variance.", policy: .init(), decidedBy: "native-user", decidedAt: "fixture")
        let stored = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(plan)) as? [String: Any])
        #expect(Set(stored.keys) == ["schema", "takeID", "reviewSHA256", "operation", "reason", "policy", "decidedBy", "decidedAt"])
        #expect(try JSONDecoder().decode(TakeRepairPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    @Test func everyOfferedSentenceIsAnExactQuoteOfThePrompt() {
        let prompt = "Wide view.\nThe mouse turns left. The mouse turns left.\n—\n[0–2 s] It stops: \"No.\""
        let sentences = TakeRepairPlan.sentences(of: prompt)
        #expect(sentences.prefix(2) == ["Wide view.", "The mouse turns left."])
        #expect(Set(sentences).count == sentences.count)
        #expect(ProductionTakePolicyV1.passageMissingFromSource(sentences, sourcePrompt: prompt) == nil)
    }

    @Test func evidenceInstructionsReachOnlyKnowledge382Projects() throws {
        func instructions(_ revision: ProductionKnowledgeRevisionV1) throws -> String {
            let fixture = try Fixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: fixture.root)
            return try #require(try TakeRepairPlan.runtimeInstructions(phase: "render", dataRoot: fixture.root))
        }
        let older = try instructions(.v3_6_0), current = try instructions(.v3_8_2)
        #expect(!older.contains("required_results"))
        #expect(current.hasPrefix(older))
        #expect(current.contains("required_results") && current.contains("keep_and_check") && current.contains("longer_prompt_need"))
    }

    private struct Fixture {
        let root: URL
        init(_ revision: ProductionKnowledgeRevisionV1 = .v3_6_0) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try ProductionPlanningAcceptanceFixture.pin(revision, dataRoot: root)
        }
        func write(_ data: Data, at path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func take(_ input: GenerationInput, bytes video: Data? = nil) throws -> PipelineRenderTakeV1 {
            let event = UUID().uuidString
            var manifest = RenderManifest(project: "demo", phase: "final")
            record(&manifest, shotId: "s001", output: "media/\(event).mp4", costEur: 1, phase: "final")
            let entry = try #require(manifest.entries["s001"])
            let output = RenderPublishedArtifactV1(path: "media/\(event).mp4", sha256: video.map { FileDigest.sha256(of: $0) } ?? String(repeating: "b", count: 64))
            if let video { try write(video, at: output.path) }
            let proof = RenderShotProvenanceProofV1(project: "demo", phase: "final", shotID: "s001", renderEntry: entry,
                renderProofEntry: .init(shotId: "s001", output: output.path, outputSha256: output.sha256,
                    providerPrompt: input.prompt, generationModel: input.model), routingProofEntry: nil,
                frames: nil, lastFrame: nil, outputs: [output])
            let bytes = try JSONEncoder().encode(proof)
            let artifact = RenderPublishedArtifactV1(path: "proofs/\(event).json", sha256: FileDigest.sha256(of: bytes))
            try write(bytes, at: artifact.path)
            let prepared = try PipelineRenderTakeStore.prepare(completed: .init(eventID: event, generationInput: input),
                provenance: artifact, shotProof: proof, manifest: manifest, shotID: "s001", dataRoot: root)
            for file in prepared.files { try write(file.data, at: file.path) }
            return try PipelineRenderTakeStore.take(id: #require(prepared.takeID), dataRoot: root)
        }
        @discardableResult func review(_ take: PipelineRenderTakeV1, observation: String = "The face changes.") throws -> String {
            let review = TakeReview(schema: "take-review/v1", takeID: take.id, outputSHA256: take.output.sha256,
                durationValue: 4, durationTimescale: 1, reviewer: "native-user", findings: [
                    .init(pass: .identity, verdict: .rejected, observation: observation, startSeconds: 0, endSeconds: 4)
                ], reviewedAt: "fixture")
            let bytes = try JSONEncoder().encode(review)
            let hash = FileDigest.sha256(of: bytes)
            for path in ["renders/takes/reviews/\(take.id)/\(hash).v1.json", TakeReview.path(takeID: take.id)] { try write(bytes, at: path) }
            return hash
        }
        func decision(take: PipelineRenderTakeV1, operation: TakeRepairPlan.Operation) throws -> String {
            let reviewHash = try review(take)
            let plan = TakeRepairPlan(schema: "take-repair-plan/v1", takeID: take.id, reviewSHA256: reviewHash,
                operation: operation, reason: "Observed identity drift.", policy: .init(), decidedBy: "native-user", decidedAt: "fixture")
            let bytes = try JSONEncoder().encode(plan)
            let id = FileDigest.sha256(of: bytes)
            try write(bytes, at: TakeRepairPlan.archivePath(id: id))
            try write(bytes, at: TakeRepairPlan.currentPath(shotID: "s001"))
            return id
        }
    }
}
