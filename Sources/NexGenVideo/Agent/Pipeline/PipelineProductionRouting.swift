import Foundation
import NexGenEngine

enum PipelineProductionRoutingError: Error, Equatable {
    case shotNotFound(String)
    case generationRequirementMissing(String)
    case noMatchingRoute(ProductionRouteNoMatchV1)
    case requiredInputsUnsupported(ReferencePlanFailureV2)
    case providerAdapterUnsupported([CapabilityOfferingIdentityV1])
    case selectedCatalogModelMissing
    case publicationInvalid(String)
    case publicationFailed(String)
    case providerInputsUnsatisfiable([String])
}

private struct PipelineProductionRoutingPublicationSnapshot: Decodable {
    static let schemaVersion = "production-routing-publication/v1"

    let schema: String
    let routeArtifactSHA256: String

    private enum CodingKeys: String, CodingKey {
        case schema
        case routeArtifactSHA256 = "route_artifact_sha256"
    }
}

struct PipelineProductionRouteSelection {
    let modelID: String
    let target: ResolvedGenerationTarget
    let requirement: ProductionRequirementV1
    let route: ProductionRouteV1
    let routeArtifactSHA256: String
    let referencePlan: ReferencePlanV2
    let referencePlanSHA256: String
    let orderedBindingsSHA256: String
}

typealias ProductionRouteCandidateProvider = (
    ProviderActivation
) -> [CatalogProductionRouteCandidate]

@MainActor
enum PipelineProductionRouting {
    private struct Publication: Codable, Equatable {
        static let schemaVersion = "production-routing-publication/v1"

        let schema: String
        let routeArtifactSHA256: String
        let referencePlanSHA256: String
        let orderedBindingsSHA256: String

        private enum CodingKeys: String, CodingKey {
            case schema
            case routeArtifactSHA256 = "route_artifact_sha256"
            case referencePlanSHA256 = "reference_plan_sha256"
            case orderedBindingsSHA256 = "ordered_bindings_sha256"
        }

        init(
            routeData: Data,
            referencePlanData: Data,
            orderedBindingsData: Data
        ) {
            schema = Self.schemaVersion
            routeArtifactSHA256 = FileDigest.sha256(of: routeData)
            referencePlanSHA256 = FileDigest.sha256(of: referencePlanData)
            orderedBindingsSHA256 = FileDigest.sha256(of: orderedBindingsData)
        }
    }

    nonisolated static func isProductionV2(dataRoot: URL) throws -> Bool {
        let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: FrameInventory.projectHome(of: dataRoot))
        return try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaration.binding,
            expectedProductionContract: declaration.productionContract)?.isProductionV2 == true
    }

    static func resolveAndWrite(
        shotID: String,
        dataRoot: URL,
        activation: ProviderActivation = .current(),
        candidateProvider: ProductionRouteCandidateProvider = {
            ModelCatalog.shared.productionRouteCandidates(activation: $0)
        },
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> PipelineProductionRouteSelection {
        guard let selection = try resolveOptions(
            shotID: shotID,
            dataRoot: dataRoot,
            activation: activation,
            candidateProvider: candidateProvider
        ).first else {
            throw PipelineProductionRoutingError.selectedCatalogModelMissing
        }
        // The session's own declaration decides the workflow, so a contract that disappears on disk cannot reopen the old route.
        if try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract)?.isProductionV2 == true { return selection }
        try publish(
            route: selection.route,
            referencePlan: selection.referencePlan,
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        return selection
    }

    static func resolveAndWrite(
        shotID: String,
        dataRoot: URL,
        target: ResolvedGenerationTarget,
        activation: ProviderActivation = .current(),
        candidateProvider: ProductionRouteCandidateProvider = {
            ModelCatalog.shared.productionRouteCandidates(activation: $0)
        },
        declaredPack: String? = nil,
        declaredBinding: ProjectPackBinding? = nil,
        declaredProductionContract: HostProductionContractBinding?
    ) throws -> PipelineProductionRouteSelection {
        guard let selection = try resolveOptions(
            shotID: shotID,
            dataRoot: dataRoot,
            activation: activation,
            candidateProvider: candidateProvider
        ).first(where: { $0.target == target }) else {
            throw PipelineProductionRoutingError.selectedCatalogModelMissing
        }
        // The session's own declaration decides the workflow, so a contract that disappears on disk cannot reopen the old route.
        if try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaredBinding,
            expectedProductionContract: declaredProductionContract)?.isProductionV2 == true { return selection }
        try publish(
            route: selection.route,
            referencePlan: selection.referencePlan,
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        return selection
    }

    static func resolveOptions(
        shotID: String,
        dataRoot: URL,
        activation: ProviderActivation = .current(),
        candidateProvider: ProductionRouteCandidateProvider = {
            ModelCatalog.shared.productionRouteCandidates(activation: $0)
        }
    ) throws -> [PipelineProductionRouteSelection] {
        if try isProductionV2(dataRoot: dataRoot) {
            return [try requireCurrent(shotID: shotID, dataRoot: dataRoot, activation: activation, candidateProvider: candidateProvider)]
        }
        let dependencies = try loadDependencies(shotID: shotID, dataRoot: dataRoot)
        let records = candidateProvider(activation)
        let matches = try ProductionRequirementResolverV1.matchingRoutes(
            requirement: dependencies.requirement,
            demandSet: dependencies.demandSet,
            assetGraph: dependencies.assetGraph,
            dataRoot: dataRoot,
            candidates: records.map(\.candidate)
        )
        if matches.isEmpty {
            let resolution = try ProductionRequirementResolverV1.resolve(
                requirement: dependencies.requirement,
                demandSet: dependencies.demandSet,
                assetGraph: dependencies.assetGraph,
                dataRoot: dataRoot,
                candidates: records.map(\.candidate)
            )
            if case .noMatch(let noMatch) = resolution {
                throw PipelineProductionRoutingError.noMatchingRoute(noMatch)
            }
            throw PipelineProductionRoutingError.selectedCatalogModelMissing
        }
        var selections: [PipelineProductionRouteSelection] = []
        var firstFailure: ReferencePlanFailureV2?
        var conditioningFailure: ConditioningStrategyValidationErrorV1?
        var adapterFailures: [CapabilityOfferingIdentityV1] = []
        var adapterDeficits: [String: String] = [:]
        for match in matches {
            guard let record = records.first(where: {
                $0.candidate == match.candidate && $0.target != nil
            }), let target = record.target else {
                continue
            }
            let buildResult = try ReferencePlannerV2.plan(
                id: "reference-plan-\(shotID)",
                dataRoot: dataRoot,
                route: match.route,
                requirement: dependencies.requirement,
                demandSet: dependencies.demandSet,
                graph: dependencies.assetGraph,
                candidate: match.candidate
            )
            guard case .plan(let referencePlan) = buildResult else {
                if case .requiredInputsUnsupported(let failure) = buildResult,
                   firstFailure == nil {
                    firstFailure = failure
                }
                continue
            }
            do {
                try PipelineConditioningStrategyStore.validate(
                    shotID: shotID,
                    referencePlan: referencePlan,
                    dataRoot: dataRoot
                )
            } catch let error as ConditioningStrategyValidationErrorV1 {
                guard case .referencePlanMismatch = error else { throw error }
                conditioningFailure = conditioningFailure ?? error
                continue
            }
            guard providerAdapterSupports(
                referencePlan: referencePlan,
                route: match.route,
                target: target,
                modelID: record.modelID,
                requirement: dependencies.requirement
            ) else {
                adapterFailures.append(match.route.offering)
                adapterDeficits[match.route.offering.offeringID] = providerAdapterDeficit(
                    referencePlan: referencePlan,
                    route: match.route,
                    target: target,
                    modelID: record.modelID,
                    requirement: dependencies.requirement
                )
                continue
            }
            selections.append(try makeSelection(
                modelID: record.modelID,
                target: target,
                requirement: dependencies.requirement,
                route: match.route,
                referencePlan: referencePlan
            ))
        }
        if selections.isEmpty {
            if let conditioningFailure { throw conditioningFailure }
            if let firstFailure {
                throw PipelineProductionRoutingError.requiredInputsUnsupported(firstFailure)
            }
            if !adapterFailures.isEmpty {
                let offerings = adapterFailures.sorted { $0.offeringID < $1.offeringID }
                guard !adapterDeficits.isEmpty else {
                    throw PipelineProductionRoutingError.providerAdapterUnsupported(offerings)
                }
                throw PipelineProductionRoutingError.providerInputsUnsatisfiable(offerings.map {
                    adapterDeficits[$0.offeringID]
                        ?? "\($0.offeringID): its installed request adapter cannot preserve the exact requirement and ordered inputs."
                })
            }
            throw PipelineProductionRoutingError.selectedCatalogModelMissing
        }
        return selections
    }

    static func requireCurrent(
        shotID: String,
        dataRoot: URL,
        activation: ProviderActivation = .current(),
        candidateProvider: ProductionRouteCandidateProvider = {
            ModelCatalog.shared.productionRouteCandidates(activation: $0)
        }
    ) throws -> PipelineProductionRouteSelection {
        if try isProductionV2(dataRoot: dataRoot) {
            let bundle = try PipelineProductionInputMaterializer.requireCurrent(shotID: shotID, dataRoot: dataRoot)
            guard let record = candidateProvider(activation).first(where: {
                $0.candidate.providerActivated && $0.candidate.liveAvailable && $0.target != nil
                    && $0.candidate.capabilities.offering == bundle.route.offering
                    && ProductionRouteCapabilitySnapshotV1(candidate: $0.candidate) == bundle.route.capabilitySnapshot
            }), let target = record.target,
                try ProductionRequirementResolverV1.revalidate(bundle.route, requirement: bundle.receipt.requirement,
                    demandSet: bundle.demands, assetGraph: bundle.graph, dataRoot: dataRoot, candidate: record.candidate,
                    assetGraphPath: bundle.receipt.graph.path),
                providerAdapterSupports(referencePlan: bundle.plan, route: bundle.route, target: target,
                    modelID: record.modelID, requirement: bundle.receipt.requirement) else {
                throw PipelineProductionRoutingError.publicationInvalid("The reviewed production route is no longer executable with these exact inputs.")
            }
            let selection = try makeSelection(modelID: record.modelID, target: target, requirement: bundle.receipt.requirement,
                route: bundle.route, referencePlan: bundle.plan)
            guard selection.routeArtifactSHA256 == bundle.receipt.route.sha256,
                  selection.referencePlanSHA256 == bundle.receipt.referencePlan.sha256 else {
                throw PipelineProductionRoutingError.publicationInvalid("The production route differs from its immutable materialization.")
            }
            return selection
        }
        let dependencies = try loadDependencies(shotID: shotID, dataRoot: dataRoot)
        let directory = routingDirectory(shotID: shotID, dataRoot: dataRoot)
        let routeURL = directory.appendingPathComponent("route.v1.json")
        let planURL = directory.appendingPathComponent("plan.v2.json")
        let publicationURL = directory.appendingPathComponent("publication.v1.json")
        do {
            try requireSafeDirectory(directory, dataRoot: dataRoot, allowMissing: false)
            let publicationBefore = try Data(contentsOf: publicationURL)
            let routeData = try Data(contentsOf: routeURL)
            let planData = try Data(contentsOf: planURL)
            let publicationAfter = try Data(contentsOf: publicationURL)
            guard publicationBefore == publicationAfter else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The routing publication changed while it was being read."
                )
            }
            let publication = try JSONDecoder().decode(
                Publication.self,
                from: publicationAfter
            )
            guard publication.schema == Publication.schemaVersion,
                  publication.routeArtifactSHA256 == FileDigest.sha256(of: routeData),
                  publication.referencePlanSHA256 == FileDigest.sha256(of: planData) else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The routing publication does not match its committed bytes."
                )
            }
            let route = try JSONDecoder().decode(ProductionRouteV1.self, from: routeData)
            let records = candidateProvider(activation)
            guard let record = records.first(where: {
                $0.candidate.capabilities.offering == route.offering
                    && ProductionRouteCapabilitySnapshotV1(candidate: $0.candidate)
                        == route.capabilitySnapshot
                    && $0.target != nil
            }), let target = record.target else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The selected provider route is no longer in the live catalog."
                )
            }
            guard try ProductionRequirementResolverV1.revalidate(
                route,
                requirement: dependencies.requirement,
                demandSet: dependencies.demandSet,
                assetGraph: dependencies.assetGraph,
                dataRoot: dataRoot,
                candidate: record.candidate
            ) else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The selected provider route is no longer current."
                )
            }
            let referencePlan = try ReferencePlanCanonicalCodecV2.decode(
                planData,
                dataRoot: dataRoot,
                route: route,
                requirement: dependencies.requirement,
                demandSet: dependencies.demandSet,
                graph: dependencies.assetGraph,
                candidate: record.candidate
            )
            try PipelineConditioningStrategyStore.validate(
                shotID: shotID,
                referencePlan: referencePlan,
                dataRoot: dataRoot
            )
            let selection = try makeSelection(
                modelID: record.modelID,
                target: target,
                requirement: dependencies.requirement,
                route: route,
                referencePlan: referencePlan
            )
            guard selection.routeArtifactSHA256 == publication.routeArtifactSHA256,
                  selection.referencePlanSHA256 == publication.referencePlanSHA256,
                  selection.orderedBindingsSHA256 == publication.orderedBindingsSHA256 else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The routing publication does not match its ordered bindings."
                )
            }
            return selection
        } catch let error as PipelineProductionRoutingError {
            throw error
        } catch {
            throw PipelineProductionRoutingError.publicationInvalid(
                error.localizedDescription
            )
        }
    }

    nonisolated static func disciplineSidecar(
        shotlist: Shotlist,
        dataRoot: URL
    ) -> ProductionDisciplineSidecarV1 {
        let executionPlan: ExecutionPlanV1
        do {
            executionPlan = try PipelineExecutionPlanWriter.load(dataRoot: dataRoot).0
            try PipelineExecutionPlanWriter.requireCurrentShotlistBinding(dataRoot: dataRoot)
        } catch {
            return ProductionDisciplineSidecarV1(routesByShotID: [:])
        }

        let executionShots = Dictionary(uniqueKeysWithValues: executionPlan.shots.map {
            ($0.id, $0)
        })
        var routes: [String: ProductionRouteDisciplineV1] = [:]
        for shot in shotlist.shots {
            guard let requirement = executionShots[shot.id]?.generationRequirement,
                  let route = try? persistedDisciplineRoute(
                      shotID: shot.id,
                      projectID: shotlist.project,
                      requirement: requirement,
                      dataRoot: dataRoot
                  ) else {
                continue
            }
            routes[shot.id] = route
        }
        return ProductionDisciplineSidecarV1(routesByShotID: routes)
    }

    nonisolated private static func persistedDisciplineRoute(
        shotID: String,
        projectID: String,
        requirement: ProductionRequirementV1,
        dataRoot: URL
    ) throws -> ProductionRouteDisciplineV1 {
        let routePath = PipelineLayout.productionRouteFile(shotID: shotID)
        let directory = (routePath as NSString).deletingLastPathComponent
        let publicationPath = (directory as NSString).appendingPathComponent(
            "publication.v1.json"
        )
        let routeURL = try ProjectLocalFile.resolve(routePath, dataRoot: dataRoot)
        let publicationURL = try ProjectLocalFile.resolve(
            publicationPath,
            dataRoot: dataRoot
        )
        let publicationBefore = try Data(contentsOf: publicationURL)
        let routeData = try Data(contentsOf: routeURL)
        let publicationAfter = try Data(contentsOf: publicationURL)
        guard publicationBefore == publicationAfter else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The routing publication changed while it was being read."
            )
        }
        let publication = try JSONDecoder().decode(
            PipelineProductionRoutingPublicationSnapshot.self,
            from: publicationAfter
        )
        let route = try JSONDecoder().decode(ProductionRouteV1.self, from: routeData)
        let candidate = ProductionRouteCandidateV1(
            capabilities: route.capabilitySnapshot.capabilities,
            providerActivated: true,
            liveAvailable: true,
            qualityScore: route.qualityScore,
            preferenceScore: route.preferenceScore,
            qualityTargetIDs: route.capabilitySnapshot.qualityTargetIDs,
            satisfiedProductionProfileRequirementIDs:
                route.capabilitySnapshot.satisfiedProductionProfileRequirementIDs,
            inputSlots: route.capabilitySnapshot.inputSlots,
            estimatedCost: route.estimatedCost,
            estimatedLatencySeconds: route.estimatedLatencySeconds
        )
        let fingerprints = try ProductionRequirementResolverV1.fingerprints(
            requirement: requirement,
            candidate: candidate
        )
        guard publication.schema
                == PipelineProductionRoutingPublicationSnapshot.schemaVersion,
              publication.routeArtifactSHA256 == FileDigest.sha256(of: routeData),
              route.schema == productionRouteV1Schema,
              route.id == "route-\(shotID)",
              route.projectID == projectID,
              route.shotID == shotID,
              route.offering == route.capabilitySnapshot.capabilities.offering,
              route.capabilitySnapshot == ProductionRouteCapabilitySnapshotV1(
                  candidate: candidate
              ),
              route.requirementSHA256 == fingerprints.requirementSHA256,
              route.capabilitiesSHA256 == fingerprints.capabilitiesSHA256,
              route.routeSHA256 == fingerprints.routeSHA256 else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The persisted routing discipline is no longer current."
            )
        }
        return ProductionRouteDisciplineV1(
            capabilityProfile: route.capabilitySnapshot.capabilities.effective
        )
    }

    static func validateSubmission(
        genInput: GenerationInput,
        target: ResolvedGenerationTarget,
        references: [MediaAsset],
        editor: EditorViewModel
    ) throws {
        guard let proof = genInput.productionRouting else {
            if let shotID = genInput.promptShotId, shotID != "none" {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "A shot-bound video submission has no production-routing proof."
                )
            }
            return
        }
        let offeringCapabilitiesData = try ReferencePlanCanonicalCodecV2.encode(
            proof.offeringCapabilities
        )
        guard proof.schema == ProductionGenerationRoutingProofV1.schemaVersion,
              proof.modelID == genInput.model,
              proof.shotID == genInput.promptShotId,
              proof.matches(target),
              proof.offeringCapabilities.contractViolation == nil,
              validSHA256(proof.offeringCapabilitiesSHA256),
              proof.offeringCapabilitiesSHA256
                == FileDigest.sha256(of: offeringCapabilitiesData),
              let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The generation-routing proof does not match the submitted job."
            )
        }
        if try isProductionV2(dataRoot: dataRoot) {
            try PipelineProductionSubmissionAuthority.requireReviewed(input: genInput, proof: proof, editor: editor, dataRoot: dataRoot)
        }
        let selection = try requireCurrent(
            shotID: proof.shotID,
            dataRoot: dataRoot,
            activation: editor.generationBatchCoordinator.providerActivation(),
            candidateProvider: { editor.generationBatchCoordinator.modelCatalog.productionRouteCandidates(activation: $0) }
        )
        guard selection.modelID == proof.modelID,
              selection.target == target,
              selection.route.projectID == proof.projectID,
              selection.route.offering.offeringID == proof.offeringID,
              selection.routeArtifactSHA256 == proof.routeArtifactSHA256,
              selection.route.requirementSHA256 == proof.requirementSHA256,
              selection.route.capabilitiesSHA256 == proof.capabilitiesSHA256,
              selection.route.routeSHA256 == proof.routeSHA256,
              selection.referencePlanSHA256 == proof.referencePlanSHA256,
              selection.orderedBindingsSHA256 == proof.orderedBindingsSHA256,
              providerAdapterSupports(
                  referencePlan: selection.referencePlan,
                  route: selection.route,
                  target: target,
                  modelID: selection.modelID,
                  requirement: selection.requirement
              ),
              selection.referencePlan.bindings.count == proof.orderedBindings.count,
              references.map(\.id) == proof.orderedBindings.map(\.mediaAssetID),
              submissionMatchesRequirement(
                  genInput,
                  requirement: proof.requirement
              ) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The submitted job no longer matches its current route and ordered ReferencePlan."
            )
        }
        for (binding, submitted) in zip(
            selection.referencePlan.bindings,
            proof.orderedBindings
        ) {
            guard binding.demandID == submitted.demandID,
                  binding.assetID == submitted.graphAssetID,
                  binding.assetVersion == submitted.graphAssetVersion,
                  binding.path == submitted.path,
                  binding.sha256 == submitted.sha256,
                  binding.modality.rawValue == submitted.modalityID,
                  ProductionIdentifierNormalizerV1.matches(
                      binding.semanticJobID,
                      submitted.semanticJobID
                  ),
                  ProductionIdentifierNormalizerV1.matches(
                      binding.inputSlotID,
                      submitted.inputSlotID
                  ),
                  binding.modeID == submitted.modeID,
                  let media = references.first(where: {
                      $0.id == submitted.mediaAssetID
                  }) else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "A submitted input does not match its exact ReferencePlan binding."
                )
            }
            let plannedURL = try ProjectLocalFile.requireHash(
                submitted.sha256,
                at: submitted.path,
                dataRoot: dataRoot
            ).standardizedFileURL.resolvingSymlinksInPath()
            guard media.url.standardizedFileURL.resolvingSymlinksInPath() == plannedURL else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "A submitted input path no longer matches its exact project bytes."
                )
            }
        }
        let semantic = Dictionary(
            grouping: proof.orderedBindings,
            by: { ProductionIdentifierNormalizerV1.canonical($0.semanticJobID) }
        )
        let sourceID = semantic[CoreReferenceSemanticJobIDV1.sourceVideo]?.first?.mediaAssetID
        let startID = (
            semantic[CoreReferenceSemanticJobIDV1.predecessorLastFrame]
                ?? semantic[CoreReferenceSemanticJobIDV1.firstFrame]
        )?.first?.mediaAssetID
        let endID = semantic[CoreReferenceSemanticJobIDV1.lastFrame]?.first?.mediaAssetID
        let ordinary = proof.orderedBindings.filter {
            ![
                CoreReferenceSemanticJobIDV1.sourceVideo,
                CoreReferenceSemanticJobIDV1.firstFrame,
                CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                CoreReferenceSemanticJobIDV1.lastFrame,
            ].contains(ProductionIdentifierNormalizerV1.canonical($0.semanticJobID))
        }
        guard genInput.sourceVideoAssetId == sourceID,
              genInput.startFrameAssetId == startID,
              genInput.endFrameAssetId == endID,
              (genInput.referenceImageAssetIds ?? [])
                == ordinary.filter { $0.modalityID == "image" }.map(\.mediaAssetID),
              (genInput.referenceVideoAssetIds ?? [])
                == ordinary.filter { $0.modalityID == "video" }.map(\.mediaAssetID),
              (genInput.referenceAudioAssetIds ?? [])
                == ordinary.filter { $0.modalityID == "audio" }.map(\.mediaAssetID) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The provider submission's semantic input slots differ from the ReferencePlan."
            )
        }
    }

    private static func submissionMatchesRequirement(
        _ input: GenerationInput,
        requirement: ProductionRequirementV1
    ) -> Bool {
        if let requested = requirement.duration {
            switch input.videoDuration ?? .seconds(input.duration) {
            case .automatic:
                guard requested.allowsAutomatic else { return false }
            case .seconds(let seconds):
                let value = Double(seconds)
                guard requested.preferredSeconds.map({ $0 == value }) ?? true,
                      requested.minimumSeconds.map({ value >= $0 }) ?? true,
                      requested.maximumSeconds.map({ value <= $0 }) ?? true else {
                    return false
                }
            }
        }
        if let aspectRatio = requirement.aspectRatio,
           aspectRatio.caseInsensitiveCompare(input.aspectRatio) != .orderedSame {
            return false
        }
        if let resolution = requirement.resolution,
           resolution.caseInsensitiveCompare(input.resolution ?? "") != .orderedSame {
            return false
        }
        return !requirement.requiresOutputAudio || input.generateAudio == true
    }

    static func validateProviderEnvelope(
        genInput: GenerationInput,
        target: ResolvedGenerationTarget,
        params: BackendGenerationParams,
        uploadedReferences: [String]
    ) throws {
        guard let proof = genInput.productionRouting else { return }
        guard inputPolicyMatchesRoute(target: target, route: proof.route),
              let capabilities = target.binding?.resolvedVideoCapabilities,
              case .video(let video) = params,
              video.prompt == genInput.prompt,
              videoMatchesGenerationInput(video, genInput: genInput),
              videoMatchesRequirement(video, requirement: proof.requirement),
              uploadedReferences.count == proof.orderedBindings.count else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The provider request envelope does not match the routed video job."
            )
        }
        let inputPolicy = capabilities.inputPolicy
        var imageIndex = 0
        var videoIndex = 0
        var audioIndex = 0
        var actualOrder: [String] = []
        for binding in proof.orderedBindings {
            let value: String?
            switch ProductionIdentifierNormalizerV1.canonical(binding.semanticJobID) {
            case CoreReferenceSemanticJobIDV1.sourceVideo:
                value = video.sourceVideoURL
            case CoreReferenceSemanticJobIDV1.firstFrame,
                 CoreReferenceSemanticJobIDV1.predecessorLastFrame:
                value = video.startFrameURL
            case CoreReferenceSemanticJobIDV1.lastFrame:
                value = video.endFrameURL
            default:
                switch binding.modalityID {
                case "image":
                    value = video.referenceImageURLs.indices.contains(imageIndex)
                        ? video.referenceImageURLs[imageIndex]
                        : nil
                    imageIndex += 1
                case "video":
                    value = video.referenceVideoURLs.indices.contains(videoIndex)
                        ? video.referenceVideoURLs[videoIndex]
                        : nil
                    videoIndex += 1
                case "audio":
                    value = video.referenceAudioURLs.indices.contains(audioIndex)
                        ? video.referenceAudioURLs[audioIndex]
                        : nil
                    audioIndex += 1
                default:
                    value = nil
                }
            }
            guard let value else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The provider request dropped a planned input slot."
                )
            }
            actualOrder.append(value)
        }
        let plannedSource = proof.orderedBindings.contains {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.sourceVideo
            )
        }
        let plannedStart = proof.orderedBindings.contains {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.firstFrame
            ) || ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.predecessorLastFrame
            )
        }
        let plannedEnd = proof.orderedBindings.contains {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.lastFrame
            )
        }
        guard actualOrder == uploadedReferences,
              plannedSource == inputPolicy.requiresSourceVideo,
              (video.sourceVideoURL != nil) == plannedSource,
              (video.startFrameURL != nil) == plannedStart,
              (video.endFrameURL != nil) == plannedEnd,
              imageIndex == video.referenceImageURLs.count,
              videoIndex == video.referenceVideoURLs.count,
              audioIndex == video.referenceAudioURLs.count else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The provider request reordered or added inputs outside the ReferencePlan."
            )
        }
    }

    static func requiredMCPFieldNames(
        genInput: GenerationInput
    ) -> Set<String> {
        guard genInput.productionRouting != nil else {
            return []
        }
        var fields = Set<String>()
        if genInput.videoDuration != nil || genInput.duration > 0 {
            fields.insert("duration")
        }
        if !genInput.aspectRatio.isEmpty { fields.insert("aspectratio") }
        if genInput.resolution != nil { fields.insert("resolution") }
        if genInput.generateAudio != nil { fields.insert("generateaudio") }
        return fields
    }

    static func validateFalProviderEnvelope(
        genInput: GenerationInput,
        params: VideoGenerationParams,
        input: [String: Any],
        model: FalModel
    ) throws {
        guard let proof = genInput.productionRouting else { return }
        if let dialect = model.schemaDialect {
            guard params.prompt == genInput.prompt,
                  videoMatchesGenerationInput(params, genInput: genInput),
                  videoMatchesRequirement(params, requirement: proof.requirement),
                  proof.providerID == GenerationProvider.fal.rawValue,
                  dialect.endpointID == proof.endpointID else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The final fal request does not match the routed generation."
                )
            }
            if let violation = PipelineFalSchemaRouting.envelopeViolation(
                dialect,
                params: params,
                input: input,
                requirement: proof.requirement,
                sourceOperation: proof.offeringCapabilities.inputPolicy.sourceOperation
            ) {
                throw PipelineProductionRoutingError.publicationInvalid(violation)
            }
            return
        }
        guard input["prompt"] as? String == params.prompt,
              params.prompt == genInput.prompt,
              videoMatchesGenerationInput(params, genInput: genInput),
              videoMatchesRequirement(params, requirement: proof.requirement),
              model.videoSendsAspectRatio || params.aspectRatio.isEmpty,
              model.videoSendsResolution || params.resolution == nil,
              model.videoGeneratesAudio || !params.generateAudio,
              proof.providerID == GenerationProvider.fal.rawValue else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The final fal request does not match the routed generation."
            )
        }
        let expectedDuration: String
        switch params.duration {
        case .automatic:
            expectedDuration = "auto"
        case .seconds(let seconds):
            expectedDuration = model.videoDuration == .secondsSuffix
                ? "\(seconds)s"
                : String(seconds)
        }
        let expectedAspectRatio = model.videoSendsAspectRatio
            ? params.aspectRatio
            : nil
        let expectedResolution = model.videoSendsResolution
            ? params.resolution
            : nil
        let expectedAudio = model.videoGeneratesAudio
            ? params.generateAudio
            : nil
        func matchesString(_ key: String, expected: String?) -> Bool {
            guard let expected else { return input[key] == nil }
            return input[key] as? String == expected
        }
        func matchesBool(_ key: String, expected: Bool?) -> Bool {
            guard let expected else { return input[key] == nil }
            return input[key] as? Bool == expected
        }
        guard input["duration"] as? String == expectedDuration,
              matchesString("aspect_ratio", expected: expectedAspectRatio),
              matchesString("resolution", expected: expectedResolution),
              matchesBool("generate_audio", expected: expectedAudio) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The final fal request changed or omitted a routed output field."
            )
        }
        guard params.sourceVideoURL == nil else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The selected fal adapter cannot submit the planned source video."
            )
        }
        let expectedImageURL: String?
        if model.videoFirstLastFrames {
            expectedImageURL = params.startFrameURL ?? params.referenceImageURLs.first
        } else if model.videoImageRef {
            expectedImageURL = params.referenceImageURLs.first
        } else {
            expectedImageURL = nil
        }
        func matchesArray(_ key: String, expected: [String]) -> Bool {
            guard !expected.isEmpty else { return input[key] == nil }
            return input[key] as? [String] == expected
        }
        guard matchesString("image_url", expected: expectedImageURL),
              matchesString(
                  "end_image_url",
                  expected: model.videoFirstLastFrames ? params.endFrameURL : nil
              ),
              matchesArray(
                  "image_urls",
                  expected: model.videoReferenceArrays
                      ? params.referenceImageURLs
                      : []
              ),
              matchesArray(
                  "video_urls",
                  expected: model.videoReferenceArrays
                      ? params.referenceVideoURLs
                      : []
              ),
              matchesArray(
                  "audio_urls",
                  expected: model.videoReferenceArrays
                      ? params.referenceAudioURLs
                      : []
              ) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The final fal request dropped, substituted, or reordered a routed input."
            )
        }
    }

    private static func videoMatchesGenerationInput(
        _ params: VideoGenerationParams,
        genInput: GenerationInput
    ) -> Bool {
        params.duration == (genInput.videoDuration ?? .seconds(genInput.duration))
            && params.aspectRatio == genInput.aspectRatio
            && params.resolution == genInput.resolution
            && genInput.generateAudio.map { params.generateAudio == $0 } == true
    }

    private static func videoMatchesRequirement(
        _ params: VideoGenerationParams,
        requirement: ProductionRequirementV1
    ) -> Bool {
        if let requested = requirement.duration {
            switch params.duration {
            case .automatic:
                guard requested.allowsAutomatic else { return false }
            case .seconds(let seconds):
                let value = Double(seconds)
                guard requested.preferredSeconds.map({ $0 == value }) ?? true,
                      requested.minimumSeconds.map({ value >= $0 }) ?? true,
                      requested.maximumSeconds.map({ value <= $0 }) ?? true else {
                    return false
                }
            }
        }
        if let aspectRatio = requirement.aspectRatio,
           params.aspectRatio != aspectRatio {
            return false
        }
        if let resolution = requirement.resolution,
           params.resolution != resolution {
            return false
        }
        return !requirement.requiresOutputAudio || params.generateAudio
    }

    nonisolated static func validateHistoricalProof(
        _ proof: ProductionGenerationRoutingProofV1,
        dataRoot: URL
    ) throws {
        guard proof.schema == ProductionGenerationRoutingProofV1.schemaVersion else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The historical generation-routing proof has an unsupported schema."
            )
        }
        let route = proof.route
        let referencePlan = proof.referencePlan
        let materialization = try historicalMaterialization(proof, dataRoot: dataRoot)
        let graphPath = materialization?.graph.path ?? PipelineLayout.assetGraphFile
        let demandPath = materialization?.demands.path ?? PipelineLayout.referenceDemandSetFile(shotID: proof.shotID)
        let routeData = try ReferencePlanCanonicalCodecV2.encode(route)
        let planData = try ReferencePlanCanonicalCodecV2.encode(referencePlan)
        let requirementData = try ReferencePlanCanonicalCodecV2.encode(
            proof.requirement
        )
        let offeringCapabilitiesData = try ReferencePlanCanonicalCodecV2.encode(
            proof.offeringCapabilities
        )
        let bindingsData = try ReferencePlanCanonicalCodecV2.encode(
            referencePlan.bindings
        )
        let expectedOfferingID = [
            proof.providerID,
            proof.transportID,
            proof.endpointID,
            proof.modelParam ?? proof.modelID,
        ].joined(separator: "/")
        let historicalCandidate = ProductionRouteCandidateV1(
            capabilities: route.capabilitySnapshot.capabilities,
            providerActivated: true,
            liveAvailable: true,
            qualityScore: route.qualityScore,
            preferenceScore: route.preferenceScore,
            qualityTargetIDs: route.capabilitySnapshot.qualityTargetIDs,
            satisfiedProductionProfileRequirementIDs:
                route.capabilitySnapshot.satisfiedProductionProfileRequirementIDs,
            inputSlots: route.capabilitySnapshot.inputSlots,
            estimatedCost: route.estimatedCost,
            estimatedLatencySeconds: route.estimatedLatencySeconds
        )
        guard !proof.projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proof.shotID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proof.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proof.providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proof.transportID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !proof.endpointID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              route.schema == productionRouteV1Schema,
              referencePlan.schema == referencePlanV2Schema,
              proof.routeArtifactSHA256 == FileDigest.sha256(of: routeData),
              proof.referencePlanSHA256 == FileDigest.sha256(of: planData),
              proof.orderedBindingsSHA256 == FileDigest.sha256(of: bindingsData),
              proof.requirementSHA256 == FileDigest.sha256(of: requirementData),
              proof.offeringCapabilities.contractViolation == nil,
              validSHA256(proof.offeringCapabilitiesSHA256),
              proof.offeringCapabilitiesSHA256
                == FileDigest.sha256(of: offeringCapabilitiesData),
              route.projectID == proof.projectID,
              route.shotID == proof.shotID,
              route.offering.catalogModelID == proof.modelID,
              route.offering.providerID == proof.providerID,
              route.offering.endpointID == proof.endpointID,
              route.offering.offeringID == proof.offeringID,
              proof.offeringID == expectedOfferingID,
              route.requirementSHA256 == proof.requirementSHA256,
              route.capabilitiesSHA256 == proof.capabilitiesSHA256,
              route.routeSHA256 == proof.routeSHA256,
              referencePlan.projectID == proof.projectID,
              referencePlan.shotID == proof.shotID,
              referencePlan.route.offering == route.offering,
              referencePlan.route.requirementSHA256 == route.requirementSHA256,
              referencePlan.route.capabilitiesSHA256 == route.capabilitiesSHA256,
              referencePlan.route.routeSHA256 == route.routeSHA256,
              !referencePlan.demandSet.id.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              referencePlan.demandSet.role == ReferenceDemandSetV1.artifactRole,
              referencePlan.demandSet.path == demandPath,
              validSHA256(referencePlan.demandSet.sha256),
              referencePlan.bindings.count == proof.orderedBindings.count else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "Historical generation provenance is not internally consistent."
            )
        }
        let fingerprints = try ProductionRequirementResolverV1.fingerprints(
            requirement: proof.requirement,
            candidate: historicalCandidate
        )
        guard route.capabilitySnapshot
                == ProductionRouteCapabilitySnapshotV1(candidate: historicalCandidate),
              route.requirementSHA256 == fingerprints.requirementSHA256,
              route.capabilitiesSHA256 == fingerprints.capabilitiesSHA256,
              route.routeSHA256 == fingerprints.routeSHA256,
              referencePlan.budget == historicalBudget(
                  for: route.capabilitySnapshot.capabilities.effective,
                  modality: route.offering.modality
              ) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "Historical route fingerprints are not reproducible."
            )
        }
        switch (proof.historicalAssetGraph, proof.historicalDemandSet) {
        case (let graph?, let demandSet?):
            try AssetGraphValidatorV1.validate(demandSet, against: graph, assetGraphPath: graphPath)
            try AssetGraphValidatorV1.validateProjectFiles(
                graph,
                dataRoot: dataRoot
            )
            try ProductionRequirementResolverV1.validateBindings(
                proof.requirement,
                demandSet: demandSet
            )
            let demandData = try AssetGraphCanonicalCodecV1.encode(demandSet)
            guard graph.projectID == proof.projectID,
                  demandSet.projectID == proof.projectID,
                  demandSet.shotID == proof.shotID,
                  referencePlan.demandSet.id == demandSet.id,
                  referencePlan.demandSet.sha256
                    == FileDigest.sha256(of: demandData) else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "Historical production-input provenance is inconsistent."
                )
            }
            let rebuilt = try ReferencePlannerV2.plan(
                id: referencePlan.id,
                dataRoot: dataRoot,
                route: route,
                requirement: proof.requirement,
                demandSet: demandSet,
                graph: graph,
                candidate: historicalCandidate,
                assetGraphPath: graphPath,
                demandSetPath: demandPath
            )
            guard case .plan(let expectedPlan) = rebuilt,
                  expectedPlan == referencePlan else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "Historical ReferencePlan bytes are not reproducible."
                )
            }
        case (nil, nil):
            break
        default:
            throw PipelineProductionRoutingError.publicationInvalid(
                "Historical production-input provenance is incomplete."
            )
        }
        let inputSlots = route.capabilitySnapshot.inputSlots
        guard Set(inputSlots.map(\.id)).count == inputSlots.count else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "Historical input-slot provenance is ambiguous."
            )
        }
        let slotsByID = Dictionary(uniqueKeysWithValues: inputSlots.map { ($0.id, $0) })
        var accounted = Set<String>()
        var selectedBindings: [ReferenceBindingV2] = []
        var imageCount = 0
        var videoCount = 0
        var audioCount = 0
        var geometryCount = 0
        var totalCount = 0
        var videoSeconds = 0.0
        var audioSeconds = 0.0
        for (index, pair) in zip(
            referencePlan.bindings,
            proof.orderedBindings
        ).enumerated() {
            let (binding, submitted) = pair
            guard accounted.insert(binding.demandID).inserted,
                  !binding.demandID.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ).isEmpty,
                  !binding.assetID.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ).isEmpty,
                  binding.assetVersion > 0,
                  validSHA256(binding.sha256),
                  let inputSlot = ProductionInputSlotAliasV1.slot(binding.inputSlotID, in: slotsByID),
                  inputSlot.modality == binding.modality,
                  Set(inputSlot.modeIDs.map(
                      ProductionIdentifierNormalizerV1.canonical
                  )).contains(
                      ProductionIdentifierNormalizerV1.canonical(binding.modeID)
                  ),
                  binding.demandID == submitted.demandID,
                  binding.assetID == submitted.graphAssetID,
                  binding.assetVersion == submitted.graphAssetVersion,
                  !submitted.mediaAssetID.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ).isEmpty,
                  binding.path == submitted.path,
                  binding.sha256 == submitted.sha256,
                  binding.modality.rawValue == submitted.modalityID,
                  binding.semanticJobID == submitted.semanticJobID,
                  binding.inputSlotID == submitted.inputSlotID,
                  binding.modeID == submitted.modeID else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "Historical ReferencePlan binding \(index) is not internally consistent."
                )
            }
            if selectedBindings.contains(where: {
                $0.exclusionDemandIDs.contains(binding.demandID)
                    || binding.exclusionDemandIDs.contains($0.demandID)
            }) {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "Historical ReferencePlan bindings violate an exclusion."
                )
            }
            selectedBindings.append(binding)
            if inputSlot.countsTowardModalityBudget {
                switch binding.modality {
                case .image: imageCount += 1
                case .video: videoCount += 1
                case .audio: audioCount += 1
                case .geometry: geometryCount += 1
                }
            }
            if inputSlot.countsTowardTotalBudget {
                totalCount += 1
            }
            if inputSlot.countsTowardCombinedDuration {
                switch binding.modality {
                case .video:
                    if let duration = binding.durationSeconds {
                        guard duration.isFinite, duration >= 0 else {
                            throw PipelineProductionRoutingError.publicationInvalid(
                                "Historical video-reference duration is invalid."
                            )
                        }
                        videoSeconds += duration
                    } else if referencePlan.budget.combinedVideoSeconds != nil {
                        throw PipelineProductionRoutingError.publicationInvalid(
                            "Historical video-reference duration is missing."
                        )
                    }
                case .audio:
                    if let duration = binding.durationSeconds {
                        guard duration.isFinite, duration >= 0 else {
                            throw PipelineProductionRoutingError.publicationInvalid(
                                "Historical audio-reference duration is invalid."
                            )
                        }
                        audioSeconds += duration
                    } else if referencePlan.budget.combinedAudioSeconds != nil {
                        throw PipelineProductionRoutingError.publicationInvalid(
                            "Historical audio-reference duration is missing."
                        )
                    }
                case .image, .geometry:
                    break
                }
            }
            _ = try ProjectLocalFile.requireHash(
                binding.sha256,
                at: binding.path,
                dataRoot: dataRoot
            )
        }
        for drop in referencePlan.optionalDrops {
            guard accounted.insert(drop.demandID).inserted,
                  !drop.demandID.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ).isEmpty,
                  !drop.detail.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ).isEmpty else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "Historical ReferencePlan drop accounting is invalid."
                )
            }
        }
        let boundAssetIDs = Set(referencePlan.bindings.map(\.assetID))
        let hasFirstFrame = referencePlan.bindings.contains {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.firstFrame
            ) || ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.predecessorLastFrame
            )
        }
        let hasLastFrame = referencePlan.bindings.contains {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.lastFrame
            )
        }
        let sourceVideo = referencePlan.bindings.first {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.sourceVideo
            )
        }
        let sourceCount = referencePlan.bindings.filter {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.sourceVideo
            )
        }.count
        let startCount = referencePlan.bindings.filter {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.firstFrame
            ) || ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.predecessorLastFrame
            )
        }.count
        let endCount = referencePlan.bindings.filter {
            ProductionIdentifierNormalizerV1.matches(
                $0.semanticJobID,
                CoreReferenceSemanticJobIDV1.lastFrame
            )
        }.count
        let ordinaryBindings = referencePlan.bindings.filter {
            ![
                CoreReferenceSemanticJobIDV1.sourceVideo,
                CoreReferenceSemanticJobIDV1.firstFrame,
                CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                CoreReferenceSemanticJobIDV1.lastFrame,
            ].contains(ProductionIdentifierNormalizerV1.canonical($0.semanticJobID))
        }
        let sourceVideoMatches = proof.requirement.sourceVideoAssetID.map {
            sourceVideo?.assetID == $0
        } ?? (sourceVideo == nil)
        let videoDurationFits = referencePlan.budget.combinedVideoSeconds.map {
            videoSeconds <= $0
        } ?? true
        let audioDurationFits = referencePlan.budget.combinedAudioSeconds.map {
            audioSeconds <= $0
        } ?? true
        guard Set(proof.requirement.referenceDemandIDs).isSubset(of: accounted),
              Set(proof.requirement.identityLockAssetIDs).isSubset(of: boundAssetIDs),
              proof.requirement.requiresFirstFrame == hasFirstFrame,
              proof.requirement.requiresLastFrame == hasLastFrame,
              sourceVideoMatches,
              imageCount <= referencePlan.budget.imageCount,
              videoCount <= referencePlan.budget.videoCount,
              audioCount <= referencePlan.budget.audioCount,
              geometryCount <= referencePlan.budget.geometryCount,
              totalCount <= referencePlan.budget.totalCount,
              videoDurationFits,
              audioDurationFits,
              exactOfferingSupports(
                  referencePlan: referencePlan,
                  requirement: proof.requirement,
                  capabilities: proof.offeringCapabilities,
                  sourceCount: sourceCount,
                  startCount: startCount,
                  endCount: endCount,
                  imageCount: ordinaryBindings.filter {
                      $0.modality == .image
                  }.count,
                  videoCount: ordinaryBindings.filter {
                      $0.modality == .video
                  }.count,
                  audioCount: ordinaryBindings.filter {
                      $0.modality == .audio
                  }.count,
                  geometryCount: ordinaryBindings.filter {
                      $0.modality == .geometry
                  }.count
            ) else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "Historical ReferencePlan requirements, budgets, or exact offering "
                    + "capabilities are invalid."
            )
        }
    }

    nonisolated private static func historicalBudget(
        for profile: ResolvedCapabilityProfileV1,
        modality: CapabilityModalityV1
    ) -> ReferencePlanBudgetV2 {
        let integers = profile.fields.integers
        let decimals = profile.fields.decimals
        switch modality {
        case .video:
            return ReferencePlanBudgetV2(
                imageCount: integers[CapabilityFieldIDV1.referenceImages]?.value ?? 0,
                videoCount: integers[CapabilityFieldIDV1.referenceVideos]?.value ?? 0,
                audioCount: integers[CapabilityFieldIDV1.referenceAudios]?.value ?? 0,
                geometryCount: 0,
                totalCount: integers[CapabilityFieldIDV1.totalReferences]?.value ?? 0,
                combinedVideoSeconds: decimals[
                    CapabilityFieldIDV1.combinedVideoReferenceSeconds
                ]?.value,
                combinedAudioSeconds: decimals[
                    CapabilityFieldIDV1.combinedAudioReferenceSeconds
                ]?.value
            )
        case .image:
            let count = integers[CapabilityFieldIDV1.imageReferences]?.value ?? 0
            return ReferencePlanBudgetV2(
                imageCount: count,
                videoCount: 0,
                audioCount: 0,
                geometryCount: 0,
                totalCount: count
            )
        case .audio, .music:
            let count = profile.fields.booleans[
                CapabilityFieldIDV1.audioReference
            ]?.value == true ? 1 : 0
            return ReferencePlanBudgetV2(
                imageCount: 0,
                videoCount: 0,
                audioCount: count,
                geometryCount: 0,
                totalCount: count
            )
        }
    }

    nonisolated private static func validSHA256(_ value: String) -> Bool {
        value.count == 64
            && value.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            })
    }

    nonisolated private static func historicalMaterialization(_ proof: ProductionGenerationRoutingProofV1,
                                                             dataRoot: URL) throws -> PipelineProductionInputMaterializer.Receipt? {
        guard let reference = proof.productionMaterialization else { return nil }
        let parts = reference.path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "execution", parts[1] == "materialized", parts[2] == Substring(proof.shotID),
              validSHA256(String(parts[3])), parts[4] == "receipt.v1.json",
              reference.id == String(parts[3]), reference.role == "host.production-input-materialization" else {
            throw PipelineProductionRoutingError.publicationInvalid("The historical production materialization has an invalid path.")
        }
        let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot))
        let receipt = try JSONDecoder().decode(PipelineProductionInputMaterializer.Receipt.self, from: bytes)
        let directory = (reference.path as NSString).deletingLastPathComponent
        guard receipt.schema == "production-input-materialization/v1", receipt.shotID == proof.shotID,
              receipt.projectKey == ProjectIdentity.existingUUID(for: FrameInventory.projectHome(of: dataRoot)),
              receipt.requirement == proof.requirement, receipt.graph.path == directory + "/asset-graph.v1.json",
              receipt.demands.path == directory + "/demands.v1.json", receipt.route.path == directory + "/route.v1.json",
              receipt.referencePlan.path == directory + "/reference-plan.v1.json",
              receipt.route.sha256 == proof.routeArtifactSHA256, receipt.referencePlan.sha256 == proof.referencePlanSHA256,
              proof.historicalAssetGraph != nil, proof.historicalDemandSet != nil,
              receipt.graph == proof.historicalDemandSet?.assetGraph,
              receipt.demands.sha256 == proof.referencePlan.demandSet.sha256 else {
            throw PipelineProductionRoutingError.publicationInvalid("The historical production materialization differs from the actual submitted route and input plan.")
        }
        for input in [receipt.projection, receipt.promotion, receipt.plannedRoute, receipt.graph, receipt.demands,
            receipt.route, receipt.referencePlan] + receipt.inputs + receipt.sourceMedia {
            _ = try ProjectLocalFile.requireHash(input.sha256, at: input.path, dataRoot: dataRoot)
        }
        return receipt
    }

    private static func loadDependencies(
        shotID: String,
        dataRoot: URL
    ) throws -> (
        requirement: ProductionRequirementV1,
        demandSet: ReferenceDemandSetV1,
        assetGraph: AssetGraphV1
    ) {
        let (executionPlan, context) = try PipelineExecutionPlanWriter.load(
            dataRoot: dataRoot
        )
        try PipelineExecutionPlanWriter.requireCurrentShotlistBinding(
            dataRoot: dataRoot
        )
        guard let shot = executionPlan.shots.first(where: { $0.id == shotID }) else {
            throw PipelineProductionRoutingError.shotNotFound(shotID)
        }
        guard let requirement = shot.generationRequirement else {
            throw PipelineProductionRoutingError.generationRequirementMissing(shotID)
        }
        let (graph, demandSet, template) = try PipelineProductionInputsWriter.load(
            shotID: shotID,
            dataRoot: dataRoot
        )
        let shotIndex = executionPlan.shots.firstIndex(where: { $0.id == shotID })!
        try ProductionInputTemplateValidatorV1.validate(
            template,
            requirement: requirement,
            chainedFromPredecessor: template.coreInputs.predecessorLastFrameModeID != nil
                && shotIndex > 0
        )
        try ExecutionPlanValidator.validate(
            executionPlan,
            against: context,
            assetGraph: graph,
            demandSet: demandSet,
            forShotID: shotID
        )
        return (requirement, demandSet, graph)
    }

    private static func publish(
        route: ProductionRouteV1,
        referencePlan: ReferencePlanV2,
        dataRoot: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        try requirePackMutation(
            dataRoot: dataRoot,
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
        let routeData = try ReferencePlanCanonicalCodecV2.encode(route)
        let planData = try ReferencePlanCanonicalCodecV2.encode(referencePlan)
        let orderedBindingsData = try ReferencePlanCanonicalCodecV2.encode(
            referencePlan.bindings
        )
        let publicationData = try ReferencePlanCanonicalCodecV2.encode(
            Publication(
                routeData: routeData,
                referencePlanData: planData,
                orderedBindingsData: orderedBindingsData
            )
        )
        let directory = routingDirectory(shotID: route.shotID, dataRoot: dataRoot)
        try requireSafeDirectory(directory, dataRoot: dataRoot, allowMissing: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try requireSafeDirectory(directory, dataRoot: dataRoot, allowMissing: false)
        let routeURL = directory.appendingPathComponent("route.v1.json")
        let planURL = directory.appendingPathComponent("plan.v2.json")
        let publicationURL = directory.appendingPathComponent("publication.v1.json")
        let previousRoute = try existingBytes(at: routeURL)
        let previousPlan = try existingBytes(at: planURL)
        let previousPublication = try existingBytes(at: publicationURL)
        let staging = directory.appendingPathComponent(
            ".routing-\(UUID().uuidString)",
            isDirectory: true
        )
        var canonicalWritesStarted = false
        do {
            try FileManager.default.createDirectory(
                at: staging,
                withIntermediateDirectories: false
            )
            let stagedRoute = staging.appendingPathComponent("route.json")
            let stagedPlan = staging.appendingPathComponent("plan.json")
            let stagedPublication = staging.appendingPathComponent("publication.json")
            try routeData.write(to: stagedRoute, options: .atomic)
            try planData.write(to: stagedPlan, options: .atomic)
            try publicationData.write(to: stagedPublication, options: .atomic)
            try requirePackMutation(
                dataRoot: dataRoot,
                declaredPack: declaredPack,
                declaredBinding: declaredBinding,
                declaredProductionContract: declaredProductionContract
            )
            canonicalWritesStarted = true
            try Data(contentsOf: stagedRoute).write(to: routeURL, options: .atomic)
            try Data(contentsOf: stagedPlan).write(to: planURL, options: .atomic)
            try Data(contentsOf: stagedPublication).write(
                to: publicationURL,
                options: .atomic
            )
            guard try Data(contentsOf: routeURL) == routeData,
                  try Data(contentsOf: planURL) == planData,
                  try Data(contentsOf: publicationURL) == publicationData else {
                throw PipelineProductionRoutingError.publicationFailed(
                    "Persisted routing bytes differ from the canonical publication."
                )
            }
        } catch {
            if !canonicalWritesStarted {
                try? FileManager.default.removeItem(at: staging)
                if let routingError = error as? PipelineProductionRoutingError {
                    throw routingError
                }
                throw PipelineProductionRoutingError.publicationFailed(
                    error.localizedDescription
                )
            }
            do {
                try restore(previousRoute, at: routeURL)
                try restore(previousPlan, at: planURL)
                try restore(previousPublication, at: publicationURL)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw PipelineProductionRoutingError.publicationFailed(
                    "The previous routing publication could not be restored."
                )
            }
            try? FileManager.default.removeItem(at: staging)
            if let routingError = error as? PipelineProductionRoutingError {
                throw routingError
            }
            throw PipelineProductionRoutingError.publicationFailed(
                error.localizedDescription
            )
        }
        try? FileManager.default.removeItem(at: staging)
    }

    private static func requirePackMutation(
        dataRoot: URL,
        declaredPack: String?,
        declaredBinding: ProjectPackBinding?,
        declaredProductionContract: HostProductionContractBinding?
    ) throws {
        _ = try ProjectPackGate.requireMutation(
            projectURL: FrameInventory.projectHome(of: dataRoot),
            declaredPack: declaredPack,
            declaredBinding: declaredBinding,
            declaredProductionContract: declaredProductionContract
        )
    }

    private static func routingDirectory(shotID: String, dataRoot: URL) -> URL {
        PipelineLayout.url(
            PipelineLayout.referencePlanFile(shotID: shotID),
            in: dataRoot
        ).deletingLastPathComponent()
    }

    private static func makeSelection(
        modelID: String,
        target: ResolvedGenerationTarget,
        requirement: ProductionRequirementV1,
        route: ProductionRouteV1,
        referencePlan: ReferencePlanV2
    ) throws -> PipelineProductionRouteSelection {
        let routeData = try ReferencePlanCanonicalCodecV2.encode(route)
        let planData = try ReferencePlanCanonicalCodecV2.encode(referencePlan)
        let bindingsData = try ReferencePlanCanonicalCodecV2.encode(
            referencePlan.bindings
        )
        return PipelineProductionRouteSelection(
            modelID: modelID,
            target: target,
            requirement: requirement,
            route: route,
            routeArtifactSHA256: FileDigest.sha256(of: routeData),
            referencePlan: referencePlan,
            referencePlanSHA256: FileDigest.sha256(of: planData),
            orderedBindingsSHA256: FileDigest.sha256(of: bindingsData)
        )
    }

    static func providerAdapterSupports(
        referencePlan: ReferencePlanV2,
        route: ProductionRouteV1,
        target: ResolvedGenerationTarget,
        modelID: String,
        requirement: ProductionRequirementV1
    ) -> Bool {
        guard referencePlan.route.offering == route.offering,
              referencePlan.route.requirementSHA256 == route.requirementSHA256,
              referencePlan.route.capabilitiesSHA256 == route.capabilitiesSHA256,
              referencePlan.route.routeSHA256 == route.routeSHA256,
              target.modelId == modelID,
              route.offering.catalogModelID == modelID,
              target.provider.rawValue == route.offering.providerID,
              target.endpoint == route.offering.endpointID,
              inputPolicyMatchesRoute(target: target, route: route) else {
            return false
        }
        return providerAdapterSupports(inputs: referencePlan.bindings.map(AdapterInput.init),
            combinedVideoSeconds: referencePlan.budget.combinedVideoSeconds,
            combinedAudioSeconds: referencePlan.budget.combinedAudioSeconds,
            route: route, target: target, modelID: modelID, requirement: requirement)
    }

    private struct AdapterInput: Sendable {
        let modality: AssetPhysicalModalityV1
        let semanticJobID: String
        let inputSlotID: String
        let modeID: String
        let durationSeconds: Double?

        init(_ binding: ReferenceBindingV2) {
            modality = binding.modality; semanticJobID = binding.semanticJobID
            inputSlotID = binding.inputSlotID; modeID = binding.modeID; durationSeconds = binding.durationSeconds
        }

        init(_ demand: ReferenceDemandV1) {
            modality = demand.modality; semanticJobID = demand.semanticJobID
            inputSlotID = demand.inputSlotID; modeID = demand.modeID; durationSeconds = demand.durationSeconds
        }
    }

    nonisolated static func plannedProviderAdapterSupports(demands: [ReferenceDemandV1], route: ProductionRouteV1,
        target: ResolvedGenerationTarget, modelID: String, requirement: ProductionRequirementV1) -> Bool {
        guard target.modelId == modelID, route.offering.catalogModelID == modelID,
              target.provider.rawValue == route.offering.providerID, target.endpoint == route.offering.endpointID,
              inputPolicyMatchesRoute(target: target, route: route) else { return false }
        let declaredSlots = route.capabilitySnapshot.inputSlots
        guard Set(declaredSlots.map(\.id)).count == declaredSlots.count else { return false }
        let slots = Dictionary(uniqueKeysWithValues: declaredSlots.map { ($0.id, $0) })
        let inputs = demands.enumerated().sorted {
            let lhs = ProductionInputSlotAliasV1.slot($0.element.inputSlotID, in: slots)?.requestOrder ?? Int.max
            let rhs = ProductionInputSlotAliasV1.slot($1.element.inputSlotID, in: slots)?.requestOrder ?? Int.max
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map { AdapterInput($0.element) }
        func combined(_ modality: AssetPhysicalModalityV1) -> Double? {
            var total = 0.0
            for input in inputs where input.modality == modality {
                guard let slot = ProductionInputSlotAliasV1.slot(input.inputSlotID, in: slots) else { return nil }
                guard slot.countsTowardCombinedDuration else { continue }
                guard let duration = input.durationSeconds, duration.isFinite, duration > 0 else { return nil }
                total += duration
            }
            return total.isFinite ? total : nil
        }
        return providerAdapterSupports(inputs: inputs, combinedVideoSeconds: combined(.video), combinedAudioSeconds: combined(.audio),
            route: route, target: target, modelID: modelID, requirement: requirement)
    }

    nonisolated static func providerAdapterDeficit(referencePlan: ReferencePlanV2, route: ProductionRouteV1,
        target: ResolvedGenerationTarget, modelID: String, requirement: ProductionRequirementV1) -> String? {
        falSchemaDeficit(inputs: referencePlan.bindings.map(AdapterInput.init), route: route, target: target,
            modelID: modelID, requirement: requirement)
    }

    nonisolated static func plannedProviderAdapterDeficit(demands: [ReferenceDemandV1], route: ProductionRouteV1,
        target: ResolvedGenerationTarget, modelID: String, requirement: ProductionRequirementV1) -> String? {
        falSchemaDeficit(inputs: demands.map(AdapterInput.init), route: route, target: target,
            modelID: modelID, requirement: requirement)
    }

    nonisolated private static func falSchemaDeficit(inputs: [AdapterInput], route: ProductionRouteV1,
        target: ResolvedGenerationTarget, modelID: String, requirement: ProductionRequirementV1) -> String? {
        guard route.offering.modality == .video, target.provider == .fal, target.transport != .mcp,
              let inputPolicy = target.binding?.resolvedVideoCapabilities?.inputPolicy,
              let dialect = (FalModelRegistry.model(for: modelID)
                  ?? FalModelRegistry.model(for: target.endpoint))?.schemaDialect else {
            return nil
        }
        guard dialect.endpointID == target.endpoint else {
            return "\(dialect.endpointID) is not the routed endpoint \(target.endpoint)."
        }
        return PipelineFalSchemaRouting.routeDeficit(dialect, inputs: inputCounts(inputs),
            inputPolicy: inputPolicy, requirement: requirement)
    }

    nonisolated private static func inputCounts(_ inputs: [AdapterInput]) -> ProviderAdapterInputCounts {
        var counts = ProviderAdapterInputCounts()
        for input in inputs {
            switch ProductionIdentifierNormalizerV1.canonical(input.semanticJobID) {
            case CoreReferenceSemanticJobIDV1.sourceVideo:
                counts.source += 1
            case CoreReferenceSemanticJobIDV1.firstFrame, CoreReferenceSemanticJobIDV1.predecessorLastFrame:
                counts.start += 1
            case CoreReferenceSemanticJobIDV1.lastFrame:
                counts.end += 1
            default:
                switch input.modality {
                case .image: counts.image += 1
                case .video: counts.video += 1
                case .audio: counts.audio += 1
                case .geometry: counts.geometry += 1
                }
            }
        }
        return counts
    }

    nonisolated private static func providerAdapterSupports(inputs: [AdapterInput], combinedVideoSeconds: Double?,
        combinedAudioSeconds: Double?, route: ProductionRouteV1, target: ResolvedGenerationTarget,
        modelID: String, requirement: ProductionRequirementV1) -> Bool {
        guard let capabilities = target.binding?.resolvedVideoCapabilities else { return false }
        let inputPolicy = capabilities.inputPolicy
        guard route.offering.modality == .video else { return true }
        let counts = inputCounts(inputs)
        let sourceCount = counts.source
        let startCount = counts.start
        let endCount = counts.end
        let imageCount = counts.image
        let videoCount = counts.video
        let audioCount = counts.audio
        let geometryCount = counts.geometry
        guard exactOfferingSupports(
            combinedVideoSeconds: combinedVideoSeconds, combinedAudioSeconds: combinedAudioSeconds,
            requirement: requirement,
            capabilities: capabilities,
            sourceCount: sourceCount,
            startCount: startCount,
            endCount: endCount,
            imageCount: imageCount,
            videoCount: videoCount,
            audioCount: audioCount,
            geometryCount: geometryCount
        ) else {
            return false
        }
        if target.transport == .mcp {
            return mcpAdapterSupports(
                inputs: inputs,
                route: route,
                target: target,
                requirement: requirement,
                sourceCount: sourceCount,
                startCount: startCount,
                endCount: endCount,
                imageCount: imageCount,
                videoCount: videoCount,
                audioCount: audioCount,
                geometryCount: geometryCount
            )
        }
        switch target.provider {
        case .runway:
            guard let model = RunwayModelRegistry.model(for: target.endpoint) else {
                return false
            }
            guard requirement.resolution == nil,
                  !requirement.requiresOutputAudio || inputPolicy.sourceOperation == .extendForward else {
                return false
            }
            if inputPolicy.sourceOperation == .extendForward {
                guard model.apiModel == "seedance2_5" else { return false }
                return sourceCount == 1 && startCount == 0 && endCount == 0
                    && imageCount == 0 && videoCount == 0 && audioCount == 0 && geometryCount == 0
            }
            if inputPolicy.requiresSourceVideo {
                return sourceCount == 1
                    && startCount == 0
                    && endCount == 0
                    && imageCount == 0
                    && videoCount == 0
                    && audioCount == 0
                    && geometryCount == 0
            }
            return sourceCount == 0
                && endCount == 0
                && videoCount == 0
                && audioCount == 0
                && geometryCount == 0
                && startCount + imageCount == 1
        case .fal:
            guard let model = FalModelRegistry.model(for: modelID)
                    ?? FalModelRegistry.model(for: target.endpoint) else {
                return false
            }
            if let dialect = model.schemaDialect {
                return dialect.endpointID == target.endpoint
                    && PipelineFalSchemaRouting.routeDeficit(
                        dialect,
                        inputs: counts,
                        inputPolicy: inputPolicy,
                        requirement: requirement
                    ) == nil
            }
            guard !inputPolicy.requiresSourceVideo,
                  sourceCount == 0,
                  startCount <= 1,
                  endCount <= 1,
                  geometryCount == 0,
                  requirement.aspectRatio == nil
                    || model.videoSendsAspectRatio
                    || startCount == 1,
                  requirement.resolution == nil || model.videoSendsResolution,
                  !requirement.requiresOutputAudio || model.videoGeneratesAudio else {
                return false
            }
            if startCount > 0 || endCount > 0 {
                guard model.videoFirstLastFrames else { return false }
            }
            if videoCount > 0 || audioCount > 0 {
                guard model.videoReferenceArrays else { return false }
            }
            if imageCount > 0 {
                if model.videoReferenceArrays {
                    if model.videoImageRef || (model.videoFirstLastFrames && startCount == 0) {
                        return false
                    }
                } else if model.videoImageRef {
                    guard imageCount == 1, startCount == 0, endCount == 0 else {
                        return false
                    }
                } else if model.videoFirstLastFrames {
                    guard imageCount == 1, startCount == 0 else { return false }
                } else {
                    return false
                }
            }
            return true
        case .higgsfield, .openart, .ace:
            return false
        case .google, .marble, .elevenlabs:
            return false
        }
    }

    nonisolated private static func exactOfferingSupports(
        referencePlan: ReferencePlanV2,
        requirement: ProductionRequirementV1,
        capabilities: ResolvedVideoOfferingCapabilitiesV1,
        sourceCount: Int,
        startCount: Int,
        endCount: Int,
        imageCount: Int,
        videoCount: Int,
        audioCount: Int,
        geometryCount: Int
    ) -> Bool {
        exactOfferingSupports(combinedVideoSeconds: referencePlan.budget.combinedVideoSeconds,
            combinedAudioSeconds: referencePlan.budget.combinedAudioSeconds, requirement: requirement,
            capabilities: capabilities, sourceCount: sourceCount, startCount: startCount, endCount: endCount,
            imageCount: imageCount, videoCount: videoCount, audioCount: audioCount, geometryCount: geometryCount)
    }

    nonisolated private static func exactOfferingSupports(
        combinedVideoSeconds: Double?,
        combinedAudioSeconds: Double?,
        requirement: ProductionRequirementV1,
        capabilities: ResolvedVideoOfferingCapabilitiesV1,
        sourceCount: Int,
        startCount: Int,
        endCount: Int,
        imageCount: Int,
        videoCount: Int,
        audioCount: Int,
        geometryCount: Int
    ) -> Bool {
        let supportsAspectRatio = requirement.aspectRatio.map {
            capabilities.aspectRatios.isEmpty
                || capabilities.aspectRatios.contains($0)
        } ?? true
        let supportsResolution = requirement.resolution.map {
            capabilities.resolutions?.contains($0) ?? true
        } ?? true
        guard capabilities.contractViolation == nil,
              exactDurationSupports(
                  requirement.duration,
                  capabilities: capabilities.durationCapabilities
              ),
              supportsAspectRatio,
              supportsResolution,
              !requirement.requiresOutputAudio || capabilities.supportsNativeAudio,
              sourceCount <= 1,
              startCount <= 1,
              endCount <= 1,
              geometryCount == 0,
              sourceCount == (capabilities.inputPolicy.requiresSourceVideo ? 1 : 0),
              startCount == (requirement.requiresFirstFrame ? 1 : 0),
              endCount == (requirement.requiresLastFrame ? 1 : 0),
              (requirement.sourceVideoAssetID != nil) == (sourceCount == 1),
              startCount == 0 || capabilities.supportsFirstFrame,
              endCount == 0 || capabilities.supportsLastFrame else {
            return false
        }
        if capabilities.inputPolicy.requiresSourceVideo,
           startCount + endCount + videoCount + audioCount > 0 {
            return false
        }
        let ordinaryCount = imageCount + videoCount + audioCount
        if capabilities.framesAndReferencesExclusive,
           startCount + endCount > 0,
           ordinaryCount > 0 {
            return false
        }
        if capabilities.requiresReferenceImage,
           startCount + imageCount == 0 {
            return false
        }
        let imageLimit = capabilities.maxReferenceImages(
            hasVideoReference: videoCount > 0
        )
        let imageBudget = imageCount
            + (capabilities.inputPolicy.framesCountTowardImageReferenceLimit
                ? startCount + endCount : 0)
        guard imageBudget <= imageLimit,
              videoCount <= capabilities.maxReferenceVideos,
              audioCount <= capabilities.maxReferenceAudios else {
            return false
        }
        let totalBudget = ordinaryCount
            + (capabilities.inputPolicy.framesCountTowardTotalReferenceLimit
                ? startCount + endCount : 0)
        if let maximum = capabilities.maxTotalReferences,
           totalBudget > maximum {
            return false
        }
        if let maximum = capabilities.maxCombinedVideoReferenceSeconds {
            guard videoCount == 0
                    || combinedVideoSeconds.map({ $0 <= maximum }) == true
            else { return false }
        }
        if let maximum = capabilities.maxCombinedAudioReferenceSeconds {
            guard audioCount == 0
                    || combinedAudioSeconds.map({ $0 <= maximum }) == true
            else { return false }
        }
        return true
    }

    nonisolated private static func exactDurationSupports(
        _ requested: RequestedDurationV1?,
        capabilities: VideoDurationCapabilities
    ) -> Bool {
        guard let requested else { return true }
        if requested.allowsAutomatic, capabilities.supportsAuto { return true }
        if let preferred = requested.preferredSeconds {
            guard let seconds = Int(exactly: preferred) else { return false }
            return capabilities.accepts(.seconds(seconds))
        }
        let minimum = (requested.minimumSeconds ?? -Double.greatestFiniteMagnitude).rounded(.up)
        let maximum = (requested.maximumSeconds ?? Double.greatestFiniteMagnitude).rounded(.down)
        guard minimum <= maximum else { return false }
        if capabilities.discrete.contains(where: {
            Double($0) >= minimum && Double($0) <= maximum
        }) {
            return true
        }
        if let range = capabilities.range {
            return Swift.max(Double(range.min), minimum).rounded(.up)
                <= Swift.min(Double(range.max), maximum).rounded(.down)
        }
        return capabilities.discrete.isEmpty && capabilities.range == nil
    }

    nonisolated private static func mcpAdapterSupports(
        inputs: [AdapterInput],
        route: ProductionRouteV1,
        target: ResolvedGenerationTarget,
        requirement: ProductionRequirementV1,
        sourceCount: Int,
        startCount: Int,
        endCount: Int,
        imageCount: Int,
        videoCount: Int,
        audioCount: Int,
        geometryCount: Int
    ) -> Bool {
        guard let binding = target.binding,
              let capabilities = binding.resolvedVideoCapabilities,
              binding.transport == .mcp,
              binding.provider.rawValue == route.offering.providerID,
              binding.providerRef == route.offering.endpointID,
              !binding.providerRef.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              mcpOutputFieldsAreSchemaBacked(
                  requirement,
                  route: route,
                  endpointID: target.endpoint,
                  capabilities: capabilities
              ) else {
            return false
        }
        let inputPolicy = capabilities.inputPolicy
        let plannedMediaCount = sourceCount + startCount + endCount
            + imageCount + videoCount + audioCount + geometryCount
        guard binding.mcpMediaRoles != nil || plannedMediaCount == 0 else {
            return false
        }
        let declaredRoles = binding.mcpMediaRoles ?? []
        let roles = Set(declaredRoles.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        guard declaredRoles.allSatisfy({
                  $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
                      .lowercased()
              }),
              roles.count == declaredRoles.count,
              !roles.contains("") else {
            return false
        }
        let declaredSlots = route.capabilitySnapshot.inputSlots
        guard Set(declaredSlots.map(\.id)).count == declaredSlots.count else {
            return false
        }
        let slots = Dictionary(
            uniqueKeysWithValues: declaredSlots.map { ($0.id, $0) }
        )
        var requestOrder: [Int] = []
        for planned in inputs {
            guard let slot = ProductionInputSlotAliasV1.slot(planned.inputSlotID, in: slots),
                  slot.modality == planned.modality,
                  Set(slot.modeIDs.map(
                      ProductionIdentifierNormalizerV1.canonical
                  )).contains(
                      ProductionIdentifierNormalizerV1.canonical(planned.modeID)
                  ) else {
                return false
            }
            requestOrder.append(slot.requestOrder)
        }
        guard requestOrder == requestOrder.sorted() else { return false }
        let genericImage = roles.contains("image")
            || roles.contains("image_references")
        let startImage = roles.contains("start_image")
        let endImage = roles.contains("end_image")
        let genericVideo = roles.contains("video")
            || roles.contains("video_references")
        let genericAudio = roles.contains("audio")
            || roles.contains("audio_references")
        guard sourceCount <= 1,
              sourceCount == (inputPolicy.requiresSourceVideo ? 1 : 0),
              startCount <= 1,
              endCount <= 1,
              geometryCount == 0,
              sourceCount == 0 || genericVideo,
              startCount == 0 || startImage || genericImage,
              endCount == 0 || endImage || genericImage,
              imageCount == 0 || genericImage,
              videoCount == 0 || genericVideo,
              audioCount == 0 || genericAudio else {
            return false
        }
        if sourceCount > 0, videoCount > 0 { return false }
        if startCount > 0, imageCount > 0, !startImage { return false }
        if endCount > 0, imageCount > 0, !endImage { return false }
        if startCount > 0, endCount > 0,
           !startImage || !endImage {
            return false
        }
        return true
    }

    nonisolated private static func inputPolicyMatchesRoute(
        target: ResolvedGenerationTarget,
        route: ProductionRouteV1
    ) -> Bool {
        guard let capabilities = target.binding?.resolvedVideoCapabilities,
              capabilities.contractViolation == nil,
              target.binding?.productionInputPolicy == capabilities.inputPolicy else {
            return false
        }
        let policy = capabilities.inputPolicy
        let fields = route.capabilitySnapshot.capabilities.effective.fields.booleans
        func exact(_ fieldID: String, equals expected: Bool) -> Bool {
            guard let field = fields[fieldID] else { return false }
            return field.value == expected
                && field.origin.kind == .endpointOverlay
                && field.origin.endpointID == target.endpoint
        }
        return exact(
            CapabilityFieldIDV1.sourceVideoRequired,
            equals: policy.requiresSourceVideo
        ) && exact(
            CapabilityFieldIDV1.framesCountTowardImageReferenceLimit,
            equals: policy.framesCountTowardImageReferenceLimit
        ) && exact(
            CapabilityFieldIDV1.framesCountTowardTotalReferenceLimit,
            equals: policy.framesCountTowardTotalReferenceLimit
        )
    }

    nonisolated private static func mcpOutputFieldsAreSchemaBacked(
        _ requirement: ProductionRequirementV1,
        route: ProductionRouteV1,
        endpointID: String,
        capabilities: ResolvedVideoOfferingCapabilitiesV1
    ) -> Bool {
        let fields = route.capabilitySnapshot.capabilities.effective.fields
        func isEndpointEvidence(_ evidence: [CapabilityEvidenceV1]) -> Bool {
            evidence.contains { $0.kind == .providerSchema }
        }
        func isEndpointOrigin(_ origin: ResolvedCapabilityOriginV1) -> Bool {
            origin.kind == .endpointOverlay && origin.endpointID == endpointID
        }
        if let duration = requirement.duration {
            let executable = capabilities.durationCapabilities
            let executableAutomatic = duration.allowsAutomatic && executable.supportsAuto
            let snapshotAutomatic = duration.allowsAutomatic
                && fields.booleans[CapabilityFieldIDV1.durationAutomatic]?.value == true
            guard executableAutomatic == snapshotAutomatic else { return false }
            let executableDiscrete = !executable.discrete.isEmpty
                && exactDurationSupports(duration, capabilities: .init(discrete: executable.discrete))
            if !executableAutomatic {
                let snapshotDiscrete = fields.integerLists[CapabilityFieldIDV1.durationValues]?.value.isEmpty == false
                guard executableDiscrete == snapshotDiscrete else { return false }
            }
            if duration.allowsAutomatic,
               let automatic = fields.booleans[CapabilityFieldIDV1.durationAutomatic], automatic.value {
                guard isEndpointEvidence(automatic.evidence), isEndpointOrigin(automatic.origin) else { return false }
            } else if let values = fields.integerLists[CapabilityFieldIDV1.durationValues], !values.value.isEmpty {
                guard isEndpointEvidence(values.evidence), isEndpointOrigin(values.origin) else { return false }
            } else {
                guard executable.range != nil,
                      let minimum = fields.decimals[CapabilityFieldIDV1.durationMinimum],
                      let maximum = fields.decimals[CapabilityFieldIDV1.durationMaximum],
                      isEndpointEvidence(minimum.evidence), isEndpointOrigin(minimum.origin),
                      isEndpointEvidence(maximum.evidence), isEndpointOrigin(maximum.origin) else { return false }
            }
        }
        if requirement.aspectRatio != nil {
            guard let field = fields.strings[CapabilityFieldIDV1.aspectRatios],
                  isEndpointEvidence(field.evidence),
                  isEndpointOrigin(field.origin) else {
                return false
            }
        }
        if requirement.resolution != nil {
            guard let field = fields.strings[CapabilityFieldIDV1.resolutions],
                  isEndpointEvidence(field.evidence),
                  isEndpointOrigin(field.origin) else {
                return false
            }
        }
        if requirement.requiresOutputAudio {
            guard let field = fields.booleans[CapabilityFieldIDV1.nativeAudio],
                  field.value,
                  isEndpointEvidence(field.evidence),
                  isEndpointOrigin(field.origin) else {
                return false
            }
        }
        return true
    }

    private static func requireSafeDirectory(
        _ directory: URL,
        dataRoot: URL,
        allowMissing: Bool
    ) throws {
        let normalizedRoot = dataRoot.standardizedFileURL
        let normalizedDirectory = directory.standardizedFileURL
        guard normalizedDirectory.path.hasPrefix(normalizedRoot.path + "/") else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "The routing publication escaped the project data root."
            )
        }
        var current = normalizedRoot
        let suffix = normalizedDirectory.path.dropFirst(normalizedRoot.path.count)
        for component in suffix.split(separator: "/") {
            current.appendPathComponent(String(component))
            if (try? FileManager.default.destinationOfSymbolicLink(
                atPath: current.path
            )) != nil {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "A routing publication path is a symbolic link."
                )
            }
            guard FileManager.default.fileExists(atPath: current.path) else {
                if allowMissing { return }
                throw PipelineProductionRoutingError.publicationInvalid(
                    "The routing publication directory is missing."
                )
            }
            let values = try current.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else {
                throw PipelineProductionRoutingError.publicationInvalid(
                    "A routing publication path is not a directory."
                )
            }
        }
    }

    private static func existingBytes(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    private static func restore(_ data: Data?, at url: URL) throws {
        if let data {
            try data.write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
