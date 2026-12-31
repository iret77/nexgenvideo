import Foundation
import NexGenEngine

@MainActor
enum PipelineProductionPromptCompiler {
    struct VideoInputs {
        let route: ProductionRouteV1
        let target: ResolvedGenerationTarget
        let modelID: String
        let modeID: String
        let dialect: VideoPromptDialectV1
        let plan: ReferencePlanV2?
        let conditioning: [CanonicalArtifactReferenceV1]
        let references: [VideoPromptReferenceV1]
        let predecessor: RenderReviewV1.PredecessorRecipe?
        let routeReference: CanonicalArtifactReferenceV1
        let artifactReferences: [CanonicalArtifactReferenceV1]
        let routeSHA256: String
        let inputPlanSHA256: String
        let orderedBindingsSHA256: String
    }

    static func workflow(editor: EditorViewModel?) throws -> HostWorkflowKey? {
        guard let editor, let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { return nil }
        return try PhaseContractRuntime.resolveWorkflow(dataRoot: root, expectedPack: editor.declaredPluginBinding,
            expectedProductionContract: editor.declaredProductionContract)
    }

    static func shotProjection(shotID: String, dataRoot: URL, boundaryRole: String? = nil) throws -> PromptComposer.ShotProjection {
        let plan = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        guard let shot = plan.shots.first(where: { $0.id == shotID }),
              let intent = draft.shots.first(where: { $0.shotID == shotID }),
              let bible = try loadBible(dataRoot: dataRoot) else { throw GateBlocked("The current production shot or Bible is missing.") }
        let promotion = try PipelineShotPlanningPromotionStore.requireCurrent(projection: plan, dataRoot: dataRoot)
        let graph = try PipelineShotPlanningPromotionStore.plannedGraph(promotion: promotion, dataRoot: dataRoot)
        let ids = Set(promotion.resolutions.filter { $0.shotID == shotID }.compactMap { resolution -> String? in
            guard case .asset(let id, _) = resolution.outcome else { return nil }
            return graph.assets.first { $0.id == id }?.entityID
        })
        var visual = try PipelineMusicvideoPromptContextV2.current(projection: plan, dataRoot: dataRoot).map {
            PipelineMusicvideoPromptContextV2.visual(music: $0, shotID: shotID, still: boundaryRole != nil)
        } ?? []
        let continuity = try PipelineContinuityStore.requirements(for: .shot(shotID), board: board, dataRoot: dataRoot, frameRole: boundaryRole)
        if let boundaryRole, let iteration = try PipelineProductionFrameCandidates.currentIteration(
            shotID: shotID, role: boundaryRole, dataRoot: dataRoot) { visual += iteration.directives }
        let cutHandles = boundaryRole == nil
            ? try PipelineProductionCutHandles.current(shotID: shotID, projection: plan, dataRoot: dataRoot) : nil
        return PromptComposer.ShotProjection(execution: shot, intent: intent, bible: bible, entityIDs: ids.union(continuity.subjects.map(\.shownEntityID)).sorted(),
            boundaryRole: boundaryRole, visualDirectives: visual + continuity.directives(boundaryRole: boundaryRole), endBoundary: plan.endFrameBoundaries[shotID],
            cutHandles: cutHandles)
    }

    static func framePlan(shotID: String, modelID: String, dataRoot: URL, catalog: ModelCatalog, frameRole: String? = nil,
                          anchors: PipelineFrameContinuity.Anchors = .current) async throws -> FrameReferencePlanV1 {
        guard let model = catalog.image.first(where: { $0.id == modelID }) else {
            throw GateBlocked("The selected image model is unavailable.")
        }
        let capacity = model.maxReferenceImages
        return try await Task.detached(priority: .userInitiated) {
            try makeFramePlan(shotID: shotID, dataRoot: dataRoot, capacity: capacity, frameRole: frameRole, anchors: anchors)
        }.value
    }

    nonisolated private static func makeFramePlan(shotID: String, dataRoot: URL, capacity: Int, frameRole: String?,
                                                  anchors: PipelineFrameContinuity.Anchors) throws -> FrameReferencePlanV1 {
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        guard !projection.requiredFrameRoles(for: shotID).isEmpty else {
            throw GateBlocked("This shot has no Frames work.")
        }
        let promotion = try PipelineShotPlanningPromotionStore.requireCurrent(projection: projection, dataRoot: dataRoot)
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        guard let intent = draft.shots.first(where: { $0.shotID == shotID }) else { throw GateBlocked("The current shot draft is missing.") }
        let graph = try PipelineShotPlanningPromotionStore.plannedGraph(promotion: promotion, dataRoot: dataRoot)
        let continuity = try PipelineContinuityStore.requirements(for: .shot(shotID), board: board, dataRoot: dataRoot, frameRole: frameRole)
        var bindings: [FrameReferenceBindingV1] = []
        var deficits: [FrameReferenceDeficitV1] = []
        for obligation in intent.obligations where obligation.kind != .sourceFootage && obligation.kind != .geometry {
            guard let resolution = promotion.resolutions.first(where: { $0.shotID == shotID && $0.obligationID == obligation.id }) else {
                deficits.append(.init(requirementID: obligation.id, detail: "Resolve \(obligation.subject) before generating Frames."))
                continue
            }
            switch resolution.outcome {
            case .skipped:
                if obligation.required { deficits.append(.init(requirementID: obligation.id, detail: "A required reference was skipped.")) }
            case .asset(let id, let evidence):
                _ = try ProjectLocalFile.requireHash(evidence.sha256, at: evidence.path, dataRoot: dataRoot)
                _ = try FrameRasterizer.loadImage(at: ProjectLocalFile.resolve(evidence.path, dataRoot: dataRoot))
                guard let asset = graph.assets.first(where: { $0.id == id }), asset.approval == .approved,
                      asset.path == evidence.path, asset.sha256 == evidence.sha256 else {
                    throw GateBlocked("The frame reference does not match its actual approved planning asset.")
                }
                try PipelineProductionAssetEvidence.requireReferencePurpose(path: evidence.path, sha256: evidence.sha256,
                    semanticJobID: obligation.kind.rawValue, dataRoot: dataRoot)
                // With continuity rows a binding names the exact state it shows, so each boundary keeps only its own state.
                let entityID = continuity.isEnforced ? asset.stateID ?? asset.entityID : asset.entityID
                bindings.append(.init(path: evidence.path, sha256: evidence.sha256, role: obligation.kind.rawValue,
                    entityID: entityID ?? "", viewID: asset.viewID ?? "", purpose: obligation.requirement, requirementIDs: [obligation.id],
                    isRequired: obligation.required, priority: bindings.count))
            }
        }
        if let frameRole {
            guard projection.requiredFrameRoles(for: shotID).contains(frameRole) else { throw GateBlocked("This shot has no requested production frame role.") }
            if let geometry = try PipelineSpatialDerivationWriter.planningFrameReference(shotID: shotID, role: frameRole, dataRoot: dataRoot) {
                _ = try FrameRasterizer.loadImage(at: ProjectLocalFile.requireHash(geometry.sha256, at: geometry.path, dataRoot: dataRoot))
                bindings.insert(.init(path: geometry.path, sha256: geometry.sha256, role: "geometry", entityID: "", viewID: frameRole,
                    purpose: "Exact verified shot pose, camera and spatial layout only; appearance comes from the approved identity and style references.",
                    requirementIDs: ["native-shot-geometry-" + frameRole], isRequired: true, priority: 0), at: 0)
            }
            if let iteration = try PipelineProductionFrameCandidates.currentIteration(shotID: shotID, role: frameRole, dataRoot: dataRoot) {
                bindings += PipelineProductionFrameCandidates.iterationBindings(iteration)
            }
        }
        if continuity.isEnforced {
            let context = try PipelineContinuityStore.context(board: board, dataRoot: dataRoot)
            bindings = PipelineFrameContinuity.mergingSameImage(bindings)
            if let frameRole, let row = context.shots?.first(where: { $0.targetID == shotID }) {
                bindings = PipelineFrameContinuity.shownAtBoundary(bindings, row: row, role: frameRole, canon: context.canon)
            }
            bindings = PipelineFrameContinuity.requiringStateSheets(continuity, canon: context.canon, planned: bindings)
            for sheet in bindings where PipelineFrameContinuity.roles(of: sheet).contains(PipelineFrameContinuity.stateSheetRole) {
                try PipelineProductionAssetEvidence.requireReferencePurpose(path: sheet.path, sha256: sheet.sha256,
                    semanticJobID: ShotPlanningDraftV1.Obligation.Kind.stateVariant.rawValue, dataRoot: dataRoot)
            }
            switch anchors {
            case .recorded(let plan):
                bindings += try PipelineFrameContinuity.recordedAnchors(plan, projection: projection, dataRoot: dataRoot)
            case .current:
                let role = frameRole ?? "start"
                let otherViews = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine
                    ? PipelineFrameContinuity.neighboursWithAnotherView(shotID: shotID, role: role, shots: board.timing.shots,
                                                                        cameras: Dictionary(projection.shots.map { ($0.id, $0.camera) }, uniquingKeysWith: { first, _ in first }),
                                                                        endBoundaries: projection.endFrameBoundaries) : []
                bindings += PipelineFrameContinuity.anchors(shotID: shotID, role: role, rows: context.shots ?? [],
                    order: board.timing.mode == .multicam ? [shotID] : board.timing.shots.map(\.id),
                    predecessorShotID: continuity.predecessor?.shotID, canon: context.canon, planned: bindings,
                    excluding: otherViews) {
                        PipelineFrameContinuity.approvedFrame(shotID: $0, role: $1, projection: projection, dataRoot: dataRoot)
                    }
            }
        }
        let result = PipelineFrameContinuity.plan(shotID: shotID, capacity: capacity, bindings: bindings, deficits: deficits)
        guard result.isExecutable else { throw GateBlocked(result.deficits.map(\.detail).joined(separator: " ")) }
        return result
    }

    static func videoInputs(shotID: String, dataRoot: URL, editor: EditorViewModel?, catalog: ModelCatalog) throws -> VideoInputs {
        let inventory = try PipelineProductionPlanReadStore.inventory(dataRoot: dataRoot)
        let projection = inventory.projection
        guard let shot = projection.shots.first(where: { $0.id == shotID }), let plannedRequirement = shot.generationRequirement,
              let stored = inventory.shots.first(where: { $0.shotID == shotID }), let plannedRoute = stored.route,
              let template = stored.inputTemplate else { throw GateBlocked("Resolve this shot's current route and planned inputs first.") }
        _ = try PipelineContinuityStore.requirements(for: .shot(shotID), dataRoot: dataRoot)
        let promotion = try PipelineShotPlanningPromotionStore.requireCurrent(projection: projection, dataRoot: dataRoot)
        let chain = projection.chains.first { $0.shotID == shotID }
        let bible = try loadBible(dataRoot: dataRoot)
        let materialized: PipelineProductionInputMaterializer.Bundle? = chain == nil
            ? try PipelineProductionInputMaterializer.requireCurrent(shotID: shotID, dataRoot: dataRoot) : nil
        let route = materialized?.route ?? plannedRoute
        let requirement = materialized?.receipt.requirement ?? plannedRequirement
        guard let plannedRouteRef = promotion.routes.first(where: { $0.shotID == shotID })?.route else {
            throw GateBlocked("The planned shot has no immutable route binding.")
        }
        let activation = editor?.generationBatchCoordinator.providerActivation() ?? .current()
        let actualCatalog = catalog === ModelCatalog.shared ? (editor?.generationBatchCoordinator.modelCatalog ?? catalog) : catalog
        let (candidate, target) = try PipelineProductionRouting.liveRoute(route,
            candidates: actualCatalog.productionRouteCandidates(activation: activation, in: editor))
        guard try ProductionRequirementResolverV1.fingerprints(requirement: requirement, candidate: candidate.candidate).routeSHA256 == route.routeSHA256 else {
            throw GateBlocked("The planned shot no longer matches its reviewed provider route.")
        }
        let modes = Set([template.coreInputs.firstFrameModeID, template.coreInputs.lastFrameModeID,
            template.coreInputs.predecessorLastFrameModeID, template.coreInputs.sourceVideoModeID,
            template.coreInputs.audioTimingModeID].compactMap { $0 }.map(ProductionIdentifierNormalizerV1.canonical))
        let mode: String
        if modes.count == 1, let selected = modes.first { mode = selected }
        else if modes.isEmpty, requirement.modeIDs.count == 1, let selected = requirement.modeIDs.first { mode = selected }
        else { throw GateBlocked("Choose one executable production mode for this shot.") }
        let dialect = try PromptDialectRegistry.requireVideoDialect(modelID: candidate.modelID, endpointID: target.endpoint, modeID: mode)
        let routeRef = materialized?.receipt.route ?? plannedRouteRef
        let plan: ReferencePlanV2?
        let conditioning: [CanonicalArtifactReferenceV1]
        let references: [VideoPromptReferenceV1]
        let predecessor: RenderReviewV1.PredecessorRecipe?
        let inputPlanSHA256: String
        let orderedBindingsSHA256: String
        var knownAudioReferences: [CanonicalArtifactReferenceV1] = []
        if let chain {
            let strategy: RenderReviewV1.PredecessorRecipe.Strategy = chain.kind == .frameContinuation ? .frameContinuation : .nativeExtension
            let graph = try PipelineShotPlanningPromotionStore.plannedGraph(promotion: promotion, dataRoot: dataRoot)
            let demand = try PipelineShotPlanningPromotionStore.plannedDemands(for: shotID, promotion: promotion, dataRoot: dataRoot)
            if strategy == .frameContinuation, !demand.demands.isEmpty {
                throw GateBlocked("Frame continuation must use only its declared predecessor last frame.")
            }
            struct RecipeInput {
                let index: Int
                let slot: String
                let asset: AssetGraphNodeV1?
                let demand: ReferenceDemandV1?
            }
            var recipeInputs = try demand.demands.enumerated().map { index, item -> RecipeInput in
                guard let asset = graph.assets.first(where: { $0.id == item.assetID }), asset.approval == .approved else {
                    throw GateBlocked("The extension recipe has no actual approved original conditioning asset.")
                }
                _ = try ProjectLocalFile.requireHash(asset.sha256, at: asset.path, dataRoot: dataRoot)
                try PlanningSpatialAssetV1.requireDemandPurpose(item, asset: asset, targetShotID: shotID)
                try PipelineProductionAssetEvidence.requireReferencePurpose(path: asset.path, sha256: asset.sha256,
                    semanticJobID: item.semanticJobID, dataRoot: dataRoot,
                    geometry: asset.provenance.kindID == PlanningSpatialAssetV1.provenanceKindID)
                return RecipeInput(index: index, slot: item.inputSlotID, asset: asset, demand: item)
            }
            let futureSlot = strategy == .frameContinuation ? CoreReferenceInputSlotIDV1.firstFrame : CoreReferenceInputSlotIDV1.sourceVideo
            recipeInputs.append(RecipeInput(index: recipeInputs.count, slot: futureSlot, asset: nil, demand: nil))
            if let audioMode = template.coreInputs.audioTimingModeID {
                guard strategy == .nativeExtension else { throw GateBlocked("Frame continuation accepts only its predecessor last frame.") }
                let known = try PipelineProductionKnownAudio.requirePrepared(shotID: shotID, projection: projection,
                    modeID: audioMode, dataRoot: dataRoot)
                knownAudioReferences += known.references
                recipeInputs.append(RecipeInput(index: recipeInputs.count, slot: known.demand.inputSlotID,
                    asset: known.asset, demand: known.demand))
            }
            let slots = Dictionary(uniqueKeysWithValues: candidate.candidate.inputSlots.map { ($0.id, $0) })
            recipeInputs.sort {
                let left = ProductionInputSlotAliasV1.slot($0.slot, in: slots)?.requestOrder ?? Int.max
                let right = ProductionInputSlotAliasV1.slot($1.slot, in: slots)?.requestOrder ?? Int.max
                return left == right ? $0.index < $1.index : left < right
            }
            var actualReferences: [CanonicalArtifactReferenceV1] = []
            var promptReferences: [VideoPromptReferenceV1] = []
            var counts: [AssetPhysicalModalityV1: Int] = [:]
            for input in recipeInputs {
                if let asset = input.asset, let item = input.demand {
                    actualReferences.append(.init(id: asset.id, role: item.semanticJobID, path: asset.path, sha256: asset.sha256))
                    counts[asset.modality, default: 0] += 1
                    promptReferences.append(.init(planIndex: promptReferences.count, modalityIndex: counts[asset.modality] ?? 1,
                        modality: modality(asset.modality), role: referenceRole(semanticJobID: item.semanticJobID, asset: asset, bible: bible),
                        semanticJobID: item.semanticJobID, assetID: asset.id, entityID: asset.entityID, stateID: asset.stateID, viewID: asset.viewID,
                        preservationScopeIDs: item.preservationScopeIDs))
                } else {
                    let physical: AssetPhysicalModalityV1 = strategy == .frameContinuation ? .image : .video
                    let jobID = strategy == .frameContinuation ? CoreReferenceSemanticJobIDV1.predecessorLastFrame : CoreReferenceSemanticJobIDV1.sourceVideo
                    counts[physical, default: 0] += 1
                    promptReferences.append(.init(planIndex: promptReferences.count, modalityIndex: counts[physical] ?? 1,
                        modality: modality(physical), role: referenceRole(semanticJobID: jobID, asset: nil, bible: bible), semanticJobID: jobID,
                        assetID: "planned-predecessor-" + chain.predecessorShotID))
                }
            }
            predecessor = .init(strategy: strategy, predecessorShotID: chain.predecessorShotID,
                extensionModeID: strategy == .nativeExtension ? mode : nil, permittedOriginalReferences: actualReferences)
            plan = nil
            conditioning = actualReferences
            references = promptReferences
            struct Recipe: Encodable { let chain: ProductionPlanProjectionV1.ChainBinding; let originalReferences: [CanonicalArtifactReferenceV1] }
            inputPlanSHA256 = FileDigest.sha256(of: try PlanningWriterIO.json(Recipe(chain: chain, originalReferences: actualReferences)))
            orderedBindingsSHA256 = FileDigest.sha256(of: try PlanningWriterIO.json(references))
        } else {
            guard let materialized else { throw GateBlocked("Prepare the actual shot inputs before compiling.") }
            let graph = materialized.graph
            let referencePlan = materialized.plan
            let assets = Dictionary(uniqueKeysWithValues: graph.assets.map { ($0.id, $0) })
            var counts: [AssetPhysicalModalityV1: Int] = [:]
            references = try referencePlan.bindings.enumerated().map { index, binding in
                guard let asset = assets[binding.assetID] else { throw GateBlocked("A planned conditioning asset is missing.") }
                try PipelineProductionAssetEvidence.requireReferencePurpose(path: asset.path, sha256: asset.sha256,
                    semanticJobID: binding.semanticJobID, dataRoot: dataRoot,
                    geometry: asset.provenance.kindID == PlanningSpatialAssetV1.provenanceKindID)
                counts[binding.modality, default: 0] += 1
                return .init(planIndex: index, modalityIndex: counts[binding.modality] ?? 1,
                    modality: modality(binding.modality), role: referenceRole(semanticJobID: binding.semanticJobID, asset: asset, bible: bible),
                    semanticJobID: binding.semanticJobID,
                    assetID: binding.assetID, entityID: asset.entityID, stateID: asset.stateID,
                    viewID: asset.viewID, preservationScopeIDs: binding.preservationScopeIDs)
            }
            plan = referencePlan
            conditioning = referencePlan.bindings.map { .init(id: $0.assetID, role: $0.semanticJobID, path: $0.path, sha256: $0.sha256) }
            predecessor = nil
            inputPlanSHA256 = materialized.receipt.referencePlan.sha256
            orderedBindingsSHA256 = FileDigest.sha256(of: try PlanningWriterIO.json(referencePlan.bindings))
        }
        return VideoInputs(route: route, target: target, modelID: candidate.modelID, modeID: mode, dialect: dialect,
            plan: plan, conditioning: conditioning, references: references, predecessor: predecessor,
            routeReference: routeRef, artifactReferences: (materialized.map {
                [$0.reference, $0.receipt.graph, $0.receipt.demands, $0.receipt.route, $0.receipt.referencePlan]
                    + $0.receipt.inputs + $0.receipt.sourceMedia
            } ?? []) + knownAudioReferences + promotion.artifactReferences + [try PlanningWriterIO.reference(ShotPlanningPromotionV1.currentPath,
                id: "current-production-promotion", role: "core.production-promotion", dataRoot: dataRoot)],
            routeSHA256: try FileDigest.sha256(of: ProjectLocalFile.resolve(routeRef.path, dataRoot: dataRoot)),
            inputPlanSHA256: inputPlanSHA256, orderedBindingsSHA256: orderedBindingsSHA256)
    }

    static func binding(shotID: String, modality: PromptComposer.Modality, modelID: String?, dataRoot: URL,
                        editor: EditorViewModel?, catalog: ModelCatalog, projectKey: String,
                        styleFingerprint: String, compilerInputsSHA256: String, frameRole: String? = nil) async throws -> PromptBinding {
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        guard let shot = projection.shots.first(where: { $0.id == shotID }) else { throw GateBlocked("The production shot is missing.") }
        let fingerprint = FileDigest.sha256(of: try PlanningWriterIO.json(projection))
        if case .video = modality {
            let inputs = try videoInputs(shotID: shotID, dataRoot: dataRoot, editor: editor, catalog: catalog)
            guard modelID == nil || modelID == inputs.modelID else { throw GateBlocked("Compile this shot with its current planned model.") }
            return PromptBinding(projectKey: projectKey, shotId: shotID, shotFingerprint: fingerprint,
                routeArtifactSHA256: inputs.routeSHA256, requirementSHA256: inputs.route.requirementSHA256,
                capabilitiesSHA256: inputs.route.capabilitiesSHA256, routeSHA256: inputs.route.routeSHA256,
                referencePlanSHA256: inputs.inputPlanSHA256, orderedBindingsSHA256: inputs.orderedBindingsSHA256,
                styleFingerprint: styleFingerprint, compilerInputsSHA256: compilerInputsSHA256,
                promptDialectID: inputs.dialect.id, promptDialectVersion: inputs.dialect.version)
        }
        guard shot.sourceMode == .generated, let modelID else { throw GateBlocked("Only generated production shots enter Frames.") }
        let frames = try await framePlan(shotID: shotID, modelID: modelID, dataRoot: dataRoot, catalog: catalog, frameRole: frameRole)
        return PromptBinding(projectKey: projectKey, shotId: shotID, shotFingerprint: fingerprint,
            styleFingerprint: styleFingerprint, compilerInputsSHA256: compilerInputsSHA256,
            frameReferencePlanSHA256: frames.fingerprint, frameRole: frameRole)
    }

    static func videoContext(shotID: String, modelID: String, dataRoot: URL, editor: EditorViewModel?,
                             catalog: ModelCatalog, binding: PromptBinding) throws -> PromptComposer.VideoContext {
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        let inputs = try videoInputs(shotID: shotID, dataRoot: dataRoot, editor: editor, catalog: catalog)
        guard inputs.modelID == modelID, inputs.routeSHA256 == binding.routeArtifactSHA256,
              inputs.inputPlanSHA256 == binding.referencePlanSHA256,
              inputs.orderedBindingsSHA256 == binding.orderedBindingsSHA256,
              let shot = projection.shots.first(where: { $0.id == shotID }) else { throw GateBlocked("The compiled production route changed.") }
        let music = try PipelineMusicvideoPromptContextV2.current(projection: projection, dataRoot: dataRoot)
        let performance = try music.map {
            try PipelineMusicvideoPromptContextV2.performance(music: $0, shotID: shotID,
                audioLabel: inputs.references.first(where: { $0.role == .audioTiming })?.providerLabel)
        } ?? []
        // Beats count from the start of the visible shot; the ordered video starts earlier by the extra footage.
        let lead = try PipelineProductionCutHandles.current(shotID: shotID, projection: projection, dataRoot: dataRoot)?.pre ?? 0
        return .init(modeID: inputs.modeID, dialect: inputs.dialect, references: inputs.references,
            startState: shot.startState.summary, endState: shot.endState.summary,
            blocking: shot.blocking.map { [$0.entityID, $0.relation, $0.performance ?? ""].filter { !$0.isEmpty }.joined(separator: ": ") },
            timedActionBeats: shot.timedActionBeats.map { .init(timeSeconds: $0.timeSeconds + lead, action: $0.action) },
            continuityLocks: shot.continuityLocks, transitionIntent: shot.transitionIntent,
            packDirectives: performance)
    }

    private static func modality(_ value: AssetPhysicalModalityV1) -> VideoPromptReferenceModalityV1 {
        switch value { case .image: .image; case .video: .video; case .audio: .audio; case .geometry: .geometry }
    }

    /// The one answer to what a reference is for in a video prompt. A predecessor not rendered yet has no asset.
    static func referenceRole(semanticJobID: String, asset: AssetGraphNodeV1?, bible: Bible?) -> VideoPromptReferenceRoleV1 {
        if asset?.provenance.kindID == PlanningSpatialAssetV1.provenanceKindID { return .other }
        switch ProductionIdentifierNormalizerV1.canonical(semanticJobID) {
        case CoreReferenceSemanticJobIDV1.firstFrame, CoreReferenceSemanticJobIDV1.predecessorLastFrame: return .startFrame
        case CoreReferenceSemanticJobIDV1.lastFrame: return .endFrame
        case CoreReferenceSemanticJobIDV1.sourceVideo: return .sourceVideo
        case CoreReferenceSemanticJobIDV1.audioTiming: return .audioTiming
        case CoreReferenceSemanticJobIDV1.styleReference: return .style
        case CoreReferenceSemanticJobIDV1.lightingReference: return .lighting
        case CoreReferenceSemanticJobIDV1.motionReference: return .motion
        case CoreReferenceSemanticJobIDV1.voiceReference: return .voice
        default: break
        }
        switch asset?.entityID.flatMap({ bible?.lookupId($0) }) {
        case .character, .ensemble: return .character
        case .location: return .location
        case .prop: return .prop
        case nil: return .other
        }
    }
}
