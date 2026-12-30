import AVFoundation
import Foundation
import NexGenEngine

extension ToolExecutor {
    func writeScriptTool(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let access = try planningAccess(editor, args, phase: "script")
        let scenes = try Self.decodePlanningArgument([ScriptV1.Scene].self, value: args["scenes"], field: "scenes")
        let script = try PipelineScriptWriter.write(summary: try args.requireString("summary"), scenes: scenes,
            origin: planningOrigin(args), access: access)
        return try jsonResult(["written": true, "revision": script.header.revision,
            "path": ScriptV1.versionPath(script.header.revision), "current": ScriptV1.currentPath])
    }

    func writeStoryboardBundleTool(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let access = try planningAccess(editor, args, phase: "storyboard")
        let received = try storyboardProposal(args, dataRoot: access.dataRoot)
        let proposal = try Self.decodePlanningArgument(PipelineStoryboardBundleWriter.Proposal.self, value: received, field: "proposal")
        let origin = try planningOrigin(args)
        do { try FinishedPromptGate.requirePlanningText(Self.planningTexts(proposal)) } catch let error as ToolError {
            throw keepingRejected(received, message: error.message, kind: error.kind, dataRoot: access.dataRoot)
        }
        let written: (StoryboardBundleSnapshot, [String], [StoryEvidenceV2.Gap])
        do {
            written = try await Task.detached(priority: .userInitiated) {
                let snapshot = try PipelineStoryboardBundleWriter.write(proposal, origin: origin, access: access)
                return (snapshot, try ToolExecutor.continuityDeficits(.storyboard, board: snapshot, access: access),
                    try StoryEvidenceStore.load(projectID: snapshot.storyboard.header.projectID, dataRoot: access.dataRoot).gaps(.storyboard))
            }.value
        } catch let rejected as PlanningProposalRejected {
            throw keepingRejected(received, message: rejected.localizedDescription, dataRoot: access.dataRoot)
        }
        let (snapshot, deficits, gaps) = written
        rejectedStoryboard = nil
        return try jsonResult(["written": true, "revision": snapshot.storyboard.header.revision,
            "path": StoryboardV2.versionPath(snapshot.storyboard.header.revision), "current": StoryboardV2.currentPath,
            "planned_shot_ids": snapshot.timing.shots.map(\.id), "fingerprint": snapshot.fingerprint,
            "continuity_deficits": deficits, "story_gaps": Self.storyGaps(gaps)])
    }

    /// The last rejected Storyboard proposal, so that a correction names only the shots it changes.
    struct RejectedStoryboard {
        let id: String
        let dataRoot: URL
        let proposal: [String: Any]
    }

    /// The complete proposal of this call: sent whole, or the rejected one with its corrected shots. Either is checked whole.
    private func storyboardProposal(_ args: [String: Any], dataRoot: URL) throws -> [String: Any] {
        guard (args["proposal"] == nil) != (args["correction"] == nil) else {
            throw ToolError("Pass either the complete proposal, or correction with the shots of the last rejected proposal that change.")
        }
        guard let correction = args["correction"] as? [String: Any] else {
            guard let proposal = args["proposal"] as? [String: Any] else { throw ToolError("proposal: expected a valid JSON array or object.") }
            return proposal
        }
        guard let rejected = rejectedStoryboard, rejected.dataRoot == dataRoot, try correction.requireString("rejectionID") == rejected.id else {
            throw ToolError("correction.rejectionID does not name the last rejected Storyboard proposal. Send the complete proposal.")
        }
        return try Self.storyboard(rejected.proposal, replacing: correction["shots"])
    }

    nonisolated static func storyboard(_ proposal: [String: Any], replacing value: Any?) throws -> [String: Any] {
        guard let corrections = value as? [[String: Any]], !corrections.isEmpty, var shots = proposal["shots"] as? [Any] else {
            throw ToolError("correction.shots lists the corrected shots, each with its position.")
        }
        var corrected = Set<Int>()
        for item in corrections {
            let position = try item.requireInt("position")
            guard shots.indices.contains(position - 1), let shot = item["shot"] as? [String: Any] else {
                throw ToolError("correction.shots: position \(position) is not one of the \(shots.count) shots of the rejected proposal, or its shot is missing.")
            }
            guard corrected.insert(position).inserted else { throw ToolError("correction.shots names position \(position) twice.") }
            shots[position - 1] = shot
        }
        var result = proposal
        result["shots"] = shots
        return result
    }

    private func keepingRejected(_ proposal: [String: Any], message: String, kind: ToolFailureKind = .agentCorrection, dataRoot: URL) -> ToolError {
        let id = UUID().uuidString.lowercased()
        rejectedStoryboard = .init(id: id, dataRoot: dataRoot, proposal: proposal)
        return ToolError(message + "\nIf only shots change, send write_storyboard_bundle with correction {\"rejectionID\": \"\(id)\", \"shots\": [{\"position\": 1, \"shot\": {…}}]} "
            + "instead of proposal: position is the number of the shot above, shot is the complete corrected shot. All else stays as sent, and the host checks the whole Storyboard again.", kind: kind)
    }

    func writeShotPlanningDraftTool(_ editor: EditorViewModel, _ args: [String: Any], origin: ToolCallOrigin) async throws -> ToolResult {
        guard editor.agentService.pendingDialog?.purpose != .storyDecision else {
            throw ToolError("The user is answering in the app what is on objects of this draft, so it cannot be changed now. Wait for the answer; the app saves it in the draft.")
        }
        let access = try planningAccess(editor, args, phase: "shot_planning"), draftOrigin = try planningOrigin(args)
        let shots = try Self.decodePlanningArgument([ShotPlanningDraftV1.ShotIntent].self, value: args["shots"], field: "shots")
        try FinishedPromptGate.requirePlanningText(shots.flatMap(Self.planningTexts))
        try FinishedPromptGate.requirePlanningText(shots.flatMap(Self.pictureTexts), checks: [.paintedView])
        let continuity = try args["continuity"].map { try Self.decodePlanningArgument([ContinuityRowV1].self, value: $0, field: "continuity") }
        let names = try args["scriptNames"].map { try Self.decodePlanningArgument([StoryEvidenceV2.Name].self, value: $0, field: "scriptNames") } ?? []
        let claims = try args["objectContents"].map {
            try Self.decodePlanningArgument([StoryContentClaim].self, value: $0, field: "objectContents")
        } ?? []
        try FinishedPromptGate.requirePlanningText(claims.map { .init(label: "objectContents, \($0.entityID)", text: $0.shows) }, checks: [.paintedView])
        let chats = Self.userChats(editor)
        let (draft, deficits, evidence) = try await Task.detached(priority: .userInitiated) {
            let root = access.dataRoot, board = try PlanningWriterIO.storyboard(dataRoot: root)
            let projectID = board.storyboard.header.projectID
            let texts = try StoryUserTexts.load(dataRoot: root, chats: chats)
            let earlier = try StoryEvidenceStore.load(projectID: projectID, dataRoot: root).contents
            let draft = try PipelineShotPlanningWriter.write(shots: shots, continuity: continuity, scriptNames: names,
                contents: claims.map { try texts.content($0, earlier: earlier) }, origin: draftOrigin, access: access)
            return (draft, try ToolExecutor.continuityDeficits(.shotPlanning, board: board, access: access),
                try StoryEvidenceStore.load(projectID: projectID, dataRoot: root))
        }.value
        return try shotPlanningResult(["written": true, "revision": draft.header.revision,
            "path": ShotPlanningDraftV1.versionPath(draft.header.revision), "current": ShotPlanningDraftV1.currentPath,
            "continuity_deficits": deficits], evidence: evidence, isComplete: deficits.isEmpty, dataRoot: access.dataRoot, editor: editor, origin: origin)
    }

    nonisolated private static func continuityDeficits(_ scope: ContinuityLedgerV1.Scope, board: StoryboardBundleSnapshot,
                                                       access: PipelinePlanningWriteAccess) throws -> [String] {
        try PipelineContinuityStore.plannedDeficits(scope, board: board, dataRoot: access.dataRoot).map(\.detail)
    }

    /// Parses get_render_review_inputs' `steering`: the shots whose steering is renewed, each with its whole list.
    static func reviewSteering(_ value: Any?) throws -> [String: [PromptSteeringV1]] {
        guard let value else { return [:] }
        guard let items = value as? [[String: Any]] else { throw ToolError("steering must be an array of {shot_id, axes} objects.") }
        return try Dictionary(items.map { (try $0.requireString("shot_id"), try promptSteering($0["axes"])) }) { _, _ in
            throw ToolError("steering: name each shot once.")
        }
    }

    func renderReviewInputsTool(_ editor: EditorViewModel, _ args: [String: Any],
                                origin: ToolCallOrigin, toolUseID: String?) async throws -> ToolResult {
        guard let toolUseID else { throw ToolError("The review input request has no originating model tool identity.") }
        let evidence = try await editor.agentService.reviewModelEvidence(origin: origin, toolUseID: toolUseID, expectedTool: .getRenderReviewInputs, arguments: args)
        let changes = try Self.reviewSteering(args["steering"])
        let root = try resolveDataRoot(args, editor: editor)
        let steering = try changes.isEmpty ? nil : RenderReviewSteering.load(dataRoot: root)
            .renewed(changes, shots: ProductionPlanningLineageV2.projection(dataRoot: root).shots)
        let proposal = try await editor.renderReviewRun.prepare(editor: editor, steering: steering) {
            try Task.checkCancellation()
            try editor.agentService.requireCurrentReviewEvidence(evidence)
        }
        return .suspended("The host prepared review manifest \(proposal.manifestID) with \(proposal.pageCount) pages. "
            + "The Render Review workspace shows its exact model, remaining work and usage approval. "
            + "The host reviews every page and synthesizes its findings in separate bounded contexts; do not inspect images or submit a replacement review in this conversation.")
    }

    func compileStoryboardSketchTool(_ editor: EditorViewModel, _ args: [String: Any], origin: ToolCallOrigin) async throws -> ToolResult {
        let root = try resolveDataRoot(args, editor: editor)
        guard editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == root else { throw ToolError("Open the Storyboard project first.") }
        try await awaitOfferedModels([(.generateImage, nil)])
        let plan = try PipelineStoryboardSketchGeneration.momentPlan(shotID: args.requireString("shot_id"),
            momentID: args.requireString("moment_id"), expectedFingerprint: args.requireString("expected_fingerprint"),
            pronounCharacters: args["pronoun_characters"] as? [String: String] ?? [:], editor: editor)
        let usesReferences = plan.references.contains { !$0.path.isEmpty }
        let index = try modelIndex()
        guard let choice = PipelineStoryboardSketchModel.choice(editor: editor, sessionID: origin.chatSessionID, dataRoot: root,
            references: usesReferences, catalog: modelCatalog, isRunnable: { index.isRunnable($0) }) else {
            return try presentSketchModelChoice(editor, dataRoot: root, references: usesReferences, index: index, origin: origin,
                reason: String(localized: "No image model is chosen for this project's Storyboard sketches."))
        }
        guard index.isRunnable(choice.modelID),
              let model = PipelineStoryboardSketchModel.variant(of: choice.modelID, references: usesReferences, index: index,
                catalog: modelCatalog, isEnabled: isModelEnabled) else {
            let name = ProjectModelRouting.displayName(choice.modelID, index: index)
            return try presentSketchModelChoice(editor, dataRoot: root, references: usesReferences, index: index, origin: origin,
                reason: String(localized: "\(name) can't run this project's Storyboard sketches right now."))
        }
        if let requested = args.string("model") {
            let requestedID = modelCatalog.internalId(forLogical: requested)
            guard PipelineStoryboardSketchModel.isSameModel(requestedID, choice.modelID, index: index) else {
                throw PipelineStoryboardSketchModel.refusal(requested: requested, required: choice.modelID)
            }
        }
        let result = try await PipelineStoryboardSketchGeneration.compile(plan, model: model, source: choice.source,
            editor: editor, catalog: modelCatalog)
        let review = FinishedPromptGate.review(result.compiled.text, modality: .image, modelID: model.id,
            source: .plan(step: "Storyboard"))
        guard review.refusals.isEmpty else { throw ToolError(review.summary) }
        let missing = StoryboardSketchReferences.missing(result.plan)
        return try jsonResult(["compiledPrompt": result.compiled.text, "compileToken": result.compiled.token,
            "shotId": "none", "storyboardCompileReceipt": result.receipt.path,
            "model": ModelCatalog.deriveLogicalId(model.id),
            "references": result.plan.bindings.compactMap(\.requirementIDs.first), "references_not_sent": missing,
            "continues_moments": plan.context.predecessors.map(\.momentID),
            "notes": plan.context.notes + result.compiled.notes, "readingTasks": review.readingTasks])
    }

    private func presentSketchModelChoice(_ editor: EditorViewModel, dataRoot: URL, references: Bool, index: ModelCatalogIndex,
                                          origin: ToolCallOrigin, reason: String) throws -> ToolResult {
        let state = ModelSetupState(index: index, choices: modelSetupChoices(), protectedIDs: [])
        guard let offered = PipelineStoryboardSketchModel.offeredChoices(references: references, state: state) else {
            throw ToolError("No usable image model serves Storyboard sketches. Ask the user to activate a provider in Settings → Providers.")
        }
        let (task, choices) = offered
        let briefModel = PipelineStoryboardSketchModel.proposal(dataRoot: dataRoot, catalog: modelCatalog).flatMap {
            PipelineStoryboardSketchModel.variant(of: $0, references: references, index: index, catalog: modelCatalog,
                isEnabled: isModelEnabled)?.id
        }
        guard let proposed = [briefModel, try routedModelID(for: task, editor: editor), choices.first].compactMap({ $0 })
            .first(where: { choices.contains($0) }) else {
            throw ToolError("No usable image model serves Storyboard sketches. Ask the user to activate a provider in Settings → Providers.")
        }
        return try presentModelChoice(editor, task: task, proposedID: proposed, choices: choices, state: state, index: index,
            reason: reason, scope: .always, origin: origin, callerHoldsMutation: true)
    }

    func assignStoryboardSketchTool(_ editor: EditorViewModel, _ args: [String: Any]) throws -> ToolResult {
        let root = try resolveDataRoot(args, editor: editor)
        guard editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) == root else { throw ToolError("Open the Storyboard project first.") }
        let media = try asset(args.requireString("media_ref"), editor: editor, label: "Generated Storyboard sketch")
        let result = try PipelineStoryboardSketchGeneration.assign(media: media,
            compilationPath: args.requireString("compilation_receipt"), expectedFingerprint: args.requireString("expected_fingerprint"), editor: editor)
        return try jsonResult(["written": true, "fingerprint": result.fingerprint,
            "current": PipelineStoryboardSketchAssignments.path])
    }

    func writeProductionPlanTool(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let access = try planningAccess(editor, args, phase: "shotlist")
        let proposal = try Self.decodePlanningArgument(PipelineProductionPlanWriter.Proposal.self, value: args["proposal"], field: "proposal")
        try FinishedPromptGate.requirePlanningText(proposal.shots.flatMap { Self.planningTexts($0.execution) })
        let home = editor.workingRoot
        let projectURL = editor.projectURL
        let key = editor.openWorkingCopyKey
        if projectURL != nil, key == nil {
            throw ToolError("The project working copy is unavailable. Reopen the project before writing.", kind: .reopenProject)
        }
        let declaration = access.declaration
        let candidates = productionRouteCandidates(providerActivation()).map(PipelineProductionPlanWriter.CandidateInput.init)
        let root = access.dataRoot
        let lengths = try await Task.detached {
            try PipelineProductionCutHandles.applying(to: proposal, candidates: candidates, dataRoot: root)
        }.value
        let plan = try await PipelineProductionPlanWriter.writePrepared(proposal: lengths.proposal, origin: planningOrigin(args), access: access,
            candidateProvider: { self.productionRouteCandidates(self.providerActivation()) }, commitValidation: {
                guard editor.workingRoot == home, editor.projectURL == projectURL, editor.openWorkingCopyKey == key,
                      editor.declaredPluginName == declaration.packName, editor.declaredPluginBinding == declaration.binding,
                      editor.declaredProductionContract == declaration.productionContract else {
                    throw ToolError("The project changed while its production plan was being prepared.")
                }
                if editor.projectURL != nil, key == nil {
                    throw ToolError("The project working copy is unavailable. Reopen the project before writing.", kind: .reopenProject)
                }
                if let key {
                    do { try ProjectWorkingCopy.markDirty(key: key) }
                    catch { throw ToolError(error.localizedDescription, kind: .reopenProject) }
                }
            })
        var result: [String: Any] = ["written": true, "revision": plan.header.revision,
            "path": ProductionPlanProjectionV1.versionPath(plan.header.revision), "shot_ids": plan.shots.map(\.id)]
        if !lengths.ordered.isEmpty { result["ordered_lengths"] = lengths.ordered.map(\.result) }
        // Sanity refuses these after approval; the agent can still correct them here.
        let findings = SceneContinuityAuditV1.findings(projection: plan,
            plan: try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: access.dataRoot), videoModelByShotID: [:])
        if !findings.isEmpty { result["continuity_findings"] = findings.map(\.message) }
        return try jsonResult(result)
    }

    private static func planningTexts(_ proposal: PipelineStoryboardBundleWriter.Proposal) -> [FinishedPromptGate.PlanningText] {
        var texts = proposal.steps.map { FinishedPromptGate.PlanningText(label: "Step \($0.id), action", text: $0.action) }
        for (index, shot) in proposal.shots.enumerated() {
            let name = shot.id ?? "Shot \(index + 1)"
            texts.append(.init(label: "\(name), composition", text: shot.framing.composition))
            texts.append(.init(label: "\(name), camera view", text: shot.framing.cameraView))
            for moment in shot.moments { texts.append(.init(label: "\(name), moment \(moment.id)", text: moment.intent)) }
        }
        return texts
    }

    /// The framing repeats the approved Storyboard and must stay as it is, so it is not checked again.
    private static func planningTexts(_ shot: ShotPlanningDraftV1.ShotIntent) -> [FinishedPromptGate.PlanningText] {
        [.init(label: "\(shot.shotID), camera movement", text: shot.camera.movementDetail)]
            + shot.camera.blocking.map { .init(label: "\(shot.shotID), blocking", text: $0) }
    }

    /// What each planned picture is and must show, in the interface language.
    private static func pictureTexts(_ shot: ShotPlanningDraftV1.ShotIntent) -> [FinishedPromptGate.PlanningText] {
        shot.obligations.flatMap { item in
            [.init(label: "\(shot.shotID), \(item.id), subject", text: item.subject),
             .init(label: "\(shot.shotID), \(item.id), requirement", text: item.requirement)]
        }
    }

    /// Action and camera movement repeat approved texts and must stay as they are, so they are not checked again.
    private static func planningTexts(_ shot: ExecutionShotV1) -> [FinishedPromptGate.PlanningText] {
        var texts: [FinishedPromptGate.PlanningText] = [
            .init(label: "\(shot.id), start state", text: shot.startState.summary),
            .init(label: "\(shot.id), start state", text: shot.startState.spatialState),
            .init(label: "\(shot.id), end state", text: shot.endState.summary),
            .init(label: "\(shot.id), end state", text: shot.endState.spatialState),
            .init(label: "\(shot.id), camera placement", text: shot.camera.placement),
            .init(label: "\(shot.id), camera endpoint", text: shot.camera.endpoint),
            .init(label: "\(shot.id), transition", text: shot.transitionIntent),
        ]
        for item in shot.blocking {
            texts.append(.init(label: "\(shot.id), blocking", text: item.relation))
            texts.append(.init(label: "\(shot.id), performance", text: item.performance))
        }
        for beat in shot.timedActionBeats { texts.append(.init(label: "\(shot.id), beat", text: beat.action)) }
        for lock in shot.continuityLocks { texts.append(.init(label: "\(shot.id), continuity", text: lock)) }
        return texts
    }

    func prepareProductionAssetsTool(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let root = try resolveDataRoot(args, editor: editor)
        let declaration = try mutationPackDeclaration(editor, dataRoot: root)
        let workflow = try resolvedWorkflow(dataRoot: root, declaration: declaration)
        let state = try ProjectStateBuilder.buildSnapshot(dataRoot: root, order: PhaseContractRuntime.order(workflow: workflow))
        guard let phase = state.nextPhase, ["bible", "shotlist"].contains(phase), let inputs = args["assets"] as? [[String: Any]] else {
            throw ToolError("Prepare production assets during Bible or Shot List.")
        }
        let access = try PipelinePlanningWriteAccess(dataRoot: root, declaration: declaration, phase: phase)
        let home = editor.workingRoot, projectURL = editor.projectURL, projectID = editor.projectId
        let key = editor.openWorkingCopyKey, generation = editor.openWorkingCopyGeneration
        let validate: @MainActor @Sendable () throws -> Void = {
            try Task.checkCancellation()
            guard self.editor === editor, editor.workingRoot == home, editor.projectURL == projectURL,
                  editor.projectId == projectID, editor.openWorkingCopyKey == key, editor.openWorkingCopyGeneration == generation,
                  editor.declaredPluginName == declaration.packName, editor.declaredPluginBinding == declaration.binding,
                  editor.declaredProductionContract == declaration.productionContract,
                  projectURL == nil || (key != nil && generation != nil) else {
                throw ToolError("The project changed while its production assets were being prepared.", kind: .reopenProject)
            }
            if let key { try ProjectWorkingCopy.markDirty(key: key) }
        }
        try validate()
        struct AssetInput: Sendable {
            let path: String
            let modality: AssetPhysicalModalityV1
            let entityID: String?
            let canonIDs: [String]
            let stateID: String?
            let viewID: String?
            let allowedUseIDs: [String]
            let duration: Double?
        }
        let project = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile)
        let requests = try inputs.map { raw -> AssetInput in
            guard let modality = AssetPhysicalModalityV1(rawValue: try raw.requireString("modality")) else { throw ToolError("Unknown asset modality.") }
            return AssetInput(path: try raw.requireString("path"), modality: modality, entityID: raw.string("entity_id"),
                canonIDs: raw["canon_ids"] as? [String] ?? [], stateID: raw.string("state_id"), viewID: raw.string("view_id"),
                allowedUseIDs: raw["allowed_use_ids"] as? [String] ?? [], duration: raw["duration_seconds"] as? Double)
        }
        let recordedAt = currentTimestamp()
        let preparationTask = Task.detached(priority: .userInitiated) {
            guard let bible = try loadBible(dataRoot: root) else { throw ToolError("The current Bible is missing.") }
            var prepared: [AssetGraphNodeV1] = []
            for input in requests {
                try Task.checkCancellation()
                let url = try ProjectLocalFile.resolve(input.path, dataRoot: root)
                let duration: Double?
                if input.modality == .video || input.modality == .audio {
                    let media = AVURLAsset(url: url)
                    let measured = try await media.load(.duration)
                    let type: AVMediaType = input.modality == .video ? .video : .audio
                    guard measured.isNumeric, measured.seconds.isFinite, measured.seconds > 0,
                          !(try await media.loadTracks(withMediaType: type)).isEmpty else {
                        throw ToolError("Choose readable media with the required track.")
                    }
                    if let declared = input.duration, declared != measured.seconds {
                        throw ToolError("The measured media duration is \(measured.seconds) seconds. Omit duration_seconds or use that exact value.")
                    }
                    duration = measured.seconds
                } else { duration = input.duration }
                let asset = try AssetGraphContentAddressV1.reidentified(.init(id: "pending", version: 1, path: input.path,
                    sha256: FileDigest.sha256(of: url), modality: input.modality, entityID: input.entityID,
                    canonIDs: input.canonIDs, stateID: input.stateID, viewID: input.viewID,
                    approval: .approved, provenance: .init(kindID: "core.planning-asset", recordedAt: recordedAt),
                    allowedUseIDs: input.allowedUseIDs, durationSeconds: duration))
                prepared.append(try PipelineShotPlanningPromotionStore.normalizeAsset(asset, bible: bible, dataRoot: root))
            }
            return prepared
        }
        let assets = try await withTaskCancellationHandler { try await preparationTask.value } onCancel: { preparationTask.cancel() }
        try validate()
        try access.revalidate()
        let graph = AssetGraphV1(id: try AssetGraphContentAddressV1.graphID(projectID: project.project, assets: assets),
            projectID: project.project, assets: assets)
        let prepared = try await PipelineShotPlanningPromotionStore.prepareAssets(graph: graph, access: access, revalidate: validate)
        return try jsonResult(["prepared": true, "expectedDraftFingerprint": prepared.draft.sha256,
            "expectedAssetGraphFingerprint": prepared.graph.sha256,
            "assets": try JSONSerialization.jsonObject(with: PlanningWriterIO.json(assets))])
    }

    nonisolated static func decodePlanningArgument<T: Decodable>(_ type: T.Type, value: Any?, field: String) throws -> T {
        guard let value, JSONSerialization.isValidJSONObject(value) else {
            throw ToolError("\(field): expected a valid JSON array or object.")
        }
        return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }

    private func planningAccess(_ editor: EditorViewModel, _ args: [String: Any], phase: String) throws -> PipelinePlanningWriteAccess {
        let root = try resolveDataRoot(args, editor: editor)
        return try PipelinePlanningWriteAccess(dataRoot: root,
            declaration: mutationPackDeclaration(editor, dataRoot: root), phase: phase)
    }

    private func planningOrigin(_ args: [String: Any]) throws -> PlanningArtifactHeaderV1.Origin {
        guard let origin = PlanningArtifactHeaderV1.Origin(rawValue: try args.requireString("origin")),
              origin == .agentProposal || origin == .agentRevision else {
            throw ToolError("Agent writers use agentProposal or agentRevision; native selection and adoption provenance belongs to the host.")
        }
        return origin
    }
}
