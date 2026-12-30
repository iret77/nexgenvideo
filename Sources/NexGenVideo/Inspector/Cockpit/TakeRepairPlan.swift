import Foundation
import NexGenEngine

struct TakeRepairPlan: Codable, Sendable, Equatable {
    static func runtimeInstructions(phase: String, dataRoot: URL) throws -> String? {
        guard phase == "render" else { return nil }
        let instructions = """
        Take iteration contract: get_render_manifest exposes recorded takes, attributed review findings, native iteration_decisions and iteration_excess_rolls. Count observed prompt-revision batches, not imagined model failures. Default four rolls per prompt; three or four observed failures on the same axis fail that iteration even with one accepted outlier. One or two failures, or failures spread over several axes, are roll variance: reroll, do not touch the prompt; once such a batch is reviewed, another batch of the unchanged prompt may run. Rolls beyond a lowered roll limit do not change the verdict and are reported, never hidden. Repair one line per iteration (remove, change or add) and never raise the prompt's word count. Three complete same-axis failed iterations require a clean rewrite, never longer than the prompt that failed, and another control channel. Pending review is not a failed iteration. Two clean failed iterations across two channels allow investigation of a model/route limit, not a claim of universal impossibility. The host validates the actual request against the native decision before budget reservation and provider dispatch. A stop, rescue or simplify decision must not trigger another generation. Use the existing spend approval; no iteration policy grants spending authority. Approved canon changes require explicit rewind. Native range review can retain independently inspected coverage without accepting a rejected whole take. Never invent local edit support absent from the actual route.
        Drafts and production take: draft (preview) takes run in the shot's planned take length. get_render_manifest for the final phase reports each shot's production_take. draft_to_final means the route offers Draft mode and the approved draft roll was rendered in it: the production take is the Draft→Final render of that roll (generate_video with draftTakeId), with the draft's prompt, references, duration and seed unchanged; the draft's approval carries over, and the render's review only confirms it kept the approved draft before it is selected. new_generation means the locked prompt is generated again at target resolution and full planned length; that take is a new roll and is approved on its own. Never extend a draft into the production take. redraft_required lists approved shots whose approved take used an asset that has since been replaced: an asset swap is never a drop-in, draft those shots again before calling them done.
        """
        return try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine
            ? instructions + "\n" + evidenceRuntimeInstructions : instructions
    }

    private static let evidenceRuntimeInstructions = """
        Take evidence (knowledge 3.8.2): a take is accepted only when every result the approved plan requires of its shot was seen in it. get_render_manifest lists them for each reviewed take as required_results with verdict, observation and range. A missing result rejects the take before any ranking and counts on the timing axis, a detail on the wrong side of the body on the continuity axis. review_status open means the review is unfinished and plan_changed means the requirements changed since; neither is a rejection. A source range stands for the shot only when it contains every required result. Look at the footage first and separate what was seen from what may have caused it, then read the prompt.
        Protected repairs: keep_and_check in an iteration decision holds the passages that worked, the fault, the suspected cause and what to check. Carry every protected passage over word for word, in a clean rewrite too; the host refuses a prompt that lost one before it is sent. Choose the smallest single intervention: remove a redundant control before changing one, and change one before adding one. The word-count rules above hold for every changed prompt, also with a new model or reference, with one exception: a video prompt may grow by essential words when longer_prompt_need is recorded; a still never does. Compare the new take with the best evidenced take of each strength, even if that take was rejected, not with the newest one.
        """

    enum Operation: String, Codable, Sendable, CaseIterable {
        case reroll, revisePrompt, changeReference, changeModel, cleanRewriteWithReference, cleanRewriteWithModel
        case stop, simplifyShot, rescueRange

        var cleanRewrite: Bool { self == .cleanRewriteWithReference || self == .cleanRewriteWithModel }
        var channel: String {
            switch self {
            case .changeReference, .cleanRewriteWithReference: "reference"
            case .changeModel, .cleanRewriteWithModel: "model"
            default: "prompt"
            }
        }
        var label: String {
            switch self {
            case .reroll: String(localized: "Reroll the unchanged prompt")
            case .revisePrompt: String(localized: "Change one prompt line")
            case .changeReference: String(localized: "Change one reference")
            case .changeModel: String(localized: "Change model or provider route")
            case .cleanRewriteWithReference: String(localized: "Clean rewrite and change a reference")
            case .cleanRewriteWithModel: String(localized: "Clean rewrite and change model")
            case .stop: String(localized: "Stop generating this shot")
            case .simplifyShot: String(localized: "Rewind and simplify the shot")
            case .rescueRange: String(localized: "Use reviewed source ranges")
            }
        }
    }
    /// What a repair keeps and checks (knowledge 3.8.2). Nil for older projects and when nothing was noted.
    struct RevisionNote: Codable, Sendable, Equatable {
        /// Exact quotes from the prompt that is repaired.
        var protectedPassages: [String] = []
        var observedFault = ""
        var suspectedCause = ""
        var check = ""
        var longerPromptNeed = ""

        var payload: [String: Any] {
            ["protected_passages": protectedPassages, "observed_fault": observedFault, "suspected_cause": suspectedCause,
             "check_in_new_take": check, "longer_prompt_need": longerPromptNeed]
        }
    }
    let schema: String
    let takeID: String
    let reviewSHA256: String
    let operation: Operation
    let reason: String
    var note: RevisionNote? = nil
    let policy: TakeIterationPolicyV1
    let decidedBy: String
    let decidedAt: String

    static func currentPath(shotID: String) throws -> String {
        guard !shotID.isEmpty, shotID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw ToolError("Invalid shot identity for an iteration decision.")
        }
        return "renders/repairs/\(shotID).json"
    }
    static func archivePath(id: String) -> String { "renders/repairs/history/\(id).json" }

    static func load(id: String, dataRoot: URL) throws -> Self {
        guard id.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw ToolError("Invalid repair-plan identity.") }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: ProjectLocalFile.requireHash(id, at: archivePath(id: id), dataRoot: dataRoot)))
        try value.policy.validate()
        guard value.schema == "take-repair-plan/v1", value.decidedBy == "native-user",
              !value.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError("The repair decision has no attributed reason.") }
        let take = try PipelineRenderTakeStore.take(id: value.takeID, dataRoot: dataRoot)
        let reviewPath = "renders/takes/reviews/\(take.id)/\(value.reviewSHA256).v1.json"
        let review = try JSONDecoder().decode(TakeReview.self,
            from: Data(contentsOf: ProjectLocalFile.requireHash(value.reviewSHA256, at: reviewPath, dataRoot: dataRoot)))
        try review.validate()
        guard review.schema == "take-review/v1", review.durationValue > 0, review.durationTimescale > 0,
              review.takeID == take.id, review.outputSHA256 == take.output.sha256, review.reviewer == "native-user" else {
            throw ToolError("The repair decision does not match its observed take.")
        }
        return value
    }

    static func current(shotID: String, dataRoot: URL) throws -> (id: String, plan: Self)? {
        let path = try currentPath(shotID: shotID)
        let target = dataRoot.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: target.path) else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil { throw ToolError("An iteration decision cannot be a symbolic link.") }
            let directory = dataRoot.appendingPathComponent("renders/repairs/history")
            if FileManager.default.fileExists(atPath: directory.path) {
                guard directory.resolvingSymlinksInPath() == dataRoot.resolvingSymlinksInPath().appendingPathComponent("renders/repairs/history") else {
                    throw ToolError("Iteration history cannot traverse symbolic links.")
                }
                for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where url.pathExtension == "json" {
                    let historical = try load(id: url.deletingPathExtension().lastPathComponent, dataRoot: dataRoot)
                    if try PipelineRenderTakeStore.take(id: historical.takeID, dataRoot: dataRoot).shotID == shotID {
                        throw ToolError("This shot's current iteration decision is missing. Record an explicit decision in Video takes before generating again.")
                    }
                }
            }
            return nil
        }
        let bytes = try Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
        let id = FileDigest.sha256(of: bytes)
        let plan = try load(id: id, dataRoot: dataRoot)
        let take = try PipelineRenderTakeStore.take(id: plan.takeID, dataRoot: dataRoot)
        guard take.shotID == shotID else { throw ToolError("The current repair decision belongs to another shot.") }
        return (id, plan)
    }

    /// The draft and final takes recorded for a shot.
    static func recordedTakes(shotID: String, dataRoot: URL) throws -> [PipelineRenderTakeV1] {
        let project = try YAMLArtifactStore(dataRoot: dataRoot).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
        return try ["preview", "final"].flatMap { phase in
            try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: phase).takeIDs.map {
                try PipelineRenderTakeStore.take(id: $0, dataRoot: dataRoot, phase: phase)
            }
        }.filter { $0.shotID == shotID }
    }

    static func assessment(input: GenerationInput, dataRoot: URL, policy: TakeIterationPolicyV1) throws -> TakeIterationAssessmentV1 {
        try .assess(rolls: rolls(input: input, dataRoot: dataRoot),
            currentPromptRevisionID: PipelineRenderTakeStore.promptRevision(input), policy: policy)
    }

    private static func rolls(input: GenerationInput, dataRoot: URL) throws -> [TakeIterationRollV1] {
        guard let shotID = input.promptShotId else { throw ToolError("Iteration review requires a planned shot.") }
        let takes = try recordedTakes(shotID: shotID, dataRoot: dataRoot)
            .filter { $0.generationInput.promptShotFingerprint == input.promptShotFingerprint }
            .sorted { $0.recordedAt < $1.recordedAt }
        guard !takes.isEmpty else { return [] }
        let expected = try TakeReview.requiredResults(shotID: shotID, dataRoot: dataRoot)
        return try takes.map { take in
            let review = try TakeReview.recorded(take: take, dataRoot: dataRoot)?.checked(against: expected)
            let decided = review?.isDecided == true
            let evidence = try iterationEvidence(take: take, dataRoot: dataRoot)
            return .init(eventID: take.generationEventID, promptRevisionID: try PipelineRenderTakeStore.promptRevision(take.generationInput),
                reviewed: decided, rejectedAxis: decided ? review?.rejectedAxis?.rawValue : nil,
                cleanRewrite: evidence.cleanRewrite, controlChannel: evidence.channel)
        }
    }

    /// Prompt revisions of a shot that hold more rolls than their batches allowed, with the number of
    /// extra rolls. A lowered roll limit is reported here; it never blocks generation of another revision.
    static func excessRolls(shotID: String, dataRoot: URL, policy: TakeIterationPolicyV1) throws -> [String: Int] {
        let takes = try recordedTakes(shotID: shotID, dataRoot: dataRoot).sorted { $0.recordedAt < $1.recordedAt }
        guard !takes.isEmpty else { return [:] }
        let expected = try TakeReview.requiredResults(shotID: shotID, dataRoot: dataRoot)
        let rolls = try takes.map { take in
            let review = try TakeReview.recorded(take: take, dataRoot: dataRoot)?.checked(against: expected)
            let decided = review?.isDecided == true
            return TakeIterationRollV1(eventID: take.generationEventID, promptRevisionID: take.promptRevisionID,
                reviewed: decided, rejectedAxis: decided ? review?.rejectedAxis?.rawValue : nil)
        }
        return TakeIterationAssessmentV1.excessRolls(rolls: rolls, policy: policy)
    }

    static func iterationEvidence(take: PipelineRenderTakeV1, dataRoot: URL) throws -> (cleanRewrite: Bool, channel: String?) {
        var current = take
        var visited = Set<String>()
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        while let planID = current.generationInput.takeRepairPlanID {
            guard visited.insert(current.id).inserted else { throw ToolError("Iteration history contains a circular decision chain.") }
            let plan = try load(id: planID, dataRoot: dataRoot)
            let parent = try PipelineRenderTakeStore.take(id: plan.takeID, dataRoot: dataRoot)
            try validateChange(from: parent.generationInput, to: current.generationInput, operation: plan.operation,
                note: plan.note, revision: revision)
            if plan.operation != .reroll { return (plan.operation.cleanRewrite, plan.operation.channel) }
            current = parent
        }
        return (false, nil)
    }

    struct RequestChanges {
        let wording: Bool
        /// Changed references by position; Int.max when their number differs.
        let references: Int
        let model: Bool
    }

    /// What a request changes compared with an earlier one of the same target.
    static func changes(from parent: GenerationInput, to next: GenerationInput) -> RequestChanges {
        let modelChanged = parent.model != next.model || parent.productionRouting?.providerID != next.productionRouting?.providerID
            || parent.productionRouting?.endpointID != next.productionRouting?.endpointID
            || parent.productionRouting?.transportID != next.productionRouting?.transportID
            || parent.productionRouting?.modelParam != next.productionRouting?.modelParam
        // Images carry the submitted bytes of their references; their media IDs are not stable.
        let comparesBytes = parent.referenceReceipts != nil && next.referenceReceipts != nil
        func references(_ input: GenerationInput) -> [String] {
            if let routing = input.productionRouting { return routing.orderedBindings.map { "\($0.semanticJobID):\($0.sha256)" } }
            if comparesBytes, let receipts = input.referenceReceipts { return receipts.map { "\($0.type):\($0.submittedSHA256)" } }
            return [input.sourceVideoAssetId, input.startFrameAssetId, input.endFrameAssetId].compactMap { $0 }
                + (input.imageURLAssetIds ?? []) + (input.referenceImageAssetIds ?? [])
                + (input.referenceVideoAssetIds ?? []) + (input.referenceAudioAssetIds ?? [])
        }
        let before = references(parent), after = references(next)
        // Another model gets the same intent in its own dialect.
        let wording = modelChanged && parent.compileRecipe != nil && next.compileRecipe != nil
            ? parent.compileRecipe != next.compileRecipe : parent.prompt != next.prompt
        return .init(wording: wording,
            references: before.count == after.count ? zip(before, after).filter { $0.0 != $0.1 }.count : Int.max, model: modelChanged)
    }

    static func validateChange(from parent: GenerationInput, to next: GenerationInput, operation: Operation,
                               note: RevisionNote? = nil, revision: ProductionKnowledgeRevisionV1) throws {
        guard parent.promptShotId == next.promptShotId, parent.promptProjectKey == next.promptProjectKey,
              parent.promptShotFingerprint == next.promptShotFingerprint else {
            throw ToolError("The shot plan changed. Record an iteration decision for the current plan.")
        }
        let promptChanged = parent.prompt != next.prompt
        let sameRecipe = parent.compileRecipe != nil && parent.compileRecipe == next.compileRecipe
        let intentChanged = (parent.compileRecipe?.intent ?? parent.prompt) != (next.compileRecipe?.intent ?? next.prompt)
        let sameRecipeContext = parent.compileRecipe?.setting == next.compileRecipe?.setting
            && parent.compileRecipe?.lighting == next.compileRecipe?.lighting && parent.compileRecipe?.style == next.compileRecipe?.style
            && parent.compileRecipe?.preserveComposition == next.compileRecipe?.preserveComposition
            && parent.compileRecipe?.styleFingerprint == next.compileRecipe?.styleFingerprint
            && parent.compileRecipe?.medium == next.compileRecipe?.medium
        // A changed steering record is a changed recipe context; the only steering a
        // repair may add is one failed_batch axis in a prompt revision, and it keeps the word budget.
        let steeringChanged = (parent.compileRecipe?.steering ?? []) != (next.compileRecipe?.steering ?? [])
        let failedBatchSteering = operation == .revisePrompt && sameRecipeContext
            && failedBatchSteeringAxis(from: parent.compileRecipe, to: next.compileRecipe) != nil
        let sameSteeredContext = sameRecipeContext && !steeringChanged
        let changes = Self.changes(from: parent, to: next)
        let modelChanged = changes.model, changedReferences = changes.references
        // A plan without a resolution orders the Brief's one, also where its earlier take was ordered lower.
        let reachesBrief = next.productionRouting.map { $0.requirement.resolution == nil } == true
            && BriefResolutionBinding.isHigher(next.resolution, than: parent.resolution)
        guard parent.duration == next.duration, parent.videoDuration == next.videoDuration,
              parent.aspectRatio == next.aspectRatio, parent.resolution == next.resolution || reachesBrief, parent.generateAudio == next.generateAudio else {
            throw ToolError("An iteration changed output settings as well as its declared variable. Plan and review that broader change explicitly.")
        }
        let allowed: Bool
        switch operation {
        case .reroll: allowed = !promptChanged && !steeringChanged && !modelChanged && changedReferences == 0
        case .revisePrompt:
            let oldLines = parent.prompt.components(separatedBy: .newlines), newLines = next.prompt.components(separatedBy: .newlines)
            let oneLineChanged = oldLines.count == newLines.count && zip(oldLines, newLines).filter { $0.0 != $0.1 }.count == 1
            // The first repair step is REMOVE (SKILL rule 15): dropping exactly one line is one change.
            let oneLineRemoved = newLines.count + 1 == oldLines.count
                && oldLines.indices.contains { index in
                    var remaining = oldLines
                    remaining.remove(at: index)
                    return remaining == newLines
                }
            // From 3.8.2 a video prompt may grow by one line when the decision records the need.
            let edits = lineEdits(from: oldLines, to: newLines)
            let oneLineAdded = revision.appliesEvidenceDoctrine && note?.longerPromptNeed.isEmpty == false
                && edits.removed == 0 && edits.added == 1
            // A failed_batch steering adds that axis's line: one line each of remove, change and add.
            let steeredRepair = failedBatchSteering && promptChanged && edits.removed <= 2 && edits.added <= 2
            allowed = !modelChanged && changedReferences == 0
                && ((sameSteeredContext && (oneLineChanged || oneLineRemoved || oneLineAdded)) || steeredRepair)
        case .changeReference: allowed = (!promptChanged || sameRecipe) && !steeringChanged && !modelChanged && changedReferences == 1
        case .changeModel: allowed = (!promptChanged || sameRecipe) && !steeringChanged && modelChanged && changedReferences == 0
        case .cleanRewriteWithReference: allowed = sameSteeredContext && promptChanged && intentChanged && !modelChanged && changedReferences == 1
        case .cleanRewriteWithModel: allowed = sameSteeredContext && promptChanged && intentChanged && modelChanged && changedReferences == 0
        case .stop, .simplifyShot, .rescueRange: allowed = false
        }
        guard allowed else { throw ToolError("The request does not match the recorded repair decision. Review the intended change before generating again.") }
        if promptChanged, let violation = ProductionTakePolicyV1.protectedPassageViolation(revision: revision,
                passages: note?.protectedPassages ?? [], sourcePrompt: parent.prompt, repairedPrompt: next.prompt) {
            throw ToolError(violation)
        }
        // From 3.8.2 a new model or reference is no licence for a longer prompt either.
        if operation == .revisePrompt || operation.cleanRewrite || revision.appliesEvidenceDoctrine && promptChanged,
           let violation = ProductionTakePolicyV1.videoRepairWordBudgetViolation(revision: revision,
                failedPrompt: parent.prompt, repairedPrompt: next.prompt, recordedNeed: note?.longerPromptNeed) {
            throw ToolError(violation)
        }
    }

    /// The sentences of a prompt a user can protect, in order and each once.
    static func sentences(of prompt: String) -> [String] {
        var sentences: [String] = []
        prompt.enumerateSubstrings(in: prompt.startIndex..<prompt.endIndex, options: .bySentences) { substring, _, _, _ in
            let sentence = (substring ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if ProductionTakePolicyV1.wordCount(sentence) > 0, !sentences.contains(sentence) { sentences.append(sentence) }
        }
        return sentences
    }

    /// The one axis a repair newly steers, or steers again, for the reason `failed_batch`, with every other
    /// steering entry unchanged; nil for any other steering change.
    static func failedBatchSteeringAxis(from parent: GenerationCompileRecipe?, to next: GenerationCompileRecipe?) -> PromptSteeringAxisV1? {
        let before = parent?.steering ?? [], after = next?.steering ?? []
        let changed = after.filter { !before.contains($0) }
        guard changed.count == 1, let steered = changed.first, steered.reason == .failedBatch,
              before.allSatisfy({ entry in entry.axis == steered.axis || after.contains(entry) }),
              before.filter({ $0.axis != steered.axis }).count + 1 == after.count else { return nil }
        return steered.axis
    }

    /// The review passes whose failed batch justifies steering an axis.
    private static func failedPasses(_ axis: PromptSteeringAxisV1) -> Set<TakeReview.Pass> {
        switch axis {
        case .camera: [.camera]
        case .continuityLocks: [.identity, .continuity]
        case .matchActionCue: [.continuity, .timing]
        case .rescueCut: [.timing]
        }
    }

    static func requireFailedBatch(for steered: PromptSteeringAxisV1, observed: String?) throws {
        guard let observed else {
            throw ToolError("A failed_batch steering rests on an observed failed batch. Review the complete batch of the prompt it repairs before steering that axis.")
        }
        guard failedPasses(steered).contains(where: { $0.rawValue == observed }) else {
            throw ToolError("The reviewed batch failed on \(observed), which does not support steering \(steered.rawValue) with failed_batch. Repair the observed failure, or steer the axis that caused it.")
        }
    }

    /// Without a decision for the current plan, a new failed_batch steering rests on the batch of the take it follows.
    static func requireObservedSteering(_ input: GenerationInput, shotID: String, result: TakeIterationAssessmentV1, dataRoot: URL) throws {
        let claimed = (input.compileRecipe?.steering ?? []).filter { $0.reason == .failedBatch }
        guard !claimed.isEmpty else { return }
        let takes = try recordedTakes(shotID: shotID, dataRoot: dataRoot).filter { $0.generationInput.promptShotFingerprint == input.promptShotFingerprint }
        let previous = takes.first { $0.generationEventID == input.retake?.previousAssetID } ?? takes.max { $0.recordedAt < $1.recordedAt }
        let known = previous?.generationInput.compileRecipe?.steering ?? []
        let revision = try previous.map { try PipelineRenderTakeStore.promptRevision($0.generationInput) }
        for steered in claimed where !known.contains(steered) {
            try requireFailedBatch(for: steered.axis, observed: result.iterations.first { $0.promptRevisionID == revision }?.failedAxis)
        }
    }

    /// Lines removed from and added to `old` to reach `new` (longest common subsequence of whole lines).
    static func lineEdits(from old: [String], to new: [String]) -> (removed: Int, added: Int) {
        var lengths = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                lengths[i][j] = old[i] == new[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        return (old.count - lengths[0][0], new.count - lengths[0][0])
    }

    /// The one check before a request is sent: the user's iteration decision for a routed video, then for every image and
    /// video of a shot or reference the check of the previous result. Returns the decision the request runs under.
    @MainActor
    static func requireForGeneration(input: GenerationInput, type: ClipType, frameRole: String? = nil, story: StoryImageRequestV1? = nil,
                                     packageID: String? = nil, batch: GenerationBatchAuthorization? = nil, editor: EditorViewModel) async throws -> String? {
        guard let history = await GenerationRunHistory.load(editor: editor, excluding: batch?.batchID) else { return nil }
        let prepared = story ?? GenerationBatchPreparation.current?.story
        return try await Task.detached(priority: .utility) {
            let decision = try requireDecision(input: input, root: history.dataRoot)
            let request = try prepared ?? packageID.flatMap {
                try StoryEvidenceStore.imageRequest(packageID: $0, batch: batch, dataRoot: history.dataRoot)
            }
            if let target = GenerationRetakeTarget(type: type, input: input, frameRole: frameRole, story: request, dataRoot: history.dataRoot) {
                try GenerationRetake.requireChecked(target: target, input: input, history: history, hasDecision: decision != nil)
            }
            return decision
        }.value
    }

    private static func requireDecision(input: GenerationInput, root: URL) throws -> String? {
        guard input.productionRouting != nil, let shotID = input.promptShotId else { return nil }
        let saved = try current(shotID: shotID, dataRoot: root)
        let parent = try saved.map { try PipelineRenderTakeStore.take(id: $0.plan.takeID, dataRoot: root) }
        let applicable = parent?.generationInput.promptShotFingerprint == input.promptShotFingerprint ? saved : nil
        if let operation = applicable?.plan.operation, [.stop, .simplifyShot, .rescueRange].contains(operation) {
            throw ToolError("Generation is paused by the recorded decision: \(operation.label). Change that decision explicitly before another run.")
        }
        let policy = applicable?.plan.policy ?? TakeIterationPolicyV1()
        let rolls = try rolls(input: input, dataRoot: root)
        let revision = try PipelineRenderTakeStore.promptRevision(input)
        let result = try TakeIterationAssessmentV1.assess(rolls: rolls, currentPromptRevisionID: revision, policy: policy)
        if TakeIterationAssessmentV1.rollLimitReached(rolls: rolls, promptRevisionID: revision, policy: policy) {
            throw ToolError("The recorded roll limit for this prompt revision is reached. Review the candidates, change one variable, or explicitly revise the iteration policy in Video takes before another generation.")
        }
        if let applicable, let parent {
            try validateChange(from: parent.generationInput, to: input, operation: applicable.plan.operation,
                note: applicable.plan.note, revision: ProductionKnowledgePinStoreV1.revision(dataRoot: root))
            if let steered = failedBatchSteeringAxis(from: parent.generationInput.compileRecipe, to: input.compileRecipe) {
                let repaired = try PipelineRenderTakeStore.promptRevision(parent.generationInput)
                try requireFailedBatch(for: steered,
                    observed: result.iterations.first { $0.promptRevisionID == repaired }?.failedAxis)
            }
        } else if try ProductionKnowledgePinStoreV1.revision(dataRoot: root).appliesEvidenceDoctrine {
            try requireObservedSteering(input, shotID: shotID, result: result, dataRoot: root)
        }
        if result.recommendation == .cleanRewriteAndChannelChange,
           applicable?.plan.operation.cleanRewrite != true {
            throw ToolError("The configured failed-iteration limit requires a clean prompt rewrite and another control channel. Record that decision in Video takes; no additional run is required.")
        }
        if result.recommendation == .simplifyShot {
            throw ToolError("Review the shot's complexity before another iteration. Rewind and simplify its plan, choose existing coverage, or stop.")
        }
        return applicable?.id
    }

    @MainActor
    static func save(snapshot: TakeReview.Snapshot, operation: Operation, reason: String, note: RevisionNote = .init(),
                     policy: TakeIterationPolicyV1,
                     reviewSHA256 expectedReview: String, editor: EditorViewModel) async throws -> (id: String, plan: Self) {
        try policy.validate()
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError("Explain the single change or the decision to stop.") }
        let refreshed = try await TakeReview.capture(takeID: snapshot.take.id, home: snapshot.home, editor: editor)
        guard refreshed.take == snapshot.take, refreshed.durationValue == snapshot.durationValue,
              refreshed.durationTimescale == snapshot.durationTimescale, editor.workingRoot == snapshot.home,
              let root = DataRootResolver.dataRoot(of: snapshot.home), let key = editor.openWorkingCopyKey,
              let review = try TakeReview.load(take: snapshot.take, dataRoot: root), review.isDecided,
              review.durationValue == snapshot.durationValue, review.durationTimescale == snapshot.durationTimescale else {
            throw ToolError("Review the exact take before recording an iteration decision.")
        }
        let keepsNotes = try ProductionKnowledgePinStoreV1.revision(dataRoot: root).appliesEvidenceDoctrine
        let recorded = keepsNotes && note != RevisionNote() ? note : nil
        if let foreign = ProductionTakePolicyV1.passageMissingFromSource(recorded?.protectedPassages ?? [],
                sourcePrompt: snapshot.take.generationInput.prompt) {
            throw ToolError(String(localized: "“\(foreign)” is not in the prompt of this take. Protect only wording that take was made with."))
        }
        guard let lease = editor.pipelinePhaseRunCoordinator.beginMutation(projectRoot: root, label: "Record iteration decision") else {
            throw ToolError("Wait for the current pipeline operation before changing the iteration decision.")
        }
        defer { editor.pipelinePhaseRunCoordinator.endMutation(projectRoot: root, id: lease) }
        _ = try ProjectPackGate.requireLiveMutation(projectURL: snapshot.home, declaredPack: editor.declaredPluginName, declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        try PipelinePhaseAccess.requireCurrentPhaseAndIntake("render", dataRoot: root,
            declaredBinding: editor.declaredPluginBinding, declaredProductionContract: editor.declaredProductionContract)
        let reviewBytes = try Data(contentsOf: ProjectLocalFile.resolve(TakeReview.path(takeID: snapshot.take.id), dataRoot: root))
        guard try JSONDecoder().decode(TakeReview.self, from: reviewBytes) == review else { throw ToolError("The take review changed before the decision was saved.") }
        guard FileDigest.sha256(of: reviewBytes) == expectedReview else { throw ToolError("The take review changed. Check it, then save the decision again.") }
        let plan = Self(schema: "take-repair-plan/v1", takeID: snapshot.take.id, reviewSHA256: FileDigest.sha256(of: reviewBytes),
            operation: operation, reason: reason, note: recorded, policy: policy, decidedBy: "native-user", decidedAt: currentTimestamp())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(plan)
        let current = root.appendingPathComponent(try currentPath(shotID: snapshot.take.shotID))
        let archive = root.appendingPathComponent(archivePath(id: FileDigest.sha256(of: bytes)))
        try ProjectWorkingCopy.markDirty(key: key)
        try ArtifactTransaction.perform(paths: [current, archive], dataRoot: root) {
            try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: archive.path) {
                guard try Data(contentsOf: archive) == bytes else { throw ToolError("An immutable iteration decision has different bytes.") }
            } else { try bytes.write(to: archive, options: .atomic) }
            try bytes.write(to: current, options: .atomic)
        }
        editor.onPipelineChanged?()
        return (FileDigest.sha256(of: bytes), plan)
    }
}
