import Foundation
import NexGenEngine

/// Host side of the knowledge-3.6.0 draft and production-take rules (skill rules 2 and 13, W3 steps 5–6,
/// W8 step 1b). Every check reads the project's pinned revision; projects pinned to 3.1.1 pass unchanged.
enum PipelineProductionTakeGate {
    /// Transports (`providerID/transportID`) whose request builder sends a Draft→Final render: the draft's
    /// provider task reference plus the target resolution and nothing else. None yet: the skill's evidence
    /// names the BytePlus `content.draft_task.id` call, for which NexGenVideo has no transport, and the
    /// Higgsfield API has no Draft workflow (`HF-API@2026-12-09`). Where a catalog declares Draft mode for
    /// any other transport, the request is refused before budget reservation instead of being sent as a
    /// fresh roll that would only look like the approved draft.
    static let draftToFinalTransports: Set<String> = []

    /// Checks a pipeline video request before budget reservation and provider dispatch.
    static func requireForGeneration(input: GenerationInput, home: URL?) async throws {
        guard let routing = input.productionRouting, input.promptShotId != nil, let home,
              let root = DataRootResolver.dataRoot(of: home) else {
            if input.draftTakeID != nil { throw ToolError("Draft→Final renders the approved draft of a planned shot on its production route.") }
            return
        }
        try await Task.detached(priority: .utility) {
            let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: root)
            if input.draftTakeID != nil {
                try requireDraftToFinal(input: input, dataRoot: root, revision: revision)
                guard draftToFinalTransports.contains(routing.providerID + "/" + routing.transportID) else {
                    throw ToolError("The catalog lists Draft→Final for this route, but its transport cannot send a draft reference. Generate the locked prompt again at target resolution; that take is approved on its own.")
                }
                return
            }
            guard !routing.offeringCapabilities.inputPolicy.requiresSourceVideo else { return }
            let capabilities = routing.offeringCapabilities
            if case .automatic? = input.videoDuration, routing.requirement.duration?.allowsAutomatic == true { return }
            let planned = routing.requirement.duration?.preferredSeconds.map { preferred in
                capabilities.durationCapabilities.maximumSeconds.map { min(preferred, Double($0)) } ?? preferred
            }
            let requested: Double?
            if let duration = input.videoDuration { requested = duration.seconds.map { Double($0) } } else { requested = Double(input.duration) }
            if let violation = ProductionTakePolicyV1.draftLengthViolation(revision: revision,
                plannedSeconds: planned, requestedSeconds: requested) {
                throw ToolError(violation)
            }
        }.value
    }

    /// Requires that a Draft→Final request renders the approved draft roll of its shot, on the route
    /// that offers the operation, with nothing changed but the target resolution.
    static func requireDraftToFinal(input: GenerationInput, dataRoot: URL, revision: ProductionKnowledgeRevisionV1) throws {
        guard let draftTakeID = input.draftTakeID else { return }
        guard revision.appliesProductionTakeDoctrine else {
            throw ToolError("Draft→Final is a production take of knowledge 3.6.0; this project is pinned to \(revision.rawValue).")
        }
        guard let capabilities = input.productionRouting?.offeringCapabilities, capabilities.offersDraftToFinal,
              let draftToFinal = capabilities.draftToFinal else {
            throw ToolError("The selected route does not offer Draft→Final. Generate the locked prompt again at target resolution; that take is approved on its own.")
        }
        let draft = try PipelineRenderTakeStore.take(id: draftTakeID, dataRoot: dataRoot, phase: "preview")
        let index = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: draft.project, phase: "preview")
        guard index.selected[draft.shotID] == draft.id, try TakeReview.load(take: draft, dataRoot: dataRoot)?.accepted == true else {
            throw ToolError("Draft→Final renders only the approved draft roll. Review and select the draft take first.")
        }
        if let violation = draftToFinalViolation(draft: draft.generationInput, final: input, capability: draftToFinal) {
            throw ToolError(violation)
        }
    }

    /// Why `final` is not the Draft→Final render of `draft`, or nil.
    static func draftToFinalViolation(draft: GenerationInput, final: GenerationInput,
                                      capability: VideoDraftToFinalCapabilityV1) -> String? {
        guard draft.promptShotId == final.promptShotId, draft.promptProjectKey == final.promptProjectKey,
              draft.promptShotFingerprint == final.promptShotFingerprint else {
            return "The draft belongs to another shot or plan revision. Draft→Final renders the approved draft of this shot's current plan."
        }
        guard draft.model == final.model, sameRoute(draft.productionRouting, final.productionRouting) else {
            return "Draft→Final runs on the draft's own route and model."
        }
        guard let draftResolution = draft.resolution, capability.draftResolutions.contains(draftResolution) else {
            return "The approved draft was not rendered in the route's Draft mode, so there is no final to render from it. Generate the locked prompt again; that take is approved on its own."
        }
        guard let finalResolution = final.resolution, capability.finalResolutions.contains(finalResolution) else {
            return "Draft→Final renders at one of the route's final resolutions: \(capability.finalResolutions.joined(separator: ", "))."
        }
        guard final.sourceVideoAssetId == nil, final.productionRouting?.offeringCapabilities.inputPolicy.requiresSourceVideo != true else {
            return "Draft→Final is never an extension of the draft."
        }
        guard draft.prompt == final.prompt, draft.duration == final.duration, draft.videoDuration == final.videoDuration,
              draft.aspectRatio == final.aspectRatio, draft.generateAudio == final.generateAudio,
              references(draft) == references(final) else {
            return "Draft→Final keeps the draft's prompt, references, duration, aspect ratio and audio. A changed request is a new generation that is approved on its own."
        }
        return nil
    }

    /// The production-take path of a shot in a 3.6.0 project, from its approved draft (the selected,
    /// accepted preview take) and the Draft→Final capability of the route that draft was rendered on.
    /// Nil for 3.1.1 projects.
    static func productionTake(shotID: String, project: String, dataRoot: URL) throws -> ProductionTakePolicyV1.ProductionTakeV1? {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard revision.appliesProductionTakeDoctrine else { return nil }
        let index = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: "preview")
        var approved: ProductionTakePolicyV1.ApprovedDraftV1?
        var routeOffers = false
        if let takeID = index.selected[shotID] {
            let draft = try PipelineRenderTakeStore.take(id: takeID, dataRoot: dataRoot, phase: "preview")
            if try TakeReview.load(take: draft, dataRoot: dataRoot)?.accepted == true {
                let capabilities = draft.generationInput.productionRouting?.offeringCapabilities
                routeOffers = capabilities?.offersDraftToFinal == true
                let inDraftMode = draft.generationInput.resolution.map {
                    capabilities?.draftToFinal?.draftResolutions.contains($0) == true
                } ?? false
                approved = ProductionTakePolicyV1.ApprovedDraftV1(takeID: takeID, renderedInDraftMode: inDraftMode)
            }
        }
        return ProductionTakePolicyV1.productionTake(revision: revision, routeOffersDraftToFinal: routeOffers, approvedDraft: approved)
    }

    /// Approved shots (selected draft or production takes) whose take used an input whose bytes changed
    /// since, in a 3.6.0 project. Empty for 3.1.1 projects.
    static func redrafts(project: String, dataRoot: URL) throws -> [ProductionTakePolicyV1.RedraftV1] {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard revision.appliesProductionTakeDoctrine else { return [] }
        var inputs: [ProductionTakePolicyV1.ApprovedTakeInputV1] = []
        for phase in ["preview", "final"] {
            let index = try PipelineRenderTakeStore.load(dataRoot: dataRoot, project: project, phase: phase)
            for (shotID, takeID) in index.selected.sorted(by: { $0.key < $1.key }) {
                let take = try PipelineRenderTakeStore.take(id: takeID, dataRoot: dataRoot, phase: phase)
                for binding in take.generationInput.productionRouting?.orderedBindings ?? [] {
                    inputs.append(.init(shotID: shotID, takeID: takeID, path: binding.path, recordedSHA256: binding.sha256))
                }
            }
        }
        return ProductionTakePolicyV1.redraftsAfterAssetSwap(revision: revision, approvedInputs: inputs) {
            currentSHA256(path: $0, dataRoot: dataRoot)
        }
    }

    /// The 3.6.0 additions to `get_render_manifest` for a video render phase: prompt revisions with more
    /// rolls than the current roll limit, approved shots to re-draft after an asset swap, and (final phase)
    /// each shot's production-take path. Empty for 3.1.1 projects and for frames, so their output is unchanged.
    static func manifestReport(phase: String, shotIDs: [String], takeShotIDs: Set<String>, project: String,
                               dataRoot: URL) throws -> [String: Any] {
        guard ["preview", "final"].contains(phase),
              try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesProductionTakeDoctrine else { return [:] }
        var excess: [String: Any] = [:]
        for shotID in takeShotIDs.sorted() {
            let policy = (try? TakeRepairPlan.current(shotID: shotID, dataRoot: dataRoot))?.plan.policy ?? TakeIterationPolicyV1()
            let rolls = try TakeRepairPlan.excessRolls(shotID: shotID, dataRoot: dataRoot, policy: policy)
            if !rolls.isEmpty { excess[shotID] = ["rolls_per_prompt": policy.rollsPerPrompt, "excess_rolls_by_prompt_revision": rolls] as [String: Any] }
        }
        var report: [String: Any] = [
            "iteration_excess_rolls": excess,
            "redraft_required": try redrafts(project: project, dataRoot: dataRoot).map {
                ["shot_id": $0.shotID, "take_ids": $0.takeIDs, "changed_inputs": $0.changedPaths] as [String: Any]
            },
        ]
        if phase == "final" {
            var production: [String: Any] = [:]
            for shotID in shotIDs {
                switch try productionTake(shotID: shotID, project: project, dataRoot: dataRoot) {
                case .draftToFinal(let draftTakeID)?:
                    production[shotID] = ["path": "draft_to_final", "draft_take_id": draftTakeID, "requires_own_approval": false] as [String: Any]
                case .newGeneration?:
                    production[shotID] = ["path": "new_generation", "requires_own_approval": true] as [String: Any]
                case nil:
                    break
                }
            }
            report["production_take"] = production
        }
        return report
    }

    /// Current hash of a project-relative input, or nil when it is gone or outside the project.
    static func currentSHA256(path: String, dataRoot: URL) -> String? {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !NSString(string: path).isAbsolutePath,
              !path.split(separator: "/").contains("..") else { return nil }
        let home = FrameInventory.projectHome(of: dataRoot).standardizedFileURL.resolvingSymlinksInPath()
        for base in [dataRoot, home] {
            let url = base.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(home.path + "/"), FileManager.default.fileExists(atPath: url.path) else { continue }
            if let hash = try? FileDigest.sha256(of: url) { return hash }
        }
        return nil
    }

    private static func sameRoute(_ lhs: ProductionGenerationRoutingProofV1?, _ rhs: ProductionGenerationRoutingProofV1?) -> Bool {
        lhs?.providerID == rhs?.providerID && lhs?.transportID == rhs?.transportID && lhs?.endpointID == rhs?.endpointID
            && lhs?.modelParam == rhs?.modelParam && lhs?.offeringID == rhs?.offeringID
    }

    private static func references(_ input: GenerationInput) -> [String] {
        if let routing = input.productionRouting { return routing.orderedBindings.map { "\($0.semanticJobID):\($0.sha256)" } }
        return [input.startFrameAssetId, input.endFrameAssetId].compactMap { $0 }
            + (input.referenceImageAssetIds ?? []) + (input.referenceVideoAssetIds ?? []) + (input.referenceAudioAssetIds ?? [])
    }
}
