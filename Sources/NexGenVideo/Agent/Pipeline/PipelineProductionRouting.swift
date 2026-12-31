import Foundation
import NexGenEngine

enum PipelineProductionRoutingError: LocalizedError, Equatable {
    case publicationInvalid(String)

    var errorDescription: String? {
        switch self { case .publicationInvalid(let detail): detail }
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
    nonisolated static func hasProduction(dataRoot: URL) throws -> Bool {
        let declaration = try ProjectPackGate.captureMutationDeclaration(projectURL: FrameInventory.projectHome(of: dataRoot))
        return try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: declaration.binding,
            expectedProductionContract: declaration.productionContract) != nil
    }

    static func requireCurrent(
        shotID: String,
        dataRoot: URL,
        activation: ProviderActivation = .current(),
        candidateProvider: ProductionRouteCandidateProvider = {
            ModelCatalog.shared.productionRouteCandidates(activation: $0)
        }
    ) throws -> PipelineProductionRouteSelection {
        let bundle = try PipelineProductionInputMaterializer.requireCurrent(shotID: shotID, dataRoot: dataRoot)
        let requirement = bundle.receipt.requirement
        let (record, target) = try liveRoute(bundle.route, candidates: candidateProvider(activation))
        guard try ProductionRequirementResolverV1.revalidate(bundle.route, requirement: requirement,
            demandSet: bundle.demands, assetGraph: bundle.graph, dataRoot: dataRoot, candidate: record.candidate,
            assetGraphPath: bundle.receipt.graph.path) else {
            throw PipelineProductionRoutingError.publicationInvalid("The reviewed production route is no longer executable with these exact inputs.")
        }
        guard providerAdapterSupports(referencePlan: bundle.plan, route: bundle.route, target: target,
            modelID: record.modelID, requirement: requirement) else {
            throw unsupportedRequest(modelID: record.modelID, [providerAdapterDeficit(referencePlan: bundle.plan, route: bundle.route,
                target: target, modelID: record.modelID, requirement: requirement)].compactMap { $0 })
        }
        let selection = try makeSelection(modelID: record.modelID, target: target, requirement: requirement,
            route: bundle.route, referencePlan: bundle.plan)
        guard selection.routeArtifactSHA256 == bundle.receipt.route.sha256,
              selection.referencePlanSHA256 == bundle.receipt.referencePlan.sha256 else {
            throw PipelineProductionRoutingError.publicationInvalid("The production route differs from its immutable materialization.")
        }
        return selection
    }

    /// The live offering behind a planned route, or the one cause that stops it and the next step.
    static func liveRoute(_ route: ProductionRouteV1, candidates: [CatalogProductionRouteCandidate]) throws
        -> (record: CatalogProductionRouteCandidate, target: ResolvedGenerationTarget) {
        let record = candidates.first { $0.candidate.capabilities.offering == route.offering }
        let (candidate, target) = try requireLive(modelID: route.offering.catalogModelID, providerID: route.offering.providerID,
            candidate: record?.candidate, target: record?.target)
        guard let record, ProductionRouteCapabilitySnapshotV1(candidate: candidate) == route.capabilitySnapshot else {
            throw ToolError("The capabilities of \(route.offering.catalogModelID) changed after it was chosen for this shot. Rewind to Shot List and confirm the model again.")
        }
        return (record, target)
    }

    /// A model a shot can use now: its provider is switched on and offers it.
    nonisolated static func requireLive(modelID: String, providerID: String, candidate: ProductionRouteCandidateV1?,
                                        target: ResolvedGenerationTarget?) throws
        -> (candidate: ProductionRouteCandidateV1, target: ResolvedGenerationTarget) {
        let provider = GenerationProvider(rawValue: providerID)?.displayName ?? providerID
        if let candidate, !candidate.providerActivated {
            throw ToolError("\(provider) is switched off, and this shot uses its model \(modelID). Ask the user to switch \(provider) on in Settings > Providers, or choose another model in Shot List.")
        }
        guard let candidate, candidate.liveAvailable, let target else {
            throw ToolError("\(modelID) is not available at \(provider) right now. Try again later, or choose another model in Shot List.")
        }
        return (candidate, target)
    }

    /// Names which references or settings of a shot its model does not take, and the next step.
    nonisolated static func unsupportedRequest(modelID: String, _ details: [String]) -> ToolError {
        let parts = details.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
        let detail = parts.isEmpty ? "." : ": " + parts.joined(separator: "; ") + "."
        return ToolError("\(modelID) does not take the references or settings of this shot\(detail) In Shot List, choose a model that takes them, or change them.")
    }

    nonisolated static func unsupportedRequest(modelID: String, _ noMatch: ProductionRouteNoMatchV1) -> ToolError {
        unsupportedRequest(modelID: modelID, noMatch.evaluations.flatMap(\.deficits).map(deficitDetail))
    }

    nonisolated static func deficitDetail(_ deficit: ProductionRouteDeficitV1) -> String {
        let available = deficit.availableValue.flatMap { $0.isEmpty ? nil : $0 } ?? "none stated"
        return "\(deficit.code.rawValue.replacingOccurrences(of: "_", with: " ")) (needs \(deficit.requiredValue), has \(available))"
    }

    static func validateSubmission(
        genInput: GenerationInput,
        binding: PromptBinding?,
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
        try PipelineProductionSubmissionAuthority.requireReviewed(input: genInput, binding: binding, proof: proof, editor: editor, dataRoot: dataRoot)
        try PipelineMusicvideoProductionWriterV2.requireSungMouths(
            projection: ProductionPlanningLineageV2.projection(dataRoot: dataRoot), shotID: proof.shotID, dataRoot: dataRoot)
        let catalog = editor.generationBatchCoordinator.modelCatalog
        let activation = editor.generationBatchCoordinator.providerActivation()
        try catalog.requireIndex(activation: activation)
        let selection = try requireCurrent(
            shotID: proof.shotID,
            dataRoot: dataRoot,
            activation: activation,
            candidateProvider: { catalog.productionRouteCandidates(activation: $0, in: editor) }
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
              // An endpoint without a ratio input takes the format of its start image.
              model.videoSendsAspectRatio || params.aspectRatio.isEmpty || params.startFrameURL != nil,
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
        let graphPath = materialization.graph.path
        let demandPath = materialization.demands.path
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
        guard let graph = proof.historicalAssetGraph, let demandSet = proof.historicalDemandSet else {
            throw PipelineProductionRoutingError.publicationInvalid(
                "Historical production-input provenance is incomplete."
            )
        }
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
                                                             dataRoot: URL) throws -> PipelineProductionInputMaterializer.Receipt {
        guard let reference = proof.productionMaterialization else {
            throw PipelineProductionRoutingError.publicationInvalid("The historical generation proof has no production materialization.")
        }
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
              ProjectIdentity.recognizesEvidence(of: receipt.projectKey, in: FrameInventory.projectHome(of: dataRoot)),
              receipt.requirement == proof.requirement, receipt.graph.path == directory + "/asset-graph.v1.json",
              receipt.demands.path == directory + "/demands.v1.json", receipt.route.path == directory + "/route.v1.json",
              receipt.referencePlan.path == directory + "/reference-plan.v1.json",
              receipt.route.sha256 == proof.routeArtifactSHA256, receipt.referencePlan.sha256 == proof.referencePlanSHA256,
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
        providerAdapterDeficit(referencePlan: referencePlan, route: route, target: target, modelID: modelID,
            requirement: requirement) == nil
    }

    /// Why the provider cannot take this request, in its own terms; nil when it can.
    nonisolated static func providerAdapterDeficit(referencePlan: ReferencePlanV2, route: ProductionRouteV1,
        target: ResolvedGenerationTarget, modelID: String, requirement: ProductionRequirementV1) -> String? {
        guard referencePlan.route.offering == route.offering,
              referencePlan.route.requirementSHA256 == route.requirementSHA256,
              referencePlan.route.capabilitiesSHA256 == route.capabilitiesSHA256,
              referencePlan.route.routeSHA256 == route.routeSHA256,
              targetMatchesRoute(target, route: route, modelID: modelID) else {
            return offeringChanged
        }
        return adapterDeficit(inputs: referencePlan.bindings.map(AdapterInput.init),
            combinedVideoSeconds: referencePlan.budget.combinedVideoSeconds,
            combinedAudioSeconds: referencePlan.budget.combinedAudioSeconds,
            route: route, target: target, modelID: modelID, requirement: requirement)
    }

    nonisolated private static var offeringChanged: String { "what the provider offers for this model changed after it was chosen" }

    nonisolated private static func targetMatchesRoute(_ target: ResolvedGenerationTarget, route: ProductionRouteV1, modelID: String) -> Bool {
        target.modelId == modelID && route.offering.catalogModelID == modelID
            && target.provider.rawValue == route.offering.providerID && target.endpoint == route.offering.endpointID
            && inputPolicyMatchesRoute(target: target, route: route)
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
        plannedProviderAdapterDeficit(demands: demands, route: route, target: target, modelID: modelID, requirement: requirement) == nil
    }

    nonisolated static func plannedProviderAdapterDeficit(demands: [ReferenceDemandV1], route: ProductionRouteV1,
        target: ResolvedGenerationTarget, modelID: String, requirement: ProductionRequirementV1) -> String? {
        guard targetMatchesRoute(target, route: route, modelID: modelID) else { return offeringChanged }
        let declaredSlots = route.capabilitySnapshot.inputSlots
        guard Set(declaredSlots.map(\.id)).count == declaredSlots.count else { return unclearInputs }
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
        return adapterDeficit(inputs: inputs, combinedVideoSeconds: combined(.video), combinedAudioSeconds: combined(.audio),
            route: route, target: target, modelID: modelID, requirement: requirement)
    }

    nonisolated private static var unclearInputs: String { "the provider's published inputs for this model are ambiguous" }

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

    nonisolated private static func adapterDeficit(inputs: [AdapterInput], combinedVideoSeconds: Double?,
        combinedAudioSeconds: Double?, route: ProductionRouteV1, target: ResolvedGenerationTarget,
        modelID: String, requirement: ProductionRequirementV1) -> String? {
        guard let capabilities = target.binding?.resolvedVideoCapabilities else { return "the provider states no video settings for this model" }
        guard route.offering.modality == .video else { return nil }
        let inputPolicy = capabilities.inputPolicy
        let counts = inputCounts(inputs)
        // fal's own schema names the exact field, so its reason comes first.
        if let reason = falSchemaDeficit(inputs: inputs, route: route, target: target, modelID: modelID, requirement: requirement) {
            return reason
        }
        if let reason = exactOfferingDeficit(combinedVideoSeconds: combinedVideoSeconds, combinedAudioSeconds: combinedAudioSeconds,
            requirement: requirement, capabilities: capabilities, counts: counts) {
            return reason
        }
        if target.transport == .mcp {
            return mcpAdapterDeficit(inputs: inputs, route: route, target: target, requirement: requirement, counts: counts)
        }
        let provider = target.provider.displayName
        switch target.provider {
        case .runway:
            guard let model = RunwayModelRegistry.model(for: target.endpoint) else { return "\(provider) does not offer this model" }
            if let resolution = requirement.resolution { return "\(provider) takes no resolution setting, and this shot asks for \(resolution)" }
            if requirement.requiresOutputAudio, inputPolicy.sourceOperation != .extendForward {
                return "\(provider) returns no sound with this model, and this shot asks for it"
            }
            let others = counts.start + counts.end + counts.image + counts.video + counts.audio + counts.geometry
            if inputPolicy.sourceOperation == .extendForward, !["seedance2_5", "seedance2_6"].contains(model.apiModel) {
                return "\(provider) cannot extend a video with this model"
            }
            if inputPolicy.sourceOperation == .extendForward || inputPolicy.requiresSourceVideo {
                return counts.source == 1 && others == 0 ? nil : "\(provider) takes exactly one source video and no other input with this model"
            }
            return counts.source == 0 && counts.start + counts.image == 1 && others == 1
                ? nil : "\(provider) takes exactly one image as start frame or reference and no other input with this model"
        case .fal:
            guard let model = FalModelRegistry.model(for: modelID) ?? FalModelRegistry.model(for: target.endpoint) else {
                return "\(provider) does not offer this model"
            }
            return model.schemaDialect == nil
                ? falRegistryDeficit(model, inputPolicy: inputPolicy, counts: counts, requirement: requirement) : nil
        case .higgsfield, .openart, .ace, .google, .marble, .elevenlabs:
            return "\(provider) makes no planned videos over this connection"
        }
    }

    /// Limits of a curated fal model, which has no schema of its own.
    nonisolated private static func falRegistryDeficit(_ model: FalModel, inputPolicy: ProviderProductionInputPolicyV1,
        counts: ProviderAdapterInputCounts, requirement: ProductionRequirementV1) -> String? {
        if inputPolicy.requiresSourceVideo || counts.source > 0 { return "fal.ai takes no source video with this model" }
        if counts.geometry > 0 { return "fal.ai takes no 3D geometry with this model" }
        if counts.start > 1 { return "fal.ai takes only one start frame with this model" }
        if counts.end > 1 { return "fal.ai takes only one end frame with this model" }
        if let aspect = requirement.aspectRatio, !model.videoSendsAspectRatio, counts.start != 1 {
            return "fal.ai takes no aspect ratio with this model, and this shot asks for \(aspect)"
        }
        if let resolution = requirement.resolution, !model.videoSendsResolution {
            return "fal.ai takes no resolution setting with this model, and this shot asks for \(resolution)"
        }
        if requirement.requiresOutputAudio, !model.videoGeneratesAudio {
            return "fal.ai returns no sound with this model, and this shot asks for it"
        }
        if counts.start > 0 || counts.end > 0, !model.videoFirstLastFrames { return "fal.ai takes no start or end frame with this model" }
        if counts.video > 0 || counts.audio > 0, !model.videoReferenceArrays { return "fal.ai takes no video or audio reference with this model" }
        guard counts.image > 0 else { return nil }
        if model.videoReferenceArrays {
            return model.videoImageRef || (model.videoFirstLastFrames && counts.start == 0)
                ? "fal.ai cannot tell image references from the start frame with this model" : nil
        }
        if model.videoImageRef {
            return counts.image == 1 && counts.start == 0 && counts.end == 0
                ? nil : "fal.ai takes only one image and no other frame with this model"
        }
        if model.videoFirstLastFrames {
            return counts.image == 1 && counts.start == 0 ? nil : "fal.ai takes only one start image with this model"
        }
        return "fal.ai takes no image reference with this model"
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
        exactOfferingDeficit(combinedVideoSeconds: referencePlan.budget.combinedVideoSeconds,
            combinedAudioSeconds: referencePlan.budget.combinedAudioSeconds, requirement: requirement, capabilities: capabilities,
            counts: .init(source: sourceCount, start: startCount, end: endCount, image: imageCount, video: videoCount,
                audio: audioCount, geometry: geometryCount)) == nil
    }

    nonisolated private static func exactOfferingDeficit(combinedVideoSeconds: Double?, combinedAudioSeconds: Double?,
        requirement: ProductionRequirementV1, capabilities: ResolvedVideoOfferingCapabilitiesV1,
        counts: ProviderAdapterInputCounts) -> String? {
        let policy = capabilities.inputPolicy
        guard capabilities.contractViolation == nil else { return "the provider's stated settings for this model contradict each other" }
        guard exactDurationSupports(requirement.duration, capabilities: capabilities.durationCapabilities) else {
            return "the model does not make videos of this shot's length"
        }
        if let aspect = requirement.aspectRatio, !capabilities.aspectRatios.isEmpty, !capabilities.aspectRatios.contains(aspect) {
            return "the model has no aspect ratio \(aspect), only \(capabilities.aspectRatios.joined(separator: ", "))"
        }
        if let resolution = requirement.resolution, let offered = capabilities.resolutions, !offered.contains(resolution) {
            return "the model has no resolution \(resolution)" + (offered.isEmpty ? "" : ", only \(offered.joined(separator: ", "))")
        }
        if requirement.requiresOutputAudio, !capabilities.supportsNativeAudio { return "the model returns no sound, and this shot asks for it" }
        guard counts.geometry == 0 else { return "the model takes no 3D geometry" }
        guard counts.source == (policy.requiresSourceVideo ? 1 : 0), (requirement.sourceVideoAssetID != nil) == (counts.source == 1) else {
            return policy.requiresSourceVideo ? "the model needs exactly one source video" : "the model takes no source video"
        }
        guard counts.start == (requirement.requiresFirstFrame ? 1 : 0) else { return "the planned start frame is missing or not the only one" }
        guard counts.end == (requirement.requiresLastFrame ? 1 : 0) else { return "the planned end frame is missing or not the only one" }
        if counts.start > 0, !capabilities.supportsFirstFrame { return "the model takes no start frame" }
        if counts.end > 0, !capabilities.supportsLastFrame { return "the model takes no end frame" }
        let frames = counts.start + counts.end, ordinary = counts.image + counts.video + counts.audio
        if policy.requiresSourceVideo, frames + counts.video + counts.audio > 0 {
            return "the model takes no frames, videos or audio beside its source video"
        }
        if capabilities.framesAndReferencesExclusive, frames > 0, ordinary > 0 {
            return "the model takes either start and end frames or references, not both"
        }
        if capabilities.requiresReferenceImage, counts.start + counts.image == 0 { return "the model needs an image" }
        let imageLimit = capabilities.maxReferenceImages(hasVideoReference: counts.video > 0)
        guard counts.image + (policy.framesCountTowardImageReferenceLimit ? frames : 0) <= imageLimit else {
            return "the model takes at most \(imageLimit) image references here"
        }
        guard counts.video <= capabilities.maxReferenceVideos else { return "the model takes at most \(capabilities.maxReferenceVideos) video references" }
        guard counts.audio <= capabilities.maxReferenceAudios else { return "the model takes at most \(capabilities.maxReferenceAudios) audio references" }
        if let maximum = capabilities.maxTotalReferences, ordinary + (policy.framesCountTowardTotalReferenceLimit ? frames : 0) > maximum {
            return "the model takes at most \(maximum) references in total"
        }
        if let maximum = capabilities.maxCombinedVideoReferenceSeconds, counts.video > 0, combinedVideoSeconds.map({ $0 <= maximum }) != true {
            return "the video references together may last at most \(maximum.formatted()) seconds"
        }
        if let maximum = capabilities.maxCombinedAudioReferenceSeconds, counts.audio > 0, combinedAudioSeconds.map({ $0 <= maximum }) != true {
            return "the audio references together may last at most \(maximum.formatted()) seconds"
        }
        return nil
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

    nonisolated private static func mcpAdapterDeficit(
        inputs: [AdapterInput],
        route: ProductionRouteV1,
        target: ResolvedGenerationTarget,
        requirement: ProductionRequirementV1,
        counts: ProviderAdapterInputCounts
    ) -> String? {
        let sourceCount = counts.source, startCount = counts.start, endCount = counts.end
        let imageCount = counts.image, videoCount = counts.video, audioCount = counts.audio, geometryCount = counts.geometry
        guard let binding = target.binding,
              let capabilities = binding.resolvedVideoCapabilities,
              binding.transport == .mcp,
              binding.provider.rawValue == route.offering.providerID,
              binding.providerRef == route.offering.endpointID,
              !binding.providerRef.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty else {
            return offeringChanged
        }
        if let reason = mcpOutputFieldDeficit(requirement, route: route, endpointID: target.endpoint, capabilities: capabilities) {
            return reason
        }
        let provider = target.provider.displayName
        let inputPolicy = capabilities.inputPolicy
        let plannedMediaCount = sourceCount + startCount + endCount
            + imageCount + videoCount + audioCount + geometryCount
        guard binding.mcpMediaRoles != nil || plannedMediaCount == 0 else {
            return "\(provider) states no reference inputs for this model"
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
            return unclearInputs
        }
        let declaredSlots = route.capabilitySnapshot.inputSlots
        guard Set(declaredSlots.map(\.id)).count == declaredSlots.count else {
            return unclearInputs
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
                return "\(provider) has no input for the planned \(planned.modality.rawValue) reference with this model"
            }
            requestOrder.append(slot.requestOrder)
        }
        guard requestOrder == requestOrder.sorted() else { return "the references are not in the order \(provider) expects" }
        let genericImage = roles.contains("image")
            || roles.contains("image_references")
        let startImage = roles.contains("start_image")
        let endImage = roles.contains("end_image")
        let genericVideo = roles.contains("video")
            || roles.contains("video_references")
        let genericAudio = roles.contains("audio")
            || roles.contains("audio_references")
        guard sourceCount == (inputPolicy.requiresSourceVideo ? 1 : 0), sourceCount == 0 || genericVideo else {
            return "\(provider) has no matching source-video input for this model"
        }
        guard startCount <= 1, startCount == 0 || startImage || genericImage else { return "\(provider) has no start-frame input for this model" }
        guard endCount <= 1, endCount == 0 || endImage || genericImage else { return "\(provider) has no end-frame input for this model" }
        guard geometryCount == 0 else { return "\(provider) takes no 3D geometry with this model" }
        guard imageCount == 0 || genericImage else { return "\(provider) has no image-reference input for this model" }
        guard videoCount == 0 || genericVideo else { return "\(provider) has no video-reference input for this model" }
        guard audioCount == 0 || genericAudio else { return "\(provider) has no audio-reference input for this model" }
        if sourceCount > 0, videoCount > 0 { return "\(provider) cannot tell the source video from the video references" }
        if startCount > 0, imageCount > 0, !startImage { return "\(provider) cannot tell the start frame from the image references" }
        if endCount > 0, imageCount > 0, !endImage { return "\(provider) cannot tell the end frame from the image references" }
        if startCount > 0, endCount > 0, !startImage || !endImage { return "\(provider) cannot tell the start frame from the end frame" }
        return nil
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

    nonisolated private static func mcpOutputFieldDeficit(
        _ requirement: ProductionRequirementV1,
        route: ProductionRouteV1,
        endpointID: String,
        capabilities: ResolvedVideoOfferingCapabilitiesV1
    ) -> String? {
        func unproven(_ setting: String) -> String { "the provider does not state which \(setting) this model takes" }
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
            guard executableAutomatic == snapshotAutomatic else { return unproven("durations") }
            let executableDiscrete = !executable.discrete.isEmpty
                && exactDurationSupports(duration, capabilities: .init(discrete: executable.discrete))
            if !executableAutomatic {
                let snapshotDiscrete = fields.integerLists[CapabilityFieldIDV1.durationValues]?.value.isEmpty == false
                guard executableDiscrete == snapshotDiscrete else { return unproven("durations") }
            }
            if duration.allowsAutomatic,
               let automatic = fields.booleans[CapabilityFieldIDV1.durationAutomatic], automatic.value {
                guard isEndpointEvidence(automatic.evidence), isEndpointOrigin(automatic.origin) else { return unproven("durations") }
            } else if let values = fields.integerLists[CapabilityFieldIDV1.durationValues], !values.value.isEmpty {
                guard isEndpointEvidence(values.evidence), isEndpointOrigin(values.origin) else { return unproven("durations") }
            } else {
                guard executable.range != nil,
                      let minimum = fields.decimals[CapabilityFieldIDV1.durationMinimum],
                      let maximum = fields.decimals[CapabilityFieldIDV1.durationMaximum],
                      isEndpointEvidence(minimum.evidence), isEndpointOrigin(minimum.origin),
                      isEndpointEvidence(maximum.evidence), isEndpointOrigin(maximum.origin) else { return unproven("durations") }
            }
        }
        if requirement.aspectRatio != nil {
            guard let field = fields.strings[CapabilityFieldIDV1.aspectRatios],
                  isEndpointEvidence(field.evidence),
                  isEndpointOrigin(field.origin) else {
                return unproven("aspect ratios")
            }
        }
        if requirement.resolution != nil {
            guard let field = fields.strings[CapabilityFieldIDV1.resolutions],
                  isEndpointEvidence(field.evidence),
                  isEndpointOrigin(field.origin) else {
                return unproven("resolutions")
            }
        }
        if requirement.requiresOutputAudio {
            guard let field = fields.booleans[CapabilityFieldIDV1.nativeAudio],
                  field.value,
                  isEndpointEvidence(field.evidence),
                  isEndpointOrigin(field.origin) else {
                return "the provider does not state that this model returns sound"
            }
        }
        return nil
    }

}
