import Foundation
import ImageIO
import NexGenEngine

@MainActor
final class AgentPreparedGeneration {
    let package: GenerationPackageV1
    let generation: GenerationController.PreparedGeneration?
    private let run: @MainActor () async throws -> ToolResult
    private var task: Task<ToolResult, Error>?

    init(package: GenerationPackageV1, generation: GenerationController.PreparedGeneration? = nil,
         run: @escaping @MainActor () async throws -> ToolResult) {
        self.package = package
        self.generation = generation
        self.run = run
    }

    func execute() async throws -> ToolResult {
        if let task { return try await task.value }
        let operation = run
        let task = Task { try await operation() }
        self.task = task
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

@MainActor
final class AgentGenerationAwaiter {
    enum Completion {
        case succeeded(MediaAsset?)
        case failed(String?)
    }

    private var completion: Completion?
    private var continuation: CheckedContinuation<Completion, Never>?
    private(set) var isResolved = false
    private var cancellationRequested = false
    private var cancellationDispatched = false
    private var cancelOperation: (@MainActor () -> Bool)?

    static func waitForSubmission(
        start: @escaping @MainActor (AgentGenerationAwaiter) async throws -> String,
        cancel: @escaping @MainActor (String) -> Bool
    ) async throws -> (placeholderId: String, completion: Completion) {
        let awaiter = AgentGenerationAwaiter()
        return try await withTaskCancellationHandler {
            let placeholderId = try await start(awaiter)
            awaiter.installCancellation { cancel(placeholderId) }
            if Task.isCancelled { awaiter.cancel() }
            let completion = await awaiter.value()
            if Task.isCancelled { awaiter.cancel() }
            return (placeholderId, awaiter.terminal(completion))
        } onCancel: {
            Task { @MainActor [weak awaiter] in awaiter?.cancel() }
        }
    }

    func resolve(_ completion: Completion) {
        guard !isResolved else { return }
        isResolved = true
        let completion = terminal(completion)
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: completion)
        } else {
            self.completion = completion
        }
    }

    func value() async -> Completion {
        if let completion { return completion }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func installCancellation(_ action: @escaping @MainActor () -> Bool) {
        guard !isResolved else { return }
        cancelOperation = action
        dispatchCancellationIfNeeded()
    }

    func cancel() {
        cancellationRequested = true
        guard !isResolved else { return }
        dispatchCancellationIfNeeded()
    }

    private func dispatchCancellationIfNeeded() {
        guard cancellationRequested,
              !cancellationDispatched,
              let cancelOperation else { return }
        cancellationDispatched = true
        self.cancelOperation = nil
        _ = cancelOperation()
    }

    private func terminal(_ completion: Completion) -> Completion {
        guard cancellationRequested else { return completion }
        switch completion {
        case .succeeded:
            return .failed("Generation cancelled.")
        case .failed:
            return completion
        }
    }
}

struct ProductionDesignReferenceSnapshot: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let path: String
        let sha256: String
    }

    let entries: [Entry]

    var paths: [String] { entries.map(\.path) }
}

@MainActor
final class ProductionDesignReferenceStaging {
    let directory: URL
    let references: [MediaAsset]

    init(directory: URL, references: [MediaAsset]) {
        self.directory = directory
        self.references = references
    }

    func cleanup() {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            try FileManager.default.removeItem(at: directory)
        } catch {
            Log.generation.error(
                "failed to clean Production Design reference staging: \(error.localizedDescription)"
            )
        }
    }
}

struct ProductionVideoGenerationInputs {
    let assets: VideoGenerationSubmission.InputAssets
    let routingProof: ProductionGenerationRoutingProofV1
    let offeringCapabilities: ResolvedVideoOfferingCapabilitiesV1
}

extension ToolExecutor {
    private func currentProductionRouting(
        editor: EditorViewModel,
        args: [String: Any]
    ) throws -> (selection: PipelineProductionRouteSelection, dataRoot: URL)? {
        let shotID = try args.requireString("shotId")
        guard shotID != "none" else { return nil }
        guard let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot) else {
            throw ToolError(
                "Shot-bound generation requires an open project with a pipeline data root."
            )
        }
        do {
            return (
                try PipelineProductionRouting.requireCurrent(
                    shotID: shotID,
                    dataRoot: dataRoot,
                    activation: providerActivation(),
                    candidateProvider: productionRouteCandidates
                ),
                dataRoot
            )
        } catch {
            throw ToolError(
                "The production route for shot '\(shotID)' is missing or stale. "
                    + "Call next_render_shot again before compiling or generating: \(error)."
            )
        }
    }

    func productionVideoInputs(
        selection: PipelineProductionRouteSelection,
        editor: EditorViewModel,
        dataRoot: URL
    ) async throws -> ProductionVideoGenerationInputs {
        guard let offeringCapabilities = selection.target.binding?
            .resolvedVideoCapabilities else {
            throw ToolError(
                "The selected provider endpoint has no versioned video capability contract."
            )
        }
        let inputPolicy = offeringCapabilities.inputPolicy
        let productionV2 = try PipelineProductionRouting.isProductionV2(dataRoot: dataRoot)
        let shotNumber: Int?
        if productionV2 {
            let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
            guard let index = projection.shots.firstIndex(where: { $0.id == selection.route.shotID }) else {
                throw ToolError("The reviewed shot is no longer present in the current production plan.")
            }
            shotNumber = index + 1
        } else { shotNumber = nil }
        var sourceVideo: MediaAsset?
        var startFrame: MediaAsset?
        var endFrame: MediaAsset?
        var imageReferences: [MediaAsset] = []
        var videoReferences: [MediaAsset] = []
        var audioReferences: [MediaAsset] = []
        var proofs: [ProductionGenerationRoutingBindingV1] = []

        for binding in selection.referencePlan.bindings {
            let expectedType: ClipType
            switch binding.modality {
            case .image: expectedType = .image
            case .video: expectedType = .video
            case .audio: expectedType = .audio
            case .geometry:
                throw ToolError(
                    "The selected provider submission does not implement geometry input slot "
                        + "'\(binding.inputSlotID)'."
                )
            }
            let plannedURL = try ProjectLocalFile.requireHash(
                binding.sha256,
                at: binding.path,
                dataRoot: dataRoot
            ).standardizedFileURL.resolvingSymlinksInPath()
            guard ClipType(fileExtension: plannedURL.pathExtension.lowercased()) == expectedType else {
                throw ToolError("Planned input '\(binding.demandID)' has the wrong media type.")
            }
            let asset: MediaAsset
            if let existing = editor.mediaAssets.first(where: {
                $0.url.standardizedFileURL.resolvingSymlinksInPath() == plannedURL
            }) {
                asset = existing
            } else {
                asset = MediaAsset(id: "pipeline-reference:\(binding.path)", url: plannedURL, type: expectedType,
                    name: plannedURL.deletingPathExtension().lastPathComponent, originalFilename: plannedURL.lastPathComponent)
                await asset.loadMetadata()
                if let number = shotNumber {
                    asset.name = "Shot \(number) · \(binding.semanticJobID)"
                }
            }
            let currentURL = try ProjectLocalFile.requireHash(binding.sha256, at: binding.path, dataRoot: dataRoot)
                .standardizedFileURL.resolvingSymlinksInPath()
            guard asset.url.standardizedFileURL.resolvingSymlinksInPath() == currentURL,
                  currentURL == plannedURL else {
                throw ToolError("Planned input '\(binding.demandID)' no longer matches its exact project path.")
            }
            guard asset.type == expectedType else {
                throw ToolError(
                    "Planned input '\(binding.demandID)' must be \(expectedType.rawValue) media."
                )
            }
            proofs.append(ProductionGenerationRoutingBindingV1(
                demandID: binding.demandID,
                graphAssetID: binding.assetID,
                graphAssetVersion: binding.assetVersion,
                mediaAssetID: asset.id,
                path: binding.path,
                sha256: binding.sha256,
                modalityID: binding.modality.rawValue,
                semanticJobID: binding.semanticJobID,
                inputSlotID: binding.inputSlotID,
                modeID: binding.modeID
            ))
            switch binding.semanticJobID {
            case CoreReferenceSemanticJobIDV1.sourceVideo:
                guard sourceVideo == nil else {
                    throw ToolError("The reference plan contains more than one source video.")
                }
                sourceVideo = asset
            case CoreReferenceSemanticJobIDV1.firstFrame,
                 CoreReferenceSemanticJobIDV1.predecessorLastFrame:
                guard startFrame == nil else {
                    throw ToolError("The reference plan contains more than one start frame.")
                }
                startFrame = asset
            case CoreReferenceSemanticJobIDV1.lastFrame:
                guard endFrame == nil else {
                    throw ToolError("The reference plan contains more than one end frame.")
                }
                endFrame = asset
            default:
                switch binding.modality {
                case .image: imageReferences.append(asset)
                case .video: videoReferences.append(asset)
                case .audio: audioReferences.append(asset)
                case .geometry: break
                }
            }
        }
        if endFrame != nil, startFrame == nil {
            throw ToolError("The reference plan has an end frame without a start frame.")
        }
        let frames = [startFrame, endFrame].compactMap { $0 }
        let assets = VideoGenerationSubmission.InputAssets(
            sourceVideo: sourceVideo,
            frames: frames,
            imageRefs: imageReferences,
            videoRefs: videoReferences,
            audioRefs: audioReferences
        )
        guard (sourceVideo != nil) == inputPolicy.requiresSourceVideo else {
            throw ToolError(
                "The provider source-video policy does not match the ReferencePlan."
            )
        }
        let submittedOrder = inputPolicy.requiresSourceVideo
            ? assets.editReferences.map(\.id)
            : assets.textToVideoReferences.map(\.id)
        guard submittedOrder == proofs.map(\.mediaAssetID) else {
            throw ToolError(
                "The provider submission cannot preserve the ReferencePlan's exact input order."
            )
        }
        let materialized: PipelineProductionInputMaterializer.Bundle?
        if productionV2 {
            materialized = try PipelineProductionInputMaterializer.requireCurrent(shotID: selection.route.shotID, dataRoot: dataRoot)
        } else { materialized = nil }
        let historicalAssetGraph: AssetGraphV1
        let historicalDemandSet: ReferenceDemandSetV1
        if let materialized {
            historicalAssetGraph = materialized.graph
            historicalDemandSet = materialized.demands
        } else {
            let loaded = try PipelineProductionInputsWriter.load(shotID: selection.route.shotID, dataRoot: dataRoot)
            historicalAssetGraph = loaded.0
            historicalDemandSet = loaded.1
        }
        let demandData = try AssetGraphCanonicalCodecV1.encode(
            historicalDemandSet
        )
        let assetsByID = Dictionary(
            uniqueKeysWithValues: historicalAssetGraph.assets.map { ($0.id, $0) }
        )
        let demandsByID = Dictionary(
            uniqueKeysWithValues: historicalDemandSet.demands.map { ($0.id, $0) }
        )
        guard historicalAssetGraph.projectID == selection.route.projectID,
              historicalDemandSet.projectID == selection.route.projectID,
              historicalDemandSet.shotID == selection.route.shotID,
              selection.referencePlan.demandSet.id == historicalDemandSet.id,
              selection.referencePlan.demandSet.sha256
                == FileDigest.sha256(of: demandData),
              selection.referencePlan.bindings.allSatisfy({ binding in
                  guard let demand = demandsByID[binding.demandID],
                        let asset = assetsByID[binding.assetID] else { return false }
                  return binding == ReferenceBindingV2(demand: demand, asset: asset)
              }) else {
            throw ToolError(
                "The production inputs changed after the ReferencePlan was selected."
            )
        }
        let offeringCapabilitiesData = try ReferencePlanCanonicalCodecV2.encode(
            offeringCapabilities
        )
        let proof = ProductionGenerationRoutingProofV1(
            projectID: selection.route.projectID,
            shotID: selection.route.shotID,
            modelID: selection.modelID,
            providerID: selection.target.provider.rawValue,
            transportID: selection.target.transport.rawValue,
            endpointID: selection.target.endpoint,
            modelParam: selection.target.binding?.modelParam,
            offeringID: selection.route.offering.offeringID,
            requirement: selection.requirement,
            route: selection.route,
            referencePlan: selection.referencePlan,
            routeArtifactSHA256: selection.routeArtifactSHA256,
            requirementSHA256: selection.route.requirementSHA256,
            capabilitiesSHA256: selection.route.capabilitiesSHA256,
            routeSHA256: selection.route.routeSHA256,
            referencePlanSHA256: selection.referencePlanSHA256,
            orderedBindingsSHA256: selection.orderedBindingsSHA256,
            orderedBindings: proofs,
            offeringCapabilities: offeringCapabilities,
            offeringCapabilitiesSHA256: FileDigest.sha256(
                of: offeringCapabilitiesData
            ),
            historicalAssetGraph: historicalAssetGraph,
            historicalDemandSet: historicalDemandSet,
            productionMaterialization: materialized?.reference
        )
        return ProductionVideoGenerationInputs(
            assets: assets,
            routingProof: proof,
            offeringCapabilities: offeringCapabilities
        )
    }

    private static func validateProductionArguments(
        _ args: [String: Any],
        against inputAssets: VideoGenerationSubmission.InputAssets
    ) throws {
        guard args.string("sourceVideoMediaRef") == inputAssets.sourceVideo?.id,
              args.string("startFrameMediaRef") == inputAssets.frames.first?.id,
              args.string("endFrameMediaRef") == inputAssets.frames.dropFirst().first?.id,
              args.stringArray("referenceImageMediaRefs") == inputAssets.imageRefs.map(\.id),
              args.stringArray("referenceVideoMediaRefs") == inputAssets.videoRefs.map(\.id),
              args.stringArray("referenceAudioMediaRefs") == inputAssets.audioRefs.map(\.id) else {
            throw ToolError(
                "The submitted generation inputs do not exactly match next_render_shot's "
                    + "ordered ReferencePlan. Use its media_ref values without adding, removing, "
                    + "substituting, or reordering them."
            )
        }
    }

    private static func validateProductionOutput(
        duration: VideoDuration,
        aspectRatio: String,
        resolution: String?,
        requirement: ProductionRequirementV1
    ) throws {
        if let requested = requirement.duration {
            switch duration {
            case .automatic:
                guard requested.allowsAutomatic else {
                    throw ToolError(
                        "The ProductionRequirement does not allow automatic duration."
                    )
                }
            case .seconds(let seconds):
                let value = Double(seconds)
                guard requested.preferredSeconds.map({ $0 == value }) ?? true,
                      requested.minimumSeconds.map({ value >= $0 }) ?? true,
                      requested.maximumSeconds.map({ value <= $0 }) ?? true else {
                    throw ToolError(
                        "The submitted duration does not match the ProductionRequirement."
                    )
                }
            }
        }
        if let expected = requirement.aspectRatio,
           expected.caseInsensitiveCompare(aspectRatio) != .orderedSame {
            throw ToolError(
                "The submitted aspect ratio '\(aspectRatio)' does not match the "
                    + "ProductionRequirement '\(expected)'."
            )
        }
        if let expected = requirement.resolution,
           expected.caseInsensitiveCompare(resolution ?? "") != .orderedSame {
            throw ToolError(
                "The submitted resolution '\(resolution ?? "none")' does not match the "
                    + "ProductionRequirement '\(expected)'."
            )
        }
    }

    private func productionSpendOptions(
        shotID: String,
        dataRoot: URL,
        durationSeconds: Int
    ) -> [SpendOption] {
        guard let selections = try? PipelineProductionRouting.resolveOptions(
            shotID: shotID,
            dataRoot: dataRoot,
            activation: providerActivation(),
            candidateProvider: productionRouteCandidates
        ) else { return [] }
        return selections.compactMap { selection in
            guard let offeringCapabilities = selection.target.binding?
                    .resolvedVideoCapabilities,
                  let model = VideoModelConfig.allModels.first(where: {
                $0.id == selection.modelID
            }) else { return nil }
            let requirementDuration: VideoDuration = selection.requirement.duration?
                .preferredSeconds.map { .seconds(Int($0)) }
                ?? .seconds(durationSeconds)
            guard offeringCapabilities.validate(
                duration: requirementDuration,
                aspectRatio: selection.requirement.aspectRatio ?? "",
                resolution: selection.requirement.resolution,
                generateAudio: selection.requirement.requiresOutputAudio,
                displayName: model.displayName
            ) == nil else { return nil }
            return SpendOption(
                modelId: model.id,
                modelName: model.displayName,
                target: selection.target,
                requiresCatalogAvailability: true
            )
        }
    }

    func generate(
        _ editor: EditorViewModel,
        _ args: [String: Any],
        type: ClipType,
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        let prompt = try args.requireString("prompt")
        switch type {
        case .video:
            let productionRouting = try currentProductionRouting(
                editor: editor,
                args: args
            )
            let requestedModelID = args.string("model").map {
                ModelCatalog.shared.internalId(forLogical: $0)
            }
            if let productionRouting,
               let requestedModelID,
               requestedModelID != productionRouting.selection.modelID {
                throw ToolError(
                    "Pipeline shot generation must start with next_render_shot's exact "
                        + "generation_model '\(productionRouting.selection.modelID)'."
                )
            }
            let routedModel = productionRouting == nil ? generationModel(
                requested: requestedModelID, task: videoRequestTask(compiled: args), editor: editor, origin: origin,
                available: VideoModelConfig.allModels.map(\.id), fallback: VideoModelConfig.allModels.first?.id
            ) : nil
            guard let modelId = productionRouting?.selection.modelID ?? routedModel?.id else {
                throw ToolError("Model catalog not loaded yet. Try again in a moment.")
            }
            guard let model = VideoModelConfig.allModels.first(where: { $0.id == modelId }) else {
                throw ToolError("Unknown model '\(modelId)'. Available: \(VideoModelConfig.allModels.map(\.id).joined(separator: ", "))")
            }
            let initialTarget = productionRouting?.selection.target
                ?? GenerationService.dispatchTarget(
                    modelId: model.id,
                    requiringSourceVideo: args.string("sourceVideoMediaRef") != nil
                )
            guard let offeringCapabilities = initialTarget.binding?
                    .resolvedVideoCapabilities else {
                throw ToolError(
                    "The selected provider endpoint has no versioned video capability contract."
                )
            }
            let inputPolicy = offeringCapabilities.inputPolicy
            if productionRouting == nil {
                try Self.requireVideoInputsAreSent(args, editsSource: inputPolicy.requiresSourceVideo, modelName: model.displayName)
            }
            try await enforceVideoShotSourceContract(
                editor: editor,
                args: args,
                requiresSourceVideo: inputPolicy.requiresSourceVideo
            )
            return inputPolicy.requiresSourceVideo
                ? try await generateVideoEdit(
                    editor, args, prompt: prompt, model: model,
                    offeringCapabilities: offeringCapabilities,
                    initialTarget: initialTarget,
                    productionRouting: productionRouting,
                    replacedModelChoice: routedModel?.replacedChoice,
                    origin: origin
                )
                : try await generateVideoText(
                    editor, args, prompt: prompt, model: model,
                    offeringCapabilities: offeringCapabilities,
                    initialTarget: initialTarget,
                    productionRouting: productionRouting,
                    replacedModelChoice: routedModel?.replacedChoice,
                    origin: origin
                )
        case .image:
            try enforceImageShotSourceContract(editor: editor, args: args)
            return try await generateImage(editor, args, prompt: prompt, origin: origin)
        case .audio:
            throw ToolError("internal: audio generation is dispatched via the async path")
        case .text:
            throw ToolError("Text generation is not wired through the generate tool.")
        case .lottie:
            throw ToolError("Lottie animations aren't generated through this tool.")
        case .subtitle:
            throw ToolError("Caption files are imported, not generated through this tool.")
        case .document:
            throw ToolError("Documents are source material you import, not something this tool generates.")
        }
    }

    private func enforceImageShotSourceContract(
        editor: EditorViewModel,
        args: [String: Any]
    ) throws {
        let shotId = try args.requireString("shotId")
        guard shotId != "none" else { return }
        if try PipelineProductionPromptCompiler.workflow(editor: editor)?.isProductionV2 == true {
            guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
                  !(try ProductionPlanningLineageV2.projection(dataRoot: root)).requiredFrameRoles(for: shotId).isEmpty else {
                throw ToolError("This production shot does not require generated Frames.")
            }
            guard (args.int("numImages") ?? 1) == 1, args.string("maskMediaRef") == nil else {
                throw ToolError("A production frame is one image without a mask. Generate it with numImages 1 and no maskMediaRef; "
                    + "for variants or a masked edit, compile a free image with shotId \"none\".")
            }
            return
        }
        guard let root = editor.workingRoot.flatMap({
            DataRootResolver.dataRoot(of: $0)
        }), let shotlist = (try? loadShotlist(dataRoot: root)) ?? nil,
              let shot = shotlist.shots.first(where: { $0.id == shotId }) else {
            throw ToolError(
                "Shot-bound generation requires the current project shotlist."
            )
        }
        try PromptCompiler.validateImageShotSourceContract(
            sourceMode: shot.sourceMode
        )
    }

    /// An input the chosen operation would leave out is refused before any spend.
    static func requireVideoInputsAreSent(_ args: [String: Any], editsSource: Bool, modelName: String) throws {
        let unsent = (editsSource ? ["startFrameMediaRef", "endFrameMediaRef"] : ["sourceVideoMediaRef"]).filter { args.string($0) != nil }
            + (editsSource ? ["referenceVideoMediaRefs", "referenceAudioMediaRefs"] : []).filter { !args.stringArray($0).isEmpty }
        guard unsent.isEmpty else {
            throw ToolError("\(modelName) \(editsSource ? "edits a source video" : "takes no source video") and would not send "
                + "\(unsent.joined(separator: ", ")). Leave it out, or choose a model that takes it from list_models.")
        }
        // A lone frame is always sent as the first one.
        guard args.string("endFrameMediaRef") == nil || args.string("startFrameMediaRef") != nil else {
            throw ToolError("A last frame needs a first frame. Pass startFrameMediaRef with endFrameMediaRef, or leave both out.")
        }
    }

    private func enforceVideoShotSourceContract(
        editor: EditorViewModel,
        args: [String: Any],
        requiresSourceVideo: Bool
    ) async throws {
        let shotId = try args.requireString("shotId")
        guard shotId != "none" else { return }
        if try PipelineProductionPromptCompiler.workflow(editor: editor)?.isProductionV2 == true {
            guard let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) else {
                throw ToolError("Open the production project before generating its shot.")
            }
            let selection = try PipelineProductionRouting.requireCurrent(shotID: shotId, dataRoot: root,
                activation: providerActivation(), candidateProvider: productionRouteCandidates)
            let actual = try await productionVideoInputs(selection: selection, editor: editor, dataRoot: root)
            guard (actual.assets.sourceVideo != nil) == requiresSourceVideo else {
                throw ToolError("The exact reviewed source-video operation does not match the selected provider adapter.")
            }
            try Self.validateProductionArguments(args, against: actual.assets)
            return
        }
        guard let root = editor.workingRoot.flatMap({
            DataRootResolver.dataRoot(of: $0)
        }), let shotlist = (try? loadShotlist(dataRoot: root)) ?? nil,
              let shot = shotlist.shots.first(where: { $0.id == shotId }) else {
            throw ToolError(
                "Shot-bound generation requires the current project shotlist."
            )
        }
        let submittedSourceId = args.string("sourceVideoMediaRef")
        let expectedSourceId: String?
        if shot.sourceMode == .aiEnhanced {
            guard let sourcePath = shot.sourcePath,
                  let source = await resolveRenderedAsset(
                      sourcePath,
                      editor: editor,
                      dataRoot: root
                  ) else {
                throw ToolError(
                    "Shot '\(shotId)' has no current project-local source_path."
                )
            }
            expectedSourceId = source.id
        } else {
            expectedSourceId = nil
        }
        try Self.validateVideoShotSourceContract(
            sourceMode: shot.sourceMode,
            modelRequiresSourceVideo: requiresSourceVideo,
            submittedSourceId: submittedSourceId,
            expectedSourceId: expectedSourceId
        )
    }

    nonisolated static func validateVideoShotSourceContract(
        sourceMode: SourceMode,
        modelRequiresSourceVideo: Bool,
        submittedSourceId: String?,
        expectedSourceId: String?
    ) throws {
        switch sourceMode {
        case .aiEnhanced:
            guard modelRequiresSourceVideo,
                  let expectedSourceId,
                  submittedSourceId == expectedSourceId else {
                throw ToolError(
                    "AI-enhanced generation must use the exact source_path media "
                        + "returned by next_render_shot with a source-video model."
                )
            }
        case .generated:
            guard !modelRequiresSourceVideo, submittedSourceId == nil else {
                throw ToolError(
                    "Generated shots cannot select source footage. Declare an "
                        + "AI-enhanced shot with source_path instead."
                )
            }
        case .imported:
            throw ToolError(
                "Imported shots use their existing footage and cannot run generate_video."
            )
        }
    }

    /// Turn a `GenerationController` result into the tool's `.ok`/error surface, reusing the same
    /// error copy the surfaces used before (the gate/compile messages come straight through).
    private func routeThroughController(
        _ request: GenerationRequest, editor: EditorViewModel,
        preflight: GenerationController.Preflight? = nil,
        success: @escaping (String) -> String
    ) async throws -> ToolResult {
        let generation = try await GenerationController.prepare(request, editor: editor, preflight: preflight).get()
        return try await routePreparedThroughController(generation, editor: editor, success: success)
    }

    private func prepareController(
        _ request: GenerationRequest, editor: EditorViewModel,
        preflight: GenerationController.Preflight? = nil,
        storyRequest: StoryImageRequestV1? = nil,
        success: @escaping (String) -> String
    ) async throws -> AgentPreparedGeneration {
        let generation = try await GenerationController.prepare(request, editor: editor, preflight: preflight, storyRequest: storyRequest).get()
        let package = try await GenerationController.prepareReviewPackage(generation, editor: editor, quoteLoader: generationQuoteLoader)
        return AgentPreparedGeneration(package: package, generation: generation) {
            try await self.routePreparedThroughController(generation, editor: editor, success: success)
        }
    }

    private func routePreparedThroughController(
        _ generation: GenerationController.PreparedGeneration, editor: EditorViewModel,
        success: @escaping (String) -> String
    ) async throws -> ToolResult {
        let request = generation.request
        let result = try await AgentGenerationAwaiter.waitForSubmission(
            start: { awaiter in
                let submission = await GenerationController.submitPrepared(
                    generation,
                    editor: editor,
                    onSuccess: { asset in awaiter.resolve(.succeeded(asset)) },
                    onFailure: { awaiter.resolve(.failed(nil)) }
                )
                switch submission {
                case .failure(let error):
                    throw ToolError(error.errorDescription ?? "Generation failed.")
                case .success(let outcome):
                    return outcome.placeholderId
                }
            }, cancel: { placeholderId in
                editor.generationService.cancelGeneration(placeholderId: placeholderId)
            }
        )
        switch result.completion {
        case .failed(let explicitMessage):
            let message = explicitMessage ?? editor.mediaAssets.first(where: {
                $0.id == result.placeholderId
            }).flatMap { asset -> String? in
                guard case .failed(let message) = asset.generationStatus else { return nil }
                return message
            } ?? "The provider did not return a usable result."
            throw ToolError(message)
        case .succeeded(let asset):
            let packageID = asset?.generationInput?.generationPackageID ?? generation.reviewedPackage?.id
            let packageNote = packageID.map { "\nGeneration package: \($0)" } ?? ""
            return try await Self.completedGenerationResult(
                text: success(result.placeholderId) + packageNote,
                asset: request.modality == .image ? asset : nil
            )
        }
    }

    private static func completedGenerationResult(
        text: String,
        asset: MediaAsset?
    ) async throws -> ToolResult {
        var content: [ToolResult.Block] = [.text(text)]
        if let asset {
            let url = asset.url
            let encodedResult = await Task.detached(priority: .utility) {
                ImageEncoder.encode(url: url)
            }.value
            guard let encoded = encodedResult else {
                throw ToolError(
                    "The image was generated and saved as '\(asset.name)', but NexGenVideo could not decode it for the agent transcript. Open it from Media before continuing."
                )
            }
            content.append(.image(
                base64: encoded.data.base64EncodedString(),
                mediaType: encoded.mime
            ))
        }
        return ToolResult(content: content, isError: false)
    }

    /// What this request sends beside its prompt. compile_prompt binds it and the generate tools compare it.
    /// A shot's image and video references keep their plan's proof.
    private func compileRequestInputs(
        _ args: [String: Any],
        editor: EditorViewModel,
        staged: ProductionDesignReferenceSnapshot? = nil
    ) async throws -> CompileRequestInputsV1? {
        typealias Reference = CompileRequestInputsV1.Reference
        var sources: [(role: String, asset: MediaAsset, id: String, range: Range<Int>?)] = []
        func add(_ ids: [String], _ role: String, _ label: String) throws {
            for id in ids {
                let value = try asset(id, editor: editor, label: label)
                sources.append((role, value, value.id, nil))
            }
        }
        func one(_ name: String) -> [String] { args.string(name).map { [$0] } ?? [] }
        if args.string("shotId") == "none" {
            if let id = args.string("sourceVideoMediaRef") {
                let source = try asset(id, editor: editor, label: "Source video")
                let trim = try trimmedSource(args, editor: editor, source: source)
                sources.append(("source_video", source, source.id,
                    trim.map { $0.trimStartFrame..<($0.trimStartFrame + max(0, $0.sourceFramesConsumed)) }))
            }
            try add(one("startFrameMediaRef"), "start_frame", "Start frame")
            try add(one("endFrameMediaRef"), "end_frame", "End frame")
            try add(args.stringArray("referenceImageMediaRefs"), "image_reference", "Image reference")
            try add(args.stringArray("referenceVideoMediaRefs"), "video_reference", "Video reference")
            try add(args.stringArray("referenceAudioMediaRefs"), "audio_reference", "Audio reference")
            if staged == nil {
                try add(args.stringArray("referenceMediaRefs"), "image_reference", "Reference image")
                for value in try projectImageReferences(args.stringArray("referenceProjectPaths"), editor: editor) {
                    sources.append(("image_reference", value, value.id, nil))
                }
            }
            try add(one("maskMediaRef"), "image_mask", "Edit mask")
        }
        try add(one("videoSourceMediaRef"), "source_video", "Video source")
        let files = sources.map { (role: $0.role, id: $0.id, url: $0.asset.url, range: $0.range) }
        var references = try await Task.detached(priority: .utility) {
            try files.map {
                Reference(role: $0.role, id: $0.id, sha256: try FileDigest.sha256(of: $0.url),
                    startFrame: $0.range?.lowerBound, endFrame: $0.range?.upperBound)
            }
        }.value
        if let staged, args.string("shotId") == "none" {
            references = staged.entries.map { Reference(role: "image_reference", id: "pipeline-reference:\($0.path)", sha256: $0.sha256) }
                + references
        }
        if args.string("videoSourceMediaRef") == nil,
           let start = args.int("videoSourceStartFrame"), let end = args.int("videoSourceEndFrame") {
            references.append(Reference(role: Reference.timelineRole, id: "timeline",
                sha256: FileDigest.sha256(of: try GenerationPackageV1.canonicalData(editor.timeline)), startFrame: start, endFrame: end))
        }
        if let obligation = try imageObligation(args, editor: editor)?.value {
            references.append(Reference(role: "obligation", id: obligation.id,
                sha256: FileDigest.sha256(of: try PlanningWriterIO.json(obligation))))
        }
        return CompileRequestInputsV1(lyrics: args.string("lyrics"), styleInstructions: args.string("styleInstructions"),
            references: references)
    }

    /// The agent's precompiled prompt (from compile_prompt) + token, or nil for the raw-prompt escape.
    private static func agentPrompt(
        _ args: [String: Any],
        prompt: String,
        modality: PromptComposer.Modality,
        modelId: String,
        inputs: CompileRequestInputsV1?,
        editor: EditorViewModel,
        modelCatalog: ModelCatalog = .shared
    ) async throws -> (
        precompiled: (text: String, token: String, binding: PromptBinding)?,
        raw: Bool
    ) {
        let shotId = try args.requireString("shotId")
        if args.bool("rawPrompt") == true {
            guard shotId == "none" else {
                throw ToolError(
                    "Raw prompts cannot render a pipeline shot. Compile the current shot first."
                )
            }
            // Refused before the spend card; the controller checks the same request again before pricing.
            try FinishedPromptGate.require(prompt, modality: modality, modelID: modelId, source: .agent(text: nil))
            return (nil, true)
        }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard shotId == "none" else {
                throw ToolError(
                    "A shot-bound generation requires a compiled prompt."
                )
            }
            guard inputs?.lyricsSHA256 == nil, inputs?.styleInstructionsSHA256 == nil else {
                throw ToolError("Lyrics and style instructions need a compiled prompt. Pass them with the intent to compile_prompt, "
                    + "then generate with its compiledPrompt and compileToken.")
            }
            return (nil, false)
        }
        let remembered = args.string("compileToken").flatMap { PromptCompiler.rememberedBinding(token: $0, text: prompt, modelId: modelId) }
        let currentBinding = try await PromptCompiler.currentBinding(
            editor: editor,
            shotId: shotId,
            modality: modality,
            modelId: modelId, modelCatalog: modelCatalog, frameRole: remembered?.frameRole
        )
        guard let token = args.string("compileToken"),
              let binding = PromptCompiler.rememberedBinding(
                  token: token,
                  text: prompt,
                  modelId: modelId
              ),
              currentBinding.matchesCurrentState(of: binding) else {
            throw ToolError(
                "The compiled prompt is stale or invalid. Compile the current shot again."
            )
        }
        guard binding.requestInputs == inputs else {
            throw ToolError("This request's lyrics, style instructions, references or obligation differ from the ones its prompt was compiled with. "
                + "Pass the same fields with the same values and order to compile_prompt, then use the new compileToken.")
        }
        return ((
            text: prompt,
            token: token,
            binding: binding
        ), false)
    }

    // MARK: - Cost-Guard (M7) — the user's final word on paid agent renders

    @MainActor
    func withSpendApproval(
        _ editor: EditorViewModel, currentModelId: String, currentModelName: String,
        actionLabel: String,
        selectionScope: SpendSelectionScope,
        pipelineTool: ToolName,
        origin: ToolCallOrigin,
        currentIsCompatible: Bool = true,
        noCompatibleModelReason: String? = nil,
        alternatives: @escaping @MainActor () -> [SpendModelCandidate],
        exactOptions: (@MainActor () -> [SpendOption])? = nil,
        recommendedTarget: ResolvedGenerationTarget? = nil,
        targetIsCompatible: @escaping @MainActor (ResolvedGenerationTarget) -> Bool = { _ in true },
        diagnosticProviderScope: @escaping @MainActor () -> [GenerationProvider] = { [] },
        modelRequirement: SpendModelRequirementInput? = nil,
        replacedModelChoice: SpendModelRequirement? = nil,
        isFreeVisual: Bool = false,
        modelTask: GenerationTask? = nil,
        storyboardSketch: Bool = false,
        isRepeat: Bool = false,
        expected: String? = nil,
        cancel: @escaping @MainActor (EditorViewModel) -> Void = { _ in },
        prepare: (@MainActor (EditorViewModel, SpendOption) async throws -> AgentPreparedGeneration)? = nil,
        execute: (@MainActor (EditorViewModel, SpendOption) async throws -> ToolResult)? = nil
    ) async throws -> ToolResult {
        let pipelineScope = try spendPipelineScope(tool: pipelineTool, editor: editor)
        let isFreeInProduction = isFreeVisual && ["frames", "render"].contains(pipelineScope?.phase)
        let requiresConfirmation = replacedModelChoice != nil || isFreeInProduction
        var prepared: [String: AgentPreparedGeneration] = [:]
        func prepareSelected(_ editor: EditorViewModel, _ option: SpendOption) async throws -> GenerationPackageV1 {
            guard let prepare else { throw ToolError("This operation has no generation-package preparer.") }
            prepared.removeAll()
            let value = try await prepare(editor, option)
            guard value.package.payload.target == option.target else { throw ToolError("The prepared package changed the selected provider or model.") }
            prepared = [option.id: value]
            return value.package
        }
        func executeSelected(_ editor: EditorViewModel, _ option: SpendOption) async throws -> ToolResult {
            if prepare != nil {
                guard let value = prepared[option.id], value.package == option.generationPackage else {
                    throw ToolError("Prepare and review the exact generation package before spending.")
                }
                return try await value.execute()
            }
            guard let execute else { throw ToolError("The generation operation is unavailable.") }
            return try await execute(editor, option)
        }
        func currentOptions() -> [SpendOption] {
            if let exactOptions {
                return exactOptions().filter { targetIsCompatible($0.target) }
            }
            let current = currentIsCompatible ? [SpendModelCandidate(
                modelId: currentModelId, modelName: currentModelName
            )] : []
            return SpendOptionBuilder.options(
                candidates: current + alternatives(),
                isModelAvailable: {
                    ModelRegistry.exists(id: $0) && ModelPreferences.shared.isEnabled($0)
                },
                runnableBindings: { modelID in
                    ProviderManifest.runnableBindingsByProvider(
                        forModelId: modelID,
                        matching: { binding in
                            targetIsCompatible(ResolvedGenerationTarget(
                                modelId: modelID,
                                provider: binding.provider,
                                endpoint: binding.providerRef,
                                binding: binding
                            ))
                        }
                    )
                }
            ).filter { targetIsCompatible($0.target) }
        }
        func requirementState(_ options: [SpendOption]) -> SpendModelRequirement? {
            guard let modelRequirement else {
                guard !options.contains(where: { $0.modelId == currentModelId }) else { return replacedModelChoice }
                return SpendModelRequirement(modelId: currentModelId, modelName: currentModelName,
                    source: "requested model", unavailableReason: noCompatibleModelReason
                        ?? "No active provider can run the requested model with these inputs. Choose a replacement explicitly.")
            }
            let runnable = modelRequirement.modelId.map { id in
                options.contains { $0.modelId == id }
            } ?? false
            return SpendModelRequirement(
                modelId: modelRequirement.modelId,
                modelName: modelRequirement.modelName,
                source: modelRequirement.source,
                unavailableReason: runnable ? nil : modelRequirement.unavailableReason()
            )
        }
        func recommendation(_ options: [SpendOption]) -> SpendOption? {
            let defaultTarget = recommendedTarget
                ?? GenerationService.dispatchTarget(modelId: currentModelId)
            if let modelRequirement {
                return SpendOptionBuilder.recommended(
                    from: options,
                    requiredModelId: modelRequirement.modelId,
                    defaultTarget: defaultTarget
                )
            }
            return SpendOptionBuilder.recommended(
                from: options,
                currentModelId: currentModelId,
                defaultTarget: defaultTarget
            )
        }
        let options = currentOptions()
        let requirement = requirementState(options)
        let recommended = recommendation(options)
        let approvalID = UUID().uuidString
        if let modelRequirement, let requirement {
            Log.generation.notice(
                "spend \(approvalID) model requirement: source=\(requirement.source) "
                    + "required=\(requirement.modelId ?? "none") "
                    + "unavailable=\(requirement.unavailableReason ?? "no") "
                    + "recommended=\(recommended?.id ?? "none (user must choose)") "
                    + "options=[\(options.map(\.id).joined(separator: ", "))] "
                    + modelRequirement.diagnostics()
            )
        }
        if recommended == nil, requirement == nil || options.isEmpty {
            if let requirement, let reason = requirement.unavailableReason {
                throw ToolError(
                    "\(requirement.modelName) (\(requirement.source)) cannot run this request: \(reason) "
                        + "No other connected model can run it either."
                )
            }
            throw ToolError(
                noCompatibleModelReason
                    ?? "No enabled model is available through an active provider for this request. Choose a runnable model from list_models."
            )
        }
        if let batch = GenerationBatchPreparation.current {
            guard let recommended else {
                throw ToolError(
                    "\(requirement?.modelName ?? currentModelName) (\(requirement?.source ?? "required model")) cannot run this request: "
                        + "\(requirement?.unavailableReason ?? "unavailable") Generate this image on its own, outside "
                        + "prepare_generation_batch, so the user can choose a one-time model change."
                )
            }
            guard let prepare else { throw ToolError("This operation cannot be included in a visual generation batch.") }
            let value = try await prepare(editor, recommended)
            guard value.package.payload.target == recommended.target,
                  let references = value.generation?.references else {
                throw ToolError("The batch item has no exact prepared inputs.")
            }
            try await GenerationPackageInputs.persist(package: value.package, snapshot: references, editor: editor)
            let recovery = GenerationBatchRecovery(
                options: options,
                pipelineScope: pipelineScope,
                requiresConfirmation: requiresConfirmation
            ) { editor, option in
                let replacement = try await prepare(editor, option)
                guard replacement.package.payload.target == option.target,
                      let references = replacement.generation?.references else {
                    throw ToolError("The changed route has no exact prepared inputs.")
                }
                try await GenerationPackageInputs.persist(
                    package: replacement.package,
                    snapshot: references,
                    editor: editor
                )
                return replacement.package
            }
            batch.entries.append((value.package, recovery))
            return .ok("Prepared generation package: \(value.package.id). No generation was submitted.")
        }
        // Only the reviewed live quote of the exact route can skip the card; unpriced routes always ask.
        let autoApproveLimit = CostGuard.autoApproveLimitCents(defaults: spendApprovalDefaults)
        // A repeat is prepared before the card, so the agent hears about a missing check and not the user.
        if let recommended, prepare != nil, isRepeat || (autoApproveLimit > 0 && !requiresConfirmation) {
            var selected = recommended
            do {
                selected.generationPackage = try await prepareSelected(editor, selected)
            } catch {
                if case GenerationRequestError.retake = error { cancel(editor); throw error }
                if error is CancellationError || Task.isCancelled {
                    cancel(editor)
                    throw error
                }
                // The card prepares again and shows why this check failed.
            }
            let underLimit = !requiresConfirmation && !CostGuard.needsApproval(
                estimate: selected.generationPackage?.payload.estimate,
                limitCents: autoApproveLimit
            )
            if underLimit, let package = selected.generationPackage,
               await !GenerationRetake.needUserDecision([package], editor: editor) {
                do {
                    return try await executeSelected(editor, selected)
                } catch {
                    cancel(editor)
                    throw error
                }
            }
        }
        var providerScope = Set(options.map(\.target.provider))
        providerScope.formUnion(diagnosticProviderScope())
        func makeApproval() -> SpendApproval {
            let latest = currentOptions()
            providerScope.formUnion(latest.map(\.target.provider))
            providerScope.formUnion(diagnosticProviderScope())
            let latestRecommended = recommendation(latest)
            let latestRequirement = requirementState(latest)
            let ordered = latestRecommended.map { option in
                [option] + latest.filter { $0.id != option.id }
            } ?? (latestRequirement == nil ? [] : latest)
            return SpendApproval(
                id: approvalID,
                recommendedOptionId: latestRecommended?.id ?? "",
                options: ordered,
                actionLabel: actionLabel,
                providerScope: GenerationProvider.allCases.filter {
                    providerScope.contains($0)
                },
                selectionScope: selectionScope,
                requiresGenerationPackage: prepare != nil,
                modelRequirement: latestRequirement,
                modelTask: modelTask,
                expected: expected,
                requiresConfirmation: requiresConfirmation
            )
        }
        // The card takes the job over: the approved run's result, not this suspension, settles its one-time choices.
        let oneTimeJob = OneTimeModelJob.current
        let suspended = try editor.agentService.requestSpendApproval(
            makeApproval(),
            origin: origin,
            editor: editor,
            pipelineScope: pipelineScope,
            storyboardSketch: storyboardSketch,
            refresh: makeApproval,
            cancel: { editor in
                if let oneTimeJob { editor.agentService.finishOneTimeModelJob(oneTimeJob.id, succeeded: false) }
                cancel(editor)
            },
            prepare: prepare == nil ? nil : prepareSelected,
            execute: { editor, option in
                try await Self.settlingOneTimeModelJob(oneTimeJob, editor) { try await executeSelected(editor, option) }
            }
        )
        oneTimeJob?.isHandedOff = true
        return suspended
    }

    @MainActor
    private func activeImageProviderScope() -> [GenerationProvider] {
        ModelCatalog.activeImageProviderScope(activation: providerActivation())
    }

    @MainActor
    private func cheaperVideoAlternatives(
        than modelId: String,
        currentCredits: Int?,
        duration: Int,
        resolution: String?,
        requiresSource: Bool,
        generateAudio: Bool,
        isCompatible: (VideoModelConfig) -> Bool
    ) -> [SpendModelCandidate] {
        guard let current = currentCredits else { return [] }
        return VideoModelConfig.allModels
            .filter {
                $0.id != modelId
                    && ModelPreferences.shared.isEnabled($0.id)
                    && GenerationProvider.canRun(modelId: $0.id)
                    && ProviderManifest.runnableBindingsByProvider(
                        forModelId: $0.id,
                        matching: { binding in
                            guard let capabilities = binding.resolvedVideoCapabilities else {
                                return false
                            }
                            return capabilities.inputPolicy.requiresSourceVideo == requiresSource
                                && (!generateAudio || capabilities.supportsNativeAudio)
                        }
                    ).isEmpty == false
                    && isCompatible($0)
            }
            .compactMap { m -> (candidate: SpendModelCandidate, credits: Int)? in
                guard let c = CostEstimator.videoCost(
                    model: m, durationSeconds: duration,
                    resolution: resolution ?? m.resolutions?.first,
                    generateAudio: generateAudio),
                    c < current else { return nil }
                return (
                    candidate: SpendModelCandidate(modelId: m.id, modelName: m.displayName),
                    credits: c
                )
            }
            .sorted { $0.credits < $1.credits }
            .prefix(3).map { $0.candidate }
    }

    @MainActor
    private func availableImageOfferings(
        preferredModelID: String,
        aspectRatio: String,
        resolution: String?,
        quality: String?,
        referenceCount: Int,
        numImages: Int = 1,
        background: String? = nil,
        outputFormat: String? = nil,
        outputCompression: Int? = nil,
        hasMask: Bool = false
    ) -> [CatalogImageOfferingCandidate] {
        imageOfferingEvaluation(
            preferredModelID: preferredModelID,
            aspectRatio: aspectRatio,
            resolution: resolution,
            quality: quality,
            referenceCount: referenceCount,
            numImages: numImages,
            background: background,
            outputFormat: outputFormat,
            outputCompression: outputCompression,
            hasMask: hasMask
        ).offerings
    }

    private func imageOfferingEvaluation(
        preferredModelID: String, aspectRatio: String, resolution: String?, quality: String?,
        referenceCount: Int, numImages: Int = 1, background: String? = nil, outputFormat: String? = nil,
        outputCompression: Int? = nil, hasMask: Bool = false
    ) -> CatalogImageOfferingEvaluation {
        modelCatalog.imageOfferingEvaluation(
            preferredModelID: preferredModelID, aspectRatio: aspectRatio, resolution: resolution, quality: quality,
            referenceCount: referenceCount, numImages: numImages, background: background, outputFormat: outputFormat,
            outputCompression: outputCompression, hasMask: hasMask, activation: providerActivation(), isEnabled: isModelEnabled)
    }

    private func availableImageSpendOptions(
        preferredModelID: String,
        aspectRatio: String,
        resolution: String?,
        quality: String?,
        referenceCount: Int,
        numImages: Int = 1,
        background: String? = nil,
        outputFormat: String? = nil,
        outputCompression: Int? = nil,
        hasMask: Bool = false
    ) -> [SpendOption] {
        availableImageOfferings(
            preferredModelID: preferredModelID,
            aspectRatio: aspectRatio,
            resolution: resolution,
            quality: quality,
            referenceCount: referenceCount,
            numImages: numImages,
            background: background,
            outputFormat: outputFormat,
            outputCompression: outputCompression,
            hasMask: hasMask
        ).map { candidate in
            SpendOption(
                modelId: candidate.model.id,
                modelName: candidate.model.displayName,
                target: candidate.target,
                requiresCatalogAvailability: true
            )
        }
    }

    private static func sameImageOffering(
        _ candidate: CatalogImageOfferingCandidate,
        as target: ResolvedGenerationTarget
    ) -> Bool {
        guard let candidateBinding = candidate.target.binding,
              let targetBinding = target.binding else { return false }
        return candidate.model.id == target.modelId
            && candidateBinding.provider == targetBinding.provider
            && candidateBinding.transport == targetBinding.transport
            && candidateBinding.kind == targetBinding.kind
            && candidateBinding.providerRef == targetBinding.providerRef
            && candidateBinding.modelParam == targetBinding.modelParam
            && candidateBinding.mcpMediaRoles == targetBinding.mcpMediaRoles
    }

    @MainActor
    private func promptForApprovedModel(
        _ precompiled: (text: String, token: String, binding: PromptBinding)?,
        originalModelId: String,
        approvedModelId: String,
        approvedTarget: ResolvedGenerationTarget? = nil,
        editor: EditorViewModel,
        referencePlan: FrameReferencePlanV1? = nil
    ) async throws -> (text: String, token: String, binding: PromptBinding)? {
        guard let precompiled else { return nil }
        let currentBinding = try await PromptCompiler.currentBinding(
            editor: editor,
            shotId: precompiled.binding.shotId,
            modality: PromptCompiler.modalityForModel(approvedModelId, modelCatalog: modelCatalog),
            modelId: approvedModelId, modelCatalog: modelCatalog,
            frameRole: precompiled.binding.frameRole
        )
        let preserveComposition = approvedTarget?.binding?
            .resolvedVideoCapabilities?.inputPolicy.preservesSourceComposition
        let compositionModeMatches = preserveComposition.map {
            PromptCompiler.rememberedCompositionModeMatches(
                token: precompiled.token,
                text: precompiled.text,
                modelId: approvedModelId,
                preserveComposition: $0
            )
        } ?? true
        guard approvedModelId != originalModelId
                || !currentBinding.matchesCurrentState(of: precompiled.binding)
                || !compositionModeMatches else {
            return precompiled
        }
        let compiled = try await PromptCompiler.recompile(
            token: precompiled.token,
            text: precompiled.text,
            for: approvedModelId,
            editor: editor,
            allowCurrentRoutingChange: true,
            preserveCompositionOverride: preserveComposition,
            modelCatalog: modelCatalog,
            referencePlan: referencePlan
        )
        return (compiled.text, compiled.token, compiled.binding)
    }

    /// The `voiceStability` argument (post-audio-legal ch. 18): a performance control the director owns, accepted
    /// only for a text-to-speech model ElevenLabs serves. Nil when the argument is absent.
    static func voiceStability(_ args: [String: Any], model: AudioModelConfig) throws -> Double? {
        guard args["voiceStability"] != nil else { return nil }
        guard let value = args.double("voiceStability") else {
            throw ToolError("voiceStability must be a finite number.")
        }
        guard model.category == .tts, (model.entry.offers ?? []).contains(where: { $0.provider == .elevenlabs }) else {
            throw ToolError("voiceStability applies only to ElevenLabs text-to-speech models. Leave it out for '\(model.id)'.")
        }
        return value
    }

    /// The `voiceCharacterId` argument (post-audio-legal ch. 18, knowledge 3.6.0): the Bible character whose voice
    /// profile (`bible/voice-profiles.v1.json`) carries the stability the director chose for that voice. A stated
    /// `voiceStability` is recorded as the character's profile; without one, the recorded stability applies, and the
    /// recorded voice when `voice` is omitted. Nil without the argument; projects on 3.1.1 keep no profiles and
    /// reject it.
    static func characterVoice(_ args: [String: Any], model: AudioModelConfig, dataRoot: URL?) throws -> CharacterVoiceChoiceV1? {
        guard let characterID = args.string("voiceCharacterId") else { return nil }
        guard let dataRoot, try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot) != .v3_1_1 else {
            throw ToolError("voiceCharacterId needs a production project on knowledge 3.6.0, where character voice profiles are kept.")
        }
        guard model.category == .tts, (model.entry.offers ?? []).contains(where: { $0.provider == .elevenlabs }) else {
            throw ToolError("voiceCharacterId applies only to ElevenLabs text-to-speech, where the character's voice profile keeps its stability. Leave it out for '\(model.id)'.")
        }
        guard let bible = try loadBible(dataRoot: dataRoot), bible.characters.contains(where: { $0.id == characterID }) else {
            throw ToolError("voiceCharacterId '\(characterID)' is not a Bible character.")
        }
        let stated = try voiceStability(args, model: model)
        let recorded = try CharacterVoiceProfileStoreV1.load(dataRoot: dataRoot).profile(for: characterID)
        let choice = CharacterVoiceProfileStoreV1.choose(characterID: characterID, voice: args.string("voice"),
                                                         stability: stated, recorded: recorded)
        if let profile = choice.record {
            try CharacterVoiceProfileStoreV1.record(profile, bible: bible, dataRoot: dataRoot)
        }
        return choice
    }

    /// The `duration` argument: whole seconds or "auto", else `fallback`.
    static func requestedVideoDuration(_ args: [String: Any], default fallback: VideoDuration) throws -> VideoDuration {
        if let raw = args["duration"] as? String {
            guard raw.lowercased() == "auto" else {
                throw ToolError("duration must be an integer number of seconds or 'auto'")
            }
            return .automatic
        }
        return args.int("duration").map(VideoDuration.seconds) ?? fallback
    }

    /// The length a source-video request renders: an edit keeps the source's length, an extension renders the
    /// requested length, else the endpoint's default.
    static func sourceVideoDuration(
        _ args: [String: Any],
        policy: ProviderProductionInputPolicyV1,
        durations: VideoDurationCapabilities,
        sourceSeconds: Double
    ) throws -> VideoDuration {
        guard !policy.preservesSourceComposition else { return .seconds(Int(sourceSeconds.rounded())) }
        return try requestedVideoDuration(args, default: durations.defaultValue)
    }

    private func generateVideoEdit(
        _ editor: EditorViewModel, _ args: [String: Any],
        prompt: String, model modelIn: VideoModelConfig,
        offeringCapabilities: ResolvedVideoOfferingCapabilitiesV1,
        initialTarget: ResolvedGenerationTarget,
        productionRouting: (
            selection: PipelineProductionRouteSelection,
            dataRoot: URL
        )?,
        replacedModelChoice: SpendModelRequirement?,
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        let model = modelIn
        guard args.string("draftTakeId") == nil else {
            throw ToolError("Draft→Final is never an edit or extension of the draft. Omit sourceVideoMediaRef and use a route that offers Draft→Final.")
        }
        guard let sourceRef = args.string("sourceVideoMediaRef") else {
            throw ToolError("Model '\(model.id)' requires 'sourceVideoMediaRef' pointing to a video asset.")
        }
        let sourceAsset = try asset(sourceRef, editor: editor, label: "Source video")
        let trimmed = try trimmedSource(args, editor: editor, source: sourceAsset)
        if productionRouting != nil, trimmed != nil {
            throw ToolError(
                "Pipeline source-video routing requires the exact source asset; a clip trim "
                    + "is not part of the ProductionRequirement."
            )
        }
        let (precompiled, raw) = try await Self.agentPrompt(
            args,
            prompt: prompt,
            modality: .video,
            modelId: model.id,
            inputs: try await compileRequestInputs(args, editor: editor),
            editor: editor
        )

        var imageRefs: [MediaAsset] = []
        for id in args.stringArray("referenceImageMediaRefs") {
            imageRefs.append(try asset(id, editor: editor, label: "Reference image"))
        }

        let submittedInputAssets = VideoGenerationSubmission.InputAssets(
            sourceVideo: sourceAsset,
            imageRefs: imageRefs
        )
        let routedInputs: ProductionVideoGenerationInputs?
        if let productionRouting {
            let resolvedInputs = try await productionVideoInputs(
                selection: productionRouting.selection,
                editor: editor,
                dataRoot: productionRouting.dataRoot
            )
            try Self.validateProductionArguments(
                args,
                against: resolvedInputs.assets
            )
            routedInputs = resolvedInputs
        } else {
            routedInputs = nil
        }
        let inputAssets = routedInputs?.assets ?? submittedInputAssets
        let initialCapabilities = routedInputs?.offeringCapabilities
            ?? offeringCapabilities
        let editDuration = try Self.sourceVideoDuration(
            args, policy: initialCapabilities.inputPolicy, durations: initialCapabilities.durationCapabilities,
            sourceSeconds: trimmed?.durationSeconds ?? sourceAsset.duration
        )
        let editSeconds = editDuration.seconds ?? initialCapabilities.durationCapabilities.maximumSeconds ?? 0
        let editAspectRatio = productionRouting?.selection.requirement.aspectRatio
            ?? args.string("aspectRatio") ?? ""
        let editResolution = productionRouting?.selection.requirement.resolution
            ?? args.string("resolution")
        if let productionRouting {
            try Self.validateProductionOutput(
                duration: editDuration,
                aspectRatio: editAspectRatio,
                resolution: editResolution,
                requirement: productionRouting.selection.requirement
            )
        }
        let requestedGenerateAudio = productionRouting?.selection.requirement
            .requiresOutputAudio ?? initialCapabilities.supportsNativeAudio
        if let error = initialCapabilities.validate(
            duration: editDuration,
            aspectRatio: editAspectRatio,
            resolution: editResolution,
            generateAudio: requestedGenerateAudio,
            displayName: model.displayName
        ) ?? inputAssets.validate(
            for: model,
            offeringCapabilities: initialCapabilities
        ) {
            throw ToolError(error)
        }
        let editCredits = CostEstimator.videoCost(
            model: model,
            durationSeconds: editSeconds,
            resolution: editResolution,
            generateAudio: requestedGenerateAudio
        )
        let originalModelId = model.id
        let exactOptions: (@MainActor () -> [SpendOption])?
        if let productionRouting {
            exactOptions = {
                self.productionSpendOptions(
                    shotID: productionRouting.selection.route.shotID,
                    dataRoot: productionRouting.dataRoot,
                    durationSeconds: editSeconds
                )
            }
        } else {
            exactOptions = nil
        }
        let retake = try await retakeRequest(args, type: .video, shotID: precompiled?.binding.shotId, editor: editor)
        return try await withSpendApproval(
            editor, currentModelId: model.id, currentModelName: model.displayName,
            actionLabel: "Generate edit",
            selectionScope: .video,
            pipelineTool: .generateVideo,
            origin: origin,
            alternatives: { self.cheaperVideoAlternatives(
                than: model.id,
                currentCredits: editCredits,
                duration: editSeconds,
                resolution: editResolution,
                requiresSource: true,
                generateAudio: requestedGenerateAudio,
                isCompatible: { _ in true }
            ) },
            exactOptions: exactOptions,
            recommendedTarget: initialTarget,
            targetIsCompatible: { target in
                guard let capabilities = target.binding?.resolvedVideoCapabilities,
                      capabilities.inputPolicy.requiresSourceVideo else { return false }
                guard let candidate = VideoModelConfig.allModels.first(where: {
                    $0.id == target.modelId
                }) else { return false }
                return inputAssets.validate(
                    for: candidate,
                    offeringCapabilities: capabilities
                ) == nil && capabilities.validate(
                    duration: editDuration,
                    aspectRatio: editAspectRatio,
                    resolution: editResolution,
                    generateAudio: requestedGenerateAudio,
                    displayName: candidate.displayName
                ) == nil
            },
            replacedModelChoice: replacedModelChoice,
            isFreeVisual: args.string("shotId") == "none",
            modelTask: productionRouting == nil ? GenerationTaskInference.video(
                startFrame: false, endFrame: false, references: false, sourceVideo: true,
                extendsSource: offeringCapabilities.inputPolicy.sourceOperation.map { $0 != .transform } ?? false
            ) : nil,
            isRepeat: retake.isRepeat,
            prepare: { editor, approved in
                let selectedRouting: PipelineProductionRouteSelection?
                let selectedInputs: ProductionVideoGenerationInputs?
                if let productionRouting {
                    let declaration = try self.mutationPackDeclaration(
                        editor,
                        dataRoot: productionRouting.dataRoot
                    )
                    let resolvedRouting = try PipelineProductionRouting.resolveAndWrite(
                        shotID: productionRouting.selection.route.shotID,
                        dataRoot: productionRouting.dataRoot,
                        target: approved.target,
                        activation: self.providerActivation(),
                        candidateProvider: self.productionRouteCandidates,
                        declaredPack: declaration.packName,
                        declaredBinding: declaration.binding,
                        declaredProductionContract: declaration.productionContract
                    )
                    selectedRouting = resolvedRouting
                    selectedInputs = try await self.productionVideoInputs(
                        selection: resolvedRouting,
                        editor: editor,
                        dataRoot: productionRouting.dataRoot
                    )
                } else {
                    selectedRouting = nil
                    selectedInputs = nil
                }
                guard let finalModel = VideoModelConfig.allModels.first(where: {
                    $0.id == approved.modelId
                }) else {
                    throw ToolError("The approved video model is no longer available.")
                }
                guard let finalCapabilities = approved.target.binding?
                        .resolvedVideoCapabilities,
                      finalCapabilities.inputPolicy.requiresSourceVideo,
                      selectedInputs.map({
                          $0.offeringCapabilities == finalCapabilities
                      }) ?? true else {
                    throw ToolError(
                        "The approved provider endpoint no longer matches the source-video request."
                    )
                }
                let finalInputAssets = selectedInputs?.assets ?? inputAssets
                guard let finalSourceAsset = finalInputAssets.sourceVideo else {
                    throw ToolError("The approved route no longer has its required source video.")
                }
                let approvedPrompt = try await self.promptForApprovedModel(
                    precompiled,
                    originalModelId: originalModelId,
                    approvedModelId: finalModel.id,
                    approvedTarget: approved.target,
                    editor: editor
                )
                let name = args.string("name")
                let folderId = finalSourceAsset.folderId
                let finalTrimmed = selectedRouting == nil ? trimmed : nil
                let finalDuration = try Self.sourceVideoDuration(
                    args, policy: finalCapabilities.inputPolicy, durations: finalCapabilities.durationCapabilities,
                    sourceSeconds: finalTrimmed?.durationSeconds ?? finalSourceAsset.duration
                )
                let finalSeconds = finalDuration.seconds ?? finalCapabilities.durationCapabilities.maximumSeconds ?? 0
                let placeholderDuration = finalCapabilities.inputPolicy.preservesSourceComposition
                    ? (finalTrimmed?.durationSeconds ?? (finalSourceAsset.duration > 0 ? finalSourceAsset.duration : 5))
                    : Double(finalSeconds)
                let finalAspectRatio = selectedRouting?.requirement.aspectRatio
                    ?? editAspectRatio
                let finalResolution = selectedRouting?.requirement.resolution
                    ?? editResolution
                if let selectedRouting {
                    try Self.validateProductionOutput(
                        duration: finalDuration,
                        aspectRatio: finalAspectRatio,
                        resolution: finalResolution,
                        requirement: selectedRouting.requirement
                    )
                }
                let request = GenerationRequest(
                    modality: .video, modelId: finalModel.id, intent: prompt,
                    aspectRatio: finalAspectRatio,
                    durationSeconds: Double(finalSeconds),
                    placement: .mediaLibrary(folderId: folderId), origin: .agentTool,
                    target: approved.target,
                    precompiled: approvedPrompt, rawPrompt: raw,
                    submission: .video(make: { compiled in
                        var genInput = GenerationInput(
                            prompt: compiled, model: finalModel.id,
                            duration: finalSeconds,
                            aspectRatio: finalAspectRatio,
                            resolution: finalResolution)
                        genInput.videoDuration = finalDuration
                        genInput.promptShotId = approvedPrompt?.binding.shotId
                        genInput.promptProjectKey = approvedPrompt?.binding.projectKey
                        genInput.promptShotFingerprint = approvedPrompt?.binding.shotFingerprint
                        genInput.productionRouting = selectedInputs?.routingProof
                        genInput.retake = retake.recorded(routeChosenByUser: approved.target != initialTarget)
                        return VideoGenerationSubmission.make(
                            genInput: genInput, model: finalModel,
                            offeringCapabilities: finalCapabilities,
                            inputAssets: finalInputAssets,
                            placeholderDuration: placeholderDuration,
                            trimmedSourceOverride: finalTrimmed,
                            name: name, folderId: folderId,
                            generateAudio: requestedGenerateAudio)
                    }))
                return try await self.prepareController(
                    request, editor: editor,
                    preflight: {
                        if let err = finalCapabilities.validate(
                            duration: finalDuration,
                            aspectRatio: finalAspectRatio,
                            resolution: finalResolution,
                            generateAudio: requestedGenerateAudio,
                            displayName: finalModel.displayName
                        ) { return err }
                        return finalInputAssets.validate(
                            for: finalModel,
                            offeringCapabilities: finalCapabilities
                        )
                    },
                    success: {
                        "Edit completed. Asset ID: \($0). Model: \(finalModel.displayName), source: \(finalSourceAsset.name)"
                    })
            }
        )
    }

    private func generateVideoText(
        _ editor: EditorViewModel, _ args: [String: Any],
        prompt: String, model modelIn: VideoModelConfig,
        offeringCapabilities: ResolvedVideoOfferingCapabilitiesV1,
        initialTarget: ResolvedGenerationTarget,
        productionRouting: (
            selection: PipelineProductionRouteSelection,
            dataRoot: URL
        )?,
        replacedModelChoice: SpendModelRequirement?,
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        guard !prompt.isEmpty else { throw ToolError("Empty prompt") }
        let draftTakeID = args.string("draftTakeId")
        guard draftTakeID == nil || productionRouting != nil else {
            throw ToolError("Draft→Final renders the approved draft of a planned shot on its production route.")
        }

        let model = modelIn
        let planned = productionRouting?.selection.requirement.duration?.preferredSeconds.flatMap { Int(exactly: $0) }
        let duration = try Self.requestedVideoDuration(
            args, default: planned.map(VideoDuration.seconds) ?? offeringCapabilities.durationCapabilities.defaultValue
        )
        let billedDuration = duration.seconds
            ?? offeringCapabilities.durationCapabilities.maximumSeconds ?? 0
        let aspectRatio = args.string("aspectRatio")
            ?? offeringCapabilities.aspectRatios.first ?? ""
        let resolution = args.string("resolution")
            ?? offeringCapabilities.resolutions?.first
        let (precompiled, raw) = try await Self.agentPrompt(
            args,
            prompt: prompt,
            modality: .video,
            modelId: model.id,
            inputs: try await compileRequestInputs(args, editor: editor),
            editor: editor
        )

        var frameSlots: [MediaAsset] = []
        if let startRef = args.string("startFrameMediaRef") {
            frameSlots.append(try asset(startRef, editor: editor, label: "Start frame"))
        }
        if let endRef = args.string("endFrameMediaRef") {
            frameSlots.append(try asset(endRef, editor: editor, label: "End frame"))
        }

        func refs(_ argName: String, label: String) throws -> [MediaAsset] {
            try args.stringArray(argName).map { id in
                try asset(id, editor: editor, label: label)
            }
        }
        let imageRefs = try refs("referenceImageMediaRefs", label: "Image reference")
        let videoRefs = try refs("referenceVideoMediaRefs", label: "Video reference")
        let audioRefs = try refs("referenceAudioMediaRefs", label: "Audio reference")
        let submittedInputAssets = VideoGenerationSubmission.InputAssets(
            frames: frameSlots,
            imageRefs: imageRefs,
            videoRefs: videoRefs,
            audioRefs: audioRefs
        )
        let routedInputs: ProductionVideoGenerationInputs?
        if let productionRouting {
            try Self.validateProductionOutput(
                duration: duration,
                aspectRatio: aspectRatio,
                resolution: resolution,
                requirement: productionRouting.selection.requirement
            )
            let resolvedInputs = try await productionVideoInputs(
                selection: productionRouting.selection,
                editor: editor,
                dataRoot: productionRouting.dataRoot
            )
            try Self.validateProductionArguments(
                args,
                against: resolvedInputs.assets
            )
            routedInputs = resolvedInputs
        } else {
            routedInputs = nil
        }
        let inputAssets = routedInputs?.assets ?? submittedInputAssets
        let initialCapabilities = routedInputs?.offeringCapabilities
            ?? offeringCapabilities
        let requestedGenerateAudio = productionRouting?.selection.requirement
            .requiresOutputAudio ?? initialCapabilities.supportsNativeAudio
        if let error = initialCapabilities.validate(
            duration: duration,
            aspectRatio: aspectRatio,
            resolution: resolution,
            generateAudio: requestedGenerateAudio,
            displayName: model.displayName
        ) ?? inputAssets.validate(
            for: model,
            offeringCapabilities: initialCapabilities
        ) {
            throw ToolError(error)
        }

        let credits = CostEstimator.videoCost(
            model: model,
            durationSeconds: billedDuration,
            resolution: resolution,
            generateAudio: requestedGenerateAudio
        )
        let originalModelId = model.id
        let exactOptions: (@MainActor () -> [SpendOption])?
        if let productionRouting {
            exactOptions = {
                self.productionSpendOptions(
                    shotID: productionRouting.selection.route.shotID,
                    dataRoot: productionRouting.dataRoot,
                    durationSeconds: billedDuration
                )
            }
        } else {
            exactOptions = nil
        }
        let retake = try await retakeRequest(args, type: .video, shotID: precompiled?.binding.shotId, editor: editor)
        return try await withSpendApproval(
            editor, currentModelId: model.id, currentModelName: model.displayName,
            actionLabel: "Generate video",
            selectionScope: .video,
            pipelineTool: .generateVideo,
            origin: origin,
            alternatives: { self.cheaperVideoAlternatives(
                than: model.id,
                currentCredits: credits,
                duration: billedDuration,
                resolution: resolution,
                requiresSource: false,
                generateAudio: requestedGenerateAudio,
                isCompatible: { _ in true }
            ) },
            exactOptions: exactOptions,
            recommendedTarget: initialTarget,
            targetIsCompatible: { target in
                guard let capabilities = target.binding?.resolvedVideoCapabilities,
                      !capabilities.inputPolicy.requiresSourceVideo else { return false }
                guard productionRouting == nil else { return true }
                guard let candidate = VideoModelConfig.allModels.first(where: {
                    $0.id == target.modelId
                }) else { return false }
                let candidateDuration = capabilities.durationCapabilities.accepts(duration)
                    ? duration
                    : capabilities.durationCapabilities.defaultValue
                let candidateAspect = capabilities.aspectRatios.contains(aspectRatio)
                    ? aspectRatio
                    : (capabilities.aspectRatios.first ?? aspectRatio)
                let candidateResolution = capabilities.resolutions.map { allowed in
                    resolution.flatMap { allowed.contains($0) ? $0 : nil }
                        ?? allowed.first
                } ?? resolution
                return inputAssets.validate(
                    for: candidate,
                    offeringCapabilities: capabilities
                ) == nil && capabilities.validate(
                    duration: candidateDuration,
                    aspectRatio: candidateAspect,
                    resolution: candidateResolution,
                    generateAudio: requestedGenerateAudio,
                    displayName: candidate.displayName
                ) == nil
            },
            replacedModelChoice: replacedModelChoice,
            isFreeVisual: args.string("shotId") == "none",
            modelTask: productionRouting == nil ? Self.videoRequestTask(args) : nil,
            isRepeat: retake.isRepeat,
            prepare: { editor, approved in
                let selectedRouting: PipelineProductionRouteSelection?
                let selectedInputs: ProductionVideoGenerationInputs?
                if let productionRouting {
                    let declaration = try self.mutationPackDeclaration(
                        editor,
                        dataRoot: productionRouting.dataRoot
                    )
                    let resolvedRouting = try PipelineProductionRouting.resolveAndWrite(
                        shotID: productionRouting.selection.route.shotID,
                        dataRoot: productionRouting.dataRoot,
                        target: approved.target,
                        activation: self.providerActivation(),
                        candidateProvider: self.productionRouteCandidates,
                        declaredPack: declaration.packName,
                        declaredBinding: declaration.binding,
                        declaredProductionContract: declaration.productionContract
                    )
                    selectedRouting = resolvedRouting
                    selectedInputs = try await self.productionVideoInputs(
                        selection: resolvedRouting,
                        editor: editor,
                        dataRoot: productionRouting.dataRoot
                    )
                } else {
                    selectedRouting = nil
                    selectedInputs = nil
                }
                guard let selectedModel = VideoModelConfig.allModels.first(where: {
                    $0.id == approved.modelId
                }) else {
                    throw ToolError("The approved video model is no longer available.")
                }
                guard let finalCapabilities = approved.target.binding?
                        .resolvedVideoCapabilities,
                      !finalCapabilities.inputPolicy.requiresSourceVideo,
                      selectedInputs.map({
                          $0.offeringCapabilities == finalCapabilities
                      }) ?? true else {
                    throw ToolError(
                        "The approved provider endpoint no longer matches the video input request."
                    )
                }
                var selectedDuration = duration
                var selectedBilledDuration = billedDuration
                var selectedAspectRatio = aspectRatio
                var selectedResolution = resolution
                if selectedRouting == nil {
                    if !finalCapabilities.durationCapabilities.accepts(selectedDuration) {
                        selectedDuration = finalCapabilities.durationCapabilities.defaultValue
                        selectedBilledDuration = selectedDuration.seconds
                            ?? finalCapabilities.durationCapabilities.maximumSeconds ?? 0
                    }
                    if !finalCapabilities.aspectRatios.contains(selectedAspectRatio) {
                        selectedAspectRatio = finalCapabilities.aspectRatios.first
                            ?? selectedAspectRatio
                    }
                    if let allowed = finalCapabilities.resolutions,
                       let selected = selectedResolution,
                       !allowed.contains(selected) {
                        selectedResolution = allowed.first
                    }
                }
                if let selectedRouting {
                    try Self.validateProductionOutput(
                        duration: selectedDuration,
                        aspectRatio: selectedAspectRatio,
                        resolution: selectedResolution,
                        requirement: selectedRouting.requirement
                    )
                }
                let finalInputAssets = selectedInputs?.assets ?? inputAssets
                let approvedPrompt = try await self.promptForApprovedModel(
                    precompiled,
                    originalModelId: originalModelId,
                    approvedModelId: selectedModel.id,
                    approvedTarget: approved.target,
                    editor: editor
                )
                let folderId = try self.resolveFolderId(
                    args,
                    editor: editor,
                    fallbackReferences: finalInputAssets.textToVideoReferences
                )
                let name = args.string("name")
                let finalModel = selectedModel
                let finalDuration = selectedDuration
                let finalBilledDuration = selectedBilledDuration
                let finalAspectRatio = selectedAspectRatio
                let finalResolution = selectedResolution
                let request = GenerationRequest(
                    modality: .video, modelId: finalModel.id, intent: prompt,
                    aspectRatio: finalAspectRatio,
                    durationSeconds: Double(finalBilledDuration),
                    placement: .mediaLibrary(folderId: folderId), origin: .agentTool,
                    target: approved.target,
                    precompiled: approvedPrompt, rawPrompt: raw,
                    submission: .video(make: { compiled in
                        var genInput = GenerationInput(
                            prompt: compiled, model: finalModel.id,
                            duration: finalBilledDuration,
                            aspectRatio: finalAspectRatio, resolution: finalResolution)
                        genInput.videoDuration = finalDuration
                        genInput.promptShotId = approvedPrompt?.binding.shotId
                        genInput.promptProjectKey = approvedPrompt?.binding.projectKey
                        genInput.promptShotFingerprint = approvedPrompt?.binding.shotFingerprint
                        genInput.productionRouting = selectedInputs?.routingProof
                        genInput.draftTakeID = draftTakeID
                        genInput.retake = retake.recorded(routeChosenByUser: approved.target != initialTarget)
                        return VideoGenerationSubmission.make(
                            genInput: genInput, model: finalModel,
                            offeringCapabilities: finalCapabilities,
                            inputAssets: finalInputAssets,
                            placeholderDuration: Double(max(1, finalBilledDuration)),
                            name: name, folderId: folderId,
                            generateAudio: requestedGenerateAudio)
                    }))
                let refSummary = finalInputAssets.totalRefCount > 0
                    ? ", refs: \(finalInputAssets.imageRefs.count)img/"
                        + "\(finalInputAssets.videoRefs.count)vid/"
                        + "\(finalInputAssets.audioRefs.count)aud"
                    : ""
                return try await self.prepareController(
                    request, editor: editor,
                    preflight: {
                        if let err = finalCapabilities.validate(
                            duration: finalDuration,
                            aspectRatio: finalAspectRatio,
                            resolution: finalResolution,
                            generateAudio: requestedGenerateAudio,
                            displayName: finalModel.displayName
                        ) { return err }
                        return finalInputAssets.validate(
                            for: finalModel,
                            offeringCapabilities: finalCapabilities
                        )
                    },
                    success: {
                        "Generation completed. Asset ID: \($0). Model: \(finalModel.displayName), duration: \(finalDuration.displayLabel), aspect: \(finalAspectRatio)\(refSummary)"
                    })
            }
        )
    }

    private func generateImage(
        _ editor: EditorViewModel, _ args: [String: Any], prompt: String,
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        guard !prompt.isEmpty else { throw ToolError("Empty prompt") }
        let storyRequest: StoryImageRequestV1?
        if GenerationBatchPreparation.current == nil {
            switch try checkStoryRequests([args], editor: editor, origin: origin) {
            case .ready(let records): storyRequest = records.first ?? nil
            case .asked(let result): return result
            }
        } else { storyRequest = nil }
        let productionDesign = try productionDesignImageBinding(tool: .generateImage, editor: editor)
        let productionDesignSnapshot = try productionDesign.map {
            try Self.productionDesignReferenceSnapshot(dataRoot: $0.dataRoot)
        }
        let productionDesignDataRoot = productionDesign.map {
            $0.dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        }
        let briefImageBinding = productionDesign?.binding
        let requestedModelID = args.string("model").map { self.modelCatalog.internalId(forLogical: $0) }
        let sketch = try storyboardSketchRequest(args, editor: editor)
        let requiredModel: ImageModelConfig?
        if let sketch {
            requiredModel = try requiredSketchModel(sketch, requestedModelID: requestedModelID, editor: editor, origin: origin)
        } else {
            requiredModel = try briefImageBinding.flatMap { binding in
                try Self.requiredBriefImageModel(binding, requestedModelID: requestedModelID, catalog: self.modelCatalog.image)
            }
        }
        let hostFrameReferences = try await hasHostFrameReferences(args, prompt: prompt, requestedModelID: requestedModelID, editor: editor)
        let requestedEditInputs = hostFrameReferences || sketch?.selection.references?.contains { !$0.path.isEmpty } == true
            || !args.stringArray("referenceMediaRefs").isEmpty
            || !args.stringArray("referenceProjectPaths").isEmpty
            || args.string("maskMediaRef") != nil
            || productionDesignSnapshot?.paths.isEmpty == false
        let defaultModelID = requestedEditInputs
            ? "fal-ai/gpt-image-2.5/flare/edit"
            : "fal-ai/gpt-image-2.5/flare/text-to-image"
        let defaultModel = self.modelCatalog.image.first {
            $0.id == defaultModelID
        } ?? self.modelCatalog.image.first
        let imageTask = GenerationTaskInference.image(
            mask: args.string("maskMediaRef") != nil, references: requestedEditInputs
        )
        let routedModel = requiredModel == nil ? generationModel(
            requested: requestedModelID, task: imageTask, editor: editor, origin: origin,
            available: self.modelCatalog.image.map(\.id), fallback: defaultModel?.id
        ) : nil
        guard let modelId = requiredModel?.id ?? routedModel?.id else {
            throw ToolError("Model catalog not loaded yet. Try again in a moment.")
        }
        guard let model = self.modelCatalog.image.first(where: { $0.id == modelId }) else {
            throw ToolError("Unknown model '\(modelId)'. Available: \(self.modelCatalog.image.map(\.id).joined(separator: ", "))")
        }
        let aspectRatio = args.string("aspectRatio") ?? model.aspectRatios.first ?? ""
        let resolution = args.string("resolution") ?? model.defaultResolution(for: aspectRatio)
        let quality = args.string("quality")
            ?? (model.qualities?.contains("high") == true ? "high" : model.qualities?.last)
        let numImages = args.int("numImages") ?? 1
        let background = args.string("background")
        let requestedOutputFormat = args.string("outputFormat")
        let currentOutputFormat = requestedOutputFormat ?? model.defaultOutputFormat
        let outputCompression = args.int("outputCompression")
        let (precompiled, raw) = try await Self.agentPrompt(
            args,
            prompt: prompt,
            modality: .image,
            modelId: model.id,
            inputs: sketch == nil ? compileRequestInputs(args, editor: editor, staged: productionDesignSnapshot) : nil,
            editor: editor,
            modelCatalog: self.modelCatalog
        )
        let sketchPlan: @MainActor (ImageModelConfig) -> FrameReferencePlanV1? = { model in
            sketch.map { StoryboardSketchReferences.plan(shotID: $0.selection.shotID, wanted: $0.selection.references ?? [],
                capacity: model.maxReferenceImages) }
        }
        if let sketch {
            guard numImages == 1, !raw, args.string("maskMediaRef") == nil else {
                throw ToolError("Shot List generates Storyboard sketches only. Compile the current moment with compile_storyboard_sketch, then generate its one exact image request.")
            }
            try PipelineStoryboardSketchGeneration.requireCompileForGeneration(path: sketch.path, compiled: precompiled,
                modelID: model.id, plan: sketchPlan(model), editor: editor)
        }
        let shotId = precompiled?.binding.shotId ?? "none"
        let retake = try await retakeRequest(args, type: .image, shotID: shotId, frameRole: precompiled?.binding.frameRole,
            sketchPath: sketch?.path, story: storyRequest, editor: editor)
        let initialFramePlan: FrameReferencePlanV1?
        if sketch != nil {
            initialFramePlan = sketchPlan(model)
        } else {
            initialFramePlan = try await PromptCompiler.currentFrameReferencePlan(
                editor: editor,
                shotId: shotId,
                modelId: model.id, frameRole: precompiled?.binding.frameRole
            )
        }
        let frameReferenceDataRoot = editor.workingRoot.flatMap {
            DataRootResolver.dataRoot(of: $0)
        }
        let refIds = initialFramePlan == nil
            ? args.stringArray("referenceMediaRefs")
            : []
        let libraryRefs: [MediaAsset] = try refIds.map { id in
            let a = try asset(id, editor: editor, label: "Reference image")
            guard a.type == .image else {
                throw ToolError("referenceMediaRefs entry '\(id)' must be an image asset (got \(a.type.rawValue))")
            }
            return a
        }
        let mask: MediaAsset? = try args.string("maskMediaRef").map { id in
            let value = try asset(id, editor: editor, label: "Edit mask")
            guard value.type == .image else {
                throw ToolError("maskMediaRef '\(id)' must be an image asset (got \(value.type.rawValue))")
            }
            return value
        }
        let requestedProjectPaths = initialFramePlan == nil
            ? args.stringArray("referenceProjectPaths")
            : []
        let projectPaths = productionDesignSnapshot?.paths ?? requestedProjectPaths
        let projectRefs = try projectImageReferences(projectPaths, editor: editor)
        let effectiveLibraryRefs = productionDesignSnapshot == nil ? libraryRefs : []
        let refs = try initialFramePlan.map { plan in
            guard let frameReferenceDataRoot else {
                throw ToolError("Frame references require an open pipeline project.")
            }
            return try Self.frameReferenceAssets(
                plan,
                dataRoot: frameReferenceDataRoot
            )
        } ?? (effectiveLibraryRefs + projectRefs)
        let currentValidation = model.validate(
            aspectRatio: aspectRatio,
            resolution: resolution,
            quality: quality,
            imageRefCount: refs.count,
            numImages: numImages,
            background: background,
            outputFormat: currentOutputFormat,
            outputCompression: outputCompression,
            hasMask: mask != nil
        )
        let isMarble = MarbleModelRegistry.isMarbleModel(model.id)
        if isMarble, refs.isEmpty {
            throw ToolError(
                "\(model.displayName) requires a reference image via 'referenceMediaRefs'."
            )
        }
        let originalModelId = model.id
        let sketchRequirement = sketch.map { sketch in
            SpendModelRequirementInput(
                modelId: model.id,
                modelName: model.displayName,
                source: sketch.selection.modelSource == .brief ? "the Brief's image model" : "the project's image model",
                unavailableReason: { currentValidation ?? "\(model.displayName) has no runnable offering for this request." },
                diagnostics: { "storyboard sketch moment=\(sketch.selection.momentID) references=\(refs.count)" }
            )
        }
        let modelRequirement: SpendModelRequirementInput? = sketchRequirement ?? briefImageBinding.map { binding in
            let evaluation: @MainActor () -> CatalogImageOfferingEvaluation = {
                self.imageOfferingEvaluation(
                    preferredModelID: model.id,
                    aspectRatio: aspectRatio,
                    resolution: resolution,
                    quality: quality,
                    referenceCount: refs.count,
                    numImages: numImages,
                    background: background,
                    outputFormat: requestedOutputFormat,
                    outputCompression: outputCompression,
                    hasMask: mask != nil
                )
            }
            let displayName = binding.liveModel(in: self.modelCatalog.image)?.displayName ?? binding.briefValue
            return SpendModelRequirementInput(
                modelId: binding.catalogModelID,
                modelName: displayName,
                source: binding.source,
                unavailableReason: {
                    binding.unmappedReason(in: self.modelCatalog.image)
                        ?? binding.catalogModelID.flatMap { evaluation().exclusionReason(for: $0) }
                        ?? "\(displayName) has no runnable offering for this request."
                },
                diagnostics: {
                    "brief.\(binding.briefField)=\(binding.briefValue) "
                        + "agent_model=\(requestedModelID ?? "none") requested_model=\(model.id) "
                        + "references=\(refs.count) excluded=["
                        + evaluation().exclusions.map { "\($0.modelID): \($0.reason)" }.joined(separator: "; ")
                        + "]"
                }
            )
        }
        let modelChangeNote: (String) -> String = { approvedModelID in
            guard let binding = briefImageBinding, approvedModelID != binding.catalogModelID else { return "" }
            return " The user chose this model for this image only; brief.\(binding.briefField) stays "
                + "\(binding.briefValue). Do not rewrite the brief."
        }
        let exactImageOptions: (@MainActor () -> [SpendOption])?
        if isMarble {
            exactImageOptions = nil
        } else {
            exactImageOptions = {
                self.availableImageSpendOptions(
                    preferredModelID: model.id,
                    aspectRatio: aspectRatio,
                    resolution: resolution,
                    quality: quality,
                    referenceCount: refs.count,
                    numImages: numImages,
                    background: background,
                    outputFormat: requestedOutputFormat,
                    outputCompression: outputCompression,
                    hasMask: mask != nil
                )
            }
        }
        return try await withSpendApproval(
            editor, currentModelId: model.id, currentModelName: model.displayName,
            actionLabel: "Generate image",
            selectionScope: .image,
            pipelineTool: .generateImage,
            origin: origin,
            currentIsCompatible: currentValidation == nil,
            noCompatibleModelReason: currentValidation,
            alternatives: { [] },
            exactOptions: exactImageOptions,
            diagnosticProviderScope: { self.activeImageProviderScope() },
            modelRequirement: modelRequirement,
            replacedModelChoice: modelRequirement == nil ? routedModel?.replacedChoice : nil,
            isFreeVisual: shotId == "none" && sketch == nil,
            modelTask: imageTask,
            storyboardSketch: sketch != nil,
            isRepeat: retake.isRepeat,
            expected: storyRequest?.expected,
            prepare: { editor, approved in
                var verifiedProductionDesignRoot: URL?
                if let productionDesignSnapshot {
                    guard let approvedDataRoot = productionDesignDataRoot,
                          let workingRoot = editor.workingRoot,
                          let resolvedDataRoot = DataRootResolver.dataRoot(of: workingRoot) else {
                        throw ToolError(
                            "The Production Design project changed while approval was open. Review the references and generate again."
                        )
                    }
                    let currentDataRoot = resolvedDataRoot.standardizedFileURL
                        .resolvingSymlinksInPath()
                    guard currentDataRoot == approvedDataRoot else {
                        throw ToolError(
                            "The Production Design project changed while approval was open. Review the references and generate again."
                        )
                    }
                    guard try Self.productionDesignReferenceSnapshot(
                        dataRoot: currentDataRoot
                    ) == productionDesignSnapshot else {
                        throw ToolError(
                            "The staged Production Design references changed while approval was open. Review the updated set and generate again."
                        )
                    }
                    verifiedProductionDesignRoot = currentDataRoot
                }

                let submit: @MainActor ([MediaAsset]) async throws -> AgentPreparedGeneration = {
                    submittedReferences in
                    guard let approvedModel = self.modelCatalog.image.first(where: {
                        $0.id == approved.target.modelId
                    }) else {
                        throw ToolError(
                            "The approved image model is no longer in the live catalog. Review the refreshed provider and model choices."
                        )
                    }
                    let framePlan: FrameReferencePlanV1?
                    if sketch != nil {
                        framePlan = sketchPlan(approvedModel)
                    } else {
                        framePlan = try await PromptCompiler.currentFrameReferencePlan(
                            editor: editor,
                            shotId: shotId,
                            modelId: approvedModel.id, frameRole: precompiled?.binding.frameRole
                        )
                    }
                    let generationReferences = try framePlan.map { plan in
                        guard let frameReferenceDataRoot else {
                            throw ToolError("Frame references require an open pipeline project.")
                        }
                        return try Self.frameReferenceAssets(
                            plan,
                            dataRoot: frameReferenceDataRoot
                        )
                    } ?? submittedReferences
                    let selectedOffering: CatalogImageOfferingCandidate?
                    if isMarble {
                        selectedOffering = nil
                    } else {
                        selectedOffering = self.availableImageOfferings(
                            preferredModelID: model.id,
                            aspectRatio: aspectRatio,
                            resolution: resolution,
                            quality: quality,
                            referenceCount: generationReferences.count,
                            numImages: numImages,
                            background: background,
                            outputFormat: requestedOutputFormat,
                            outputCompression: outputCompression,
                            hasMask: mask != nil
                        ).first {
                            Self.sameImageOffering($0, as: approved.target)
                        }
                        guard selectedOffering != nil else {
                            throw ToolError(
                                "The approved image offering is no longer live or compatible. Review the refreshed provider and model choices."
                            )
                        }
                    }
                    let selectedModel = selectedOffering?.model ?? approvedModel
                    let selectedModelID = selectedModel.id
                    let selectedAspectRatio = selectedOffering?.aspectRatio ?? aspectRatio
                    let selectedResolution = selectedOffering?.resolution ?? resolution
                    let selectedQuality = selectedOffering?.quality ?? quality
                    let approvedPrompt = try await self.promptForApprovedModel(
                        precompiled,
                        originalModelId: originalModelId,
                        approvedModelId: selectedModel.id,
                        editor: editor,
                        referencePlan: sketch == nil ? nil : framePlan
                    )
                    if let framePlan, sketch == nil {
                        guard approvedPrompt?.binding.frameReferencePlanSHA256
                                == framePlan.fingerprint else {
                            throw ToolError(
                                "The frame reference plan changed while generation approval was open. Compile and review the shot again."
                            )
                        }
                    }
                    let folderId = try self.resolveFolderId(
                        args, editor: editor, fallbackReferences: generationReferences
                    )
                    let name = args.string("name")
                    let finalModel = selectedModel
                    let finalModelID = selectedModelID
                    let finalAspectRatio = selectedAspectRatio
                    let finalResolution = selectedResolution
                    let finalQuality = selectedQuality
                    let finalOutputFormat = requestedOutputFormat
                        ?? selectedModel.defaultOutputFormat
                    func genInput(_ compiled: String) -> GenerationInput {
                        var input = GenerationInput(
                            prompt: compiled, model: finalModelID, duration: 0,
                            aspectRatio: finalAspectRatio,
                            resolution: finalResolution,
                            quality: finalQuality)
                        input.promptShotId = approvedPrompt?.binding.shotId
                        input.promptProjectKey = approvedPrompt?.binding.projectKey
                        input.promptShotFingerprint = approvedPrompt?.binding.shotFingerprint
                        input.frameReferencePlan = framePlan
                        input.storyboardCompileReceipt = sketch?.path
                        input.retake = retake.recorded(routeChosenByUser: finalModelID != originalModelId)
                        input.numImages = numImages
                        input.imageBackground = background
                        input.imageOutputFormat = finalOutputFormat
                        input.imageOutputCompression = outputCompression
                        return input
                    }
                    let preflight: GenerationController.Preflight = {
                        do {
                            if shotId != "none", try PipelineProductionPromptCompiler.workflow(editor: editor)?.isProductionV2 == true {
                                try PipelineProductionFramesWriter.requireGeneration(compiled: approvedPrompt,
                                    modelID: finalModelID, editor: editor)
                            }
                        } catch { return error.localizedDescription }
                        if let sketch {
                            do { try PipelineStoryboardSketchGeneration.requireCompileForGeneration(path: sketch.path, compiled: approvedPrompt,
                                modelID: finalModelID, plan: framePlan, editor: editor) }
                            catch { return error.localizedDescription }
                        }
                        if let productionDesignSnapshot {
                            guard let root = verifiedProductionDesignRoot,
                                  let current = try? Self.productionDesignReferenceSnapshot(dataRoot: root),
                                  current == productionDesignSnapshot else {
                                return "The Production Design reference set changed. Prepare and review the image request again."
                            }
                        }
                        return finalModel.validate(
                            aspectRatio: finalAspectRatio,
                            resolution: finalResolution,
                            quality: finalQuality,
                            imageRefCount: generationReferences.count,
                            numImages: numImages,
                            background: background,
                            outputFormat: finalOutputFormat,
                            outputCompression: outputCompression,
                            hasMask: mask != nil)
                    }
                    if MarbleModelRegistry.isMarbleModel(finalModelID) {
                        guard let reference = generationReferences.first else {
                            throw ToolError(
                                "\(finalModel.displayName) requires a reference image via 'referenceMediaRefs' (the world is generated from it)."
                            )
                        }
                        let request = GenerationRequest(
                            modality: .image, modelId: finalModelID, intent: prompt,
                            aspectRatio: finalAspectRatio,
                            placement: .mediaLibrary(folderId: folderId), origin: .agentTool,
                            target: approved.target,
                            precompiled: approvedPrompt, rawPrompt: raw,
                            submission: .image(make: { compiled in
                                ImageGenerationSubmission.makeMarble(
                                    genInput: genInput(compiled), model: finalModel,
                                    reference: reference, name: name, folderId: folderId)
                            }))
                        return try await self.prepareController(
                            request, editor: editor, preflight: preflight, storyRequest: storyRequest,
                            success: {
                                "Marble world generation completed. Asset ID: \($0). Model: \(finalModel.displayName). Result: equirectangular panorama image."
                            })
                    }
                    let request = GenerationRequest(
                        modality: .image, modelId: finalModelID, intent: prompt,
                        aspectRatio: finalAspectRatio,
                        placement: .mediaLibrary(folderId: folderId), origin: .agentTool,
                        target: approved.target,
                        precompiled: approvedPrompt, rawPrompt: raw,
                        submission: .image(make: { compiled in
                            ImageGenerationSubmission.make(
                                genInput: genInput(compiled), model: finalModel,
                                references: generationReferences,
                                referenceAssetIDs: generationReferences.map(\.id),
                                mask: mask,
                                name: name, numImages: numImages, folderId: folderId)
                        }))
                    return try await self.prepareController(
                        request, editor: editor, preflight: preflight, storyRequest: storyRequest,
                        success: {
                            "Generation completed. Asset ID: \($0). Model: \(finalModel.displayName), aspect: \(finalAspectRatio), outputs: \(numImages)"
                                + modelChangeNote(finalModelID)
                        })
                }

                return try await submit(refs)
            }
        )
    }

    /// Whether the host adds reference images to this shot's frame, which makes the request an edit.
    private func hasHostFrameReferences(
        _ args: [String: Any], prompt: String, requestedModelID: String?, editor: EditorViewModel
    ) async throws -> Bool {
        guard let shotID = args.string("shotId"), shotID != "none", let token = args.string("compileToken"),
              let modelID = requestedModelID ?? PromptCompiler.rememberedModelID(token: token, text: prompt),
              let binding = PromptCompiler.rememberedBinding(token: token, text: prompt, modelId: modelID) else { return false }
        return try await PromptCompiler.currentFrameReferencePlan(
            editor: editor, shotId: shotID, modelId: modelID, modelCatalog: modelCatalog, frameRole: binding.frameRole
        )?.bindings.isEmpty == false
    }

    /// The compiled Storyboard sketch this image request runs; nil outside the sketch pass in Shot List.
    func storyboardSketchRequest(
        _ args: [String: Any], editor: EditorViewModel
    ) throws -> (path: String, selection: PipelineStoryboardSketchGeneration.CompileSelection)? {
        guard try PipelineProductionPromptCompiler.workflow(editor: editor)?.isProductionV2 == true,
              let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }),
              try currentPhaseIfEnforced(tool: .generateImage, editor: editor, dataRoot: root) == "shotlist" else { return nil }
        guard let path = args.string("storyboardCompileReceipt") else {
            throw ToolError("Shot List generates Storyboard sketches only. Compile the current moment with compile_storyboard_sketch, then generate its one exact image request.")
        }
        return (path, try PipelineStoryboardSketchGeneration.selection(path: path, editor: editor))
    }

    /// The model the user chose, as recorded by the compile; an agent-supplied or meanwhile replaced model is refused.
    private func requiredSketchModel(
        _ sketch: (path: String, selection: PipelineStoryboardSketchGeneration.CompileSelection),
        requestedModelID: String?, editor: EditorViewModel, origin: ToolCallOrigin
    ) throws -> ImageModelConfig {
        guard let modelID = sketch.selection.modelID, let model = modelCatalog.image.first(where: { $0.id == modelID }) else {
            throw ToolError("The sketch's image model is no longer in the live catalog. Compile the moment again.")
        }
        if let requestedModelID, requestedModelID != modelID {
            throw PipelineStoryboardSketchModel.refusal(requested: requestedModelID, required: modelID)
        }
        let index = ModelCatalogOverview.index(catalog: modelCatalog, activation: providerActivation())
        let references = sketch.selection.references?.contains { !$0.path.isEmpty } == true
        if sketch.selection.modelSource == .thisTime {
            // One choice covers one sketch: this job reserves it, and its result uses it up.
            var once: String?
            for task in PipelineStoryboardSketchModel.tasks(references: references) where once == nil {
                once = reserveOneTimeModelID(for: task, editor: editor, origin: origin)
            }
            guard let once, PipelineStoryboardSketchModel.isSameModel(once, modelID, index: index) else {
                throw ToolError("The user's This Time Only model covers one sketch. Generate one sketch on its own; for the next one, "
                    + "compile again after it finished, and the user is asked for a model.")
            }
        } else if let root = editor.workingRoot.flatMap({ DataRootResolver.dataRoot(of: $0) }) {
            guard let current = PipelineStoryboardSketchModel.standing(editor: editor, dataRoot: root, references: references,
                catalog: modelCatalog, isRunnable: { index.isRunnable($0) }),
                  PipelineStoryboardSketchModel.isSameModel(current.modelID, modelID, index: index) else {
                throw ToolError("The project's image model changed after this sketch was compiled. Compile the moment again.")
            }
        }
        return model
    }

    /// Production Design images render with the brief's Bible-images route; nil outside that phase.
    func productionDesignImageBinding(
        tool: ToolName,
        editor: EditorViewModel
    ) throws -> (dataRoot: URL, binding: BriefImageModelBinding)? {
        guard let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot),
              try currentPhaseIfEnforced(tool: tool, editor: editor, dataRoot: dataRoot) == "production_design"
        else { return nil }
        return (dataRoot, try BriefImageModelBinding.productionDesign(dataRoot: dataRoot, models: modelCatalog.image))
    }

    /// The live brief model a call must use. A model the catalog cannot run is left to the spend card.
    static func requiredBriefImageModel(
        _ binding: BriefImageModelBinding,
        requestedModelID: String?,
        catalog: [ImageModelConfig] = ImageModelConfig.allModels
    ) throws -> ImageModelConfig? {
        guard let required = binding.liveModel(in: catalog) else { return nil }
        if let requestedModelID, requestedModelID != required.id {
            throw ToolError(
                "Production Design images are bound to brief.\(binding.briefField) (\(binding.briefValue)). "
                    + "Call compile_prompt and generate_image with model=\"\(required.id)\" instead of "
                    + "\"\(requestedModelID)\". If that model cannot run the request, the spend card names the reason "
                    + "and lets the user choose a one-time model change; never substitute a model yourself."
            )
        }
        return required
    }

    @MainActor
    private static func frameReferenceAssets(
        _ plan: FrameReferencePlanV1,
        dataRoot: URL
    ) throws -> [MediaAsset] {
        guard plan.isExecutable else {
            throw ToolError("The frame reference plan is not executable.")
        }
        return try plan.bindings.enumerated().map { index, binding in
            let url = try ProjectLocalFile.requireHash(
                binding.sha256,
                at: binding.path,
                dataRoot: dataRoot
            )
            guard ClipType(fileExtension: url.pathExtension.lowercased()) == .image,
                  projectImageValidationFailure(url) == nil else {
                throw ToolError(
                    "Frame reference '\(binding.path)' must be a readable project image."
                )
            }
            return MediaAsset(
                id: "frame-reference:\(index):\(binding.sha256)",
                url: url,
                type: .image,
                name: url.deletingPathExtension().lastPathComponent,
                originalFilename: url.lastPathComponent
            )
        }
    }

    nonisolated static func productionDesignReferencePaths(
        dataRoot: URL
    ) throws -> [String] {
        try productionDesignReferenceSnapshot(dataRoot: dataRoot).paths
    }

    nonisolated static func productionDesignReferenceSnapshot(
        dataRoot: URL
    ) throws -> ProductionDesignReferenceSnapshot {
        let canonicalDataRoot = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        let refsRoot = canonicalDataRoot
            .appendingPathComponent("production_design/refs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: refsRoot.path) else {
            return ProductionDesignReferenceSnapshot(entries: [])
        }
        let rootValues = try refsRoot.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw ToolError(
                "Production Design references must be a project-local directory, not a symbolic link."
            )
        }
        var entries: [ProductionDesignReferenceSnapshot.Entry] = []
        var seenPaths = Set<String>()

        func collect(_ directory: URL) throws {
            let children = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
            for child in children {
                let stagedPath = child.standardizedFileURL.path
                let relativeStagedPath = stagedPath.hasPrefix(canonicalDataRoot.path + "/")
                    ? String(stagedPath.dropFirst(canonicalDataRoot.path.count + 1))
                    : child.lastPathComponent
                let values = try child.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ])
                if values.isSymbolicLink == true {
                    throw ToolError(
                        "Production Design reference '\(relativeStagedPath)' is a symbolic link. Use a project-local image file."
                    )
                }
                if values.isDirectory == true {
                    try collect(child)
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let canonical = child.standardizedFileURL.resolvingSymlinksInPath()
                guard canonical.path.hasPrefix(canonicalDataRoot.path + "/") else {
                    throw ToolError(
                        "Production Design references must remain inside the project pipeline."
                    )
                }
                let relativePath = String(
                    canonical.path.dropFirst(canonicalDataRoot.path.count + 1)
                )
                let source = CGImageSourceCreateWithURL(
                    canonical as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary
                )
                let declaredType = ClipType(
                    fileExtension: child.pathExtension.lowercased()
                )
                let declaredImage = declaredType == .image
                let containsImage = source.flatMap {
                    CGImageSourceCopyPropertiesAtIndex($0, 0, nil)
                } != nil
                guard declaredImage || containsImage else {
                    if declaredType != nil || child.lastPathComponent.hasPrefix(".") {
                        continue
                    }
                    throw ToolError(
                        "Production Design reference '\(relativePath)' uses an unsupported image format."
                    )
                }
                guard declaredImage else {
                    throw ToolError(
                        "Production Design reference '\(relativePath)' uses an unsupported image format."
                    )
                }
                if let reason = projectImageValidationFailure(canonical, source: source) {
                    throw ToolError(
                        "Production Design reference '\(relativePath)' \(reason)."
                    )
                }
                if seenPaths.insert(relativePath).inserted {
                    entries.append(.init(
                        path: relativePath,
                        sha256: try FileDigest.sha256(of: canonical)
                    ))
                }
            }
        }

        try collect(refsRoot)
        return ProductionDesignReferenceSnapshot(
            entries: entries.sorted { $0.path < $1.path }
        )
    }

    static func withStagedProductionDesignReferences<Result>(
        snapshot: ProductionDesignReferenceSnapshot,
        projectReferences: [MediaAsset],
        dataRoot: URL,
        stagingParent: URL? = nil,
        operation: @MainActor ([MediaAsset]) async throws -> Result
    ) async throws -> Result {
        let staging = try stageProductionDesignReferences(
            snapshot: snapshot,
            projectReferences: projectReferences,
            dataRoot: dataRoot,
            stagingParent: stagingParent
        )
        defer { staging.cleanup() }
        return try await operation(staging.references)
    }

    static func stageProductionDesignReferences(
        snapshot: ProductionDesignReferenceSnapshot,
        projectReferences: [MediaAsset],
        dataRoot: URL,
        stagingParent suppliedParent: URL? = nil
    ) throws -> ProductionDesignReferenceStaging {
        guard snapshot.entries.count == projectReferences.count else {
            throw ToolError(
                "The Production Design reference set no longer matches the approved snapshot. Review it and generate again."
            )
        }

        let fileManager = FileManager.default
        let canonicalDataRoot = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        let parent = (suppliedParent ?? AppPaths.caches.appendingPathComponent(
            "generation-references",
            isDirectory: true
        )).standardizedFileURL
        let canonicalParent = parent.resolvingSymlinksInPath()
        guard canonicalParent.path != canonicalDataRoot.path,
              !canonicalParent.path.hasPrefix(canonicalDataRoot.path + "/") else {
            throw ToolError(
                "Production Design generation references must be staged outside the project pipeline."
            )
        }

        do {
            try fileManager.createDirectory(
                at: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ToolError(
                "Production Design references could not be staged: \(error.localizedDescription)"
            )
        }

        let directory = parent.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ToolError(
                "Production Design references could not be staged: \(error.localizedDescription)"
            )
        }

        do {
            var stagedReferences: [MediaAsset] = []
            stagedReferences.reserveCapacity(snapshot.entries.count)
            for (index, pair) in zip(snapshot.entries, projectReferences).enumerated() {
                let entry = pair.0
                let reference = pair.1
                let expectedID = "pipeline-reference:\(entry.path)"
                guard reference.id == expectedID, reference.type == .image else {
                    throw ToolError(
                        "Production Design reference '\(entry.path)' no longer matches its approved identity. Review it and generate again."
                    )
                }

                let source = canonicalDataRoot.appendingPathComponent(entry.path)
                    .standardizedFileURL.resolvingSymlinksInPath()
                guard source.path.hasPrefix(canonicalDataRoot.path + "/"),
                      source == reference.url.standardizedFileURL.resolvingSymlinksInPath(),
                      (try? source.resourceValues(forKeys: [.isRegularFileKey])
                        .isRegularFile) == true else {
                    throw ToolError(
                        "Production Design reference '\(entry.path)' is no longer a project-local image. Review it and generate again."
                    )
                }

                let destination = directory.appendingPathComponent(
                    String(format: "%03d", index) + "-" + source.lastPathComponent
                )
                try fileManager.copyItem(at: source, to: destination)
                guard try FileDigest.sha256(of: destination) == entry.sha256 else {
                    throw ToolError(
                        "Production Design reference '\(entry.path)' changed while it was being staged. Review it and generate again."
                    )
                }
                try fileManager.setAttributes(
                    [.posixPermissions: 0o400],
                    ofItemAtPath: destination.path
                )
                stagedReferences.append(MediaAsset(
                    id: reference.id,
                    url: destination,
                    type: reference.type,
                    name: reference.name,
                    originalFilename: reference.originalFilename
                ))
            }
            try fileManager.setAttributes(
                [.posixPermissions: 0o500],
                ofItemAtPath: directory.path
            )
            return ProductionDesignReferenceStaging(
                directory: directory,
                references: stagedReferences
            )
        } catch {
            try? fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            try? fileManager.removeItem(at: directory)
            if let error = error as? ToolError { throw error }
            throw ToolError(
                "Production Design references could not be staged: \(error.localizedDescription)"
            )
        }
    }

    private func projectImageReferences(
        _ paths: [String],
        editor: EditorViewModel
    ) throws -> [MediaAsset] {
        guard !paths.isEmpty else { return [] }
        guard let workingRoot = editor.workingRoot,
              let dataRoot = DataRootResolver.dataRoot(of: workingRoot) else {
            throw ToolError("referenceProjectPaths requires an open pipeline project.")
        }
        let canonicalRoot = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        var seen = Set<URL>()
        return try paths.compactMap { path in
            guard path == path.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty,
                  !NSString(string: path).isAbsolutePath,
                  !path.split(separator: "/", omittingEmptySubsequences: false)
                    .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw ToolError("referenceProjectPaths must contain normalized pipeline-relative paths.")
            }
            let url = dataRoot.appendingPathComponent(path)
                .standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(canonicalRoot.path + "/"),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  ClipType(fileExtension: url.pathExtension.lowercased()) == .image,
                  Self.projectImageValidationFailure(url) == nil else {
                throw ToolError("Project reference '\(path)' must be a real image inside pipeline/.")
            }
            guard seen.insert(url).inserted else { return nil }
            return MediaAsset(
                id: "pipeline-reference:\(path)",
                url: url,
                type: .image,
                name: url.deletingPathExtension().lastPathComponent,
                originalFilename: url.lastPathComponent
            )
        }
    }

    nonisolated private static func projectImageValidationFailure(
        _ url: URL,
        source existingSource: CGImageSource? = nil
    ) -> String? {
        if let dimensions = encodedPNGDimensions(url),
           let reason = projectImageDimensionValidationFailure(
               width: dimensions.width,
               height: dimensions.height
           ) {
            return reason
        }
        guard let source = existingSource ?? CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else {
            return "cannot be decoded as an image"
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any] else {
            return "cannot be decoded as an image"
        }
        guard let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return "has invalid image dimensions"
        }
        if let reason = projectImageDimensionValidationFailure(
            width: width,
            height: height
        ) {
            return reason
        }
        guard CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) != nil else {
            return "cannot be decoded as an image"
        }
        return nil
    }

    nonisolated private static func encodedPNGDimensions(
        _ url: URL
    ) -> (width: Int, height: Int)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let header: Data
        do {
            header = try handle.read(upToCount: 24) ?? Data()
        } catch {
            return nil
        }
        guard header.count >= 24,
              Array(header[0..<8]) == [137, 80, 78, 71, 13, 10, 26, 10],
              Array(header[8..<16]) == [0, 0, 0, 13, 73, 72, 68, 82] else {
            return nil
        }
        func integer(at offset: Int) -> Int {
            (0..<4).reduce(0) {
                ($0 << 8) | Int(header[offset + $1])
            }
        }
        return (integer(at: 16), integer(at: 20))
    }

    nonisolated private static func projectImageDimensionValidationFailure(
        width: Int,
        height: Int
    ) -> String? {
        guard width > 0, height > 0 else {
            return "has invalid image dimensions"
        }
        guard width <= 16_384, height <= 16_384,
              width <= 64_000_000 / height else {
            return "exceeds the 16,384-pixel or 64-megapixel safety limit"
        }
        return nil
    }

    func showDialog(
        _ editor: EditorViewModel,
        _ args: [String: Any],
        origin: ToolCallOrigin
    ) throws -> ToolResult {
        if case .externalMCP = origin {
            throw ToolError(
                "External MCP sessions cannot own an in-app dialog. Ask in the MCP client or start the request from an in-app chat."
            )
        }
        if let identifier = Self.internalIdentifierQuestion(
            in: args,
            afterFailedWrite: lastPipelineWriteFailed
        ) {
            throw ToolError("Internal execution identifiers are not a user decision; this dialog asks about \(identifier). Read get_project_state.execution_input_contract and list_models.production_routes; correct the rejected field using host definitions. Do not present a technical recovery questionnaire.")
        }
        let dialog = try AgentDialog.parse(args)
        if dialog.imageBatchID == nil, editor.projectState?.nextPhaseName == "bible",
           let images = try GeneratedImageQuestion.latest(editor: editor) {
            throw ToolError("Review the completed images in batch \(images.batchID) first. Present show_dialog with imageBatchID set to that exact batch ID; the host supplies the image strip and keep/regenerate controls.")
        }
        if let batchID = dialog.imageBatchID, let question = try GeneratedImageQuestion.latest(editor: editor, batchID: batchID),
           case let unchecked = question.outputs.filter({ $0.verdict == .missing }), !unchecked.isEmpty {
            throw ToolError("Look at these images with inspect_media and record all results in one record_image_verdict call before asking the user: "
                + unchecked.map { $0.image.title + " (media \($0.id))" }.joined(separator: "; ") + ".")
        }
        try validateDialogMediaChoices(dialog, editor: editor)
        try editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: editor)
        try editor.agentService.presentDialog(dialog, origin: origin)
        // Canvas projection (A3, #124): reveal the Review gallery at the shot so its candidates are
        // where the user decides. Timeline-range projection needs no reveal — the timeline is always
        // on. v1: picking a frame candidate in Review while the dialog is pending is the follow-up.
        if let shot = dialog.projection.reviewShot {
            editor.revealCockpit(.review)
            editor.inspectedObject = .shot(shot)
        }
        return .suspended("Dialog \u{201C}\(dialog.title)\u{201D} is presented in the composer. STOP — the user's structured answer arrives as the next semantic user turn; do not act on this step until then.")
    }

    /// Names the internal execution identifier a dialog asks the user about, if any.
    nonisolated static func internalIdentifierQuestion(
        in args: [String: Any],
        afterFailedWrite: Bool
    ) -> String? {
        let hostIdentifiers = Set((
            Array(ProductionReferenceDemandSemanticsV1.selectableModalities.keys)
                + Array(ProductionReferenceDemandSemanticsV1.dedicatedSemanticJobIDs)
                + [
                    CoreReferenceInputSlotIDV1.referenceImage,
                    CoreReferenceInputSlotIDV1.referenceVideo,
                    CoreReferenceInputSlotIDV1.referenceAudio,
                    CoreReferenceInputSlotIDV1.referenceGeometry,
                    CoreReferenceInputSlotIDV1.firstFrame,
                    CoreReferenceInputSlotIDV1.lastFrame,
                    CoreReferenceInputSlotIDV1.sourceVideo,
                    CoreReferenceInputSlotIDV1.audioTiming,
                ]
                + Array(ProductionInputSlotAliasV1.retiredSlotIDs.keys)
        ).map(ProductionIdentifierNormalizerV1.canonical))
        var fieldPhrases = [
            "semantic job", "semantic jobs", "input slot", "input slots",
            "preservation scope", "preservation scopes", "exclusion demand", "exclusion demands",
            "reference demand", "reference demands",
        ]
        // "mode" alone is a legitimate creative question; "mode id" is only internal after a rejected write.
        if afterFailedWrite { fieldPhrases += ["mode id", "mode ids"] }
        for text in dialogStrings(args) {
            let tokens = text.lowercased().split {
                !($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-")
            }
            for token in tokens {
                let candidate = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
                if hostIdentifiers.contains(ProductionIdentifierNormalizerV1.canonical(candidate)) {
                    return candidate
                }
            }
            var spaced = ""
            var previous: Swift.Character?
            for character in text {
                if character.isUppercase, let previous, previous.isLowercase || previous.isNumber {
                    spaced.append(" ")
                }
                spaced.append(character)
                previous = character
            }
            let words = spaced.lowercased().split { !($0.isLetter || $0.isNumber) }
            let normalized = " " + words.joined(separator: " ") + " "
            if let phrase = fieldPhrases.first(where: { normalized.contains(" \($0) ") }) {
                return phrase
            }
        }
        return nil
    }

    nonisolated private static func dialogStrings(_ value: Any) -> [String] {
        if let string = value as? String { return [string] }
        if let array = value as? [Any] { return array.flatMap(dialogStrings) }
        if let object = value as? [String: Any] { return object.values.flatMap(dialogStrings) }
        return []
    }

    private func validateDialogMediaChoices(
        _ dialog: AgentDialog,
        editor: EditorViewModel
    ) throws {
        let usableIDs = Set(editor.agentPickableMediaAssets.map(\.id))
        for section in dialog.sections {
            guard let options = section.kind.options else { continue }
            for option in options {
                guard let mediaRef = option.mediaRef else { continue }
                let media = try asset(mediaRef, editor: editor, label: "Image choice")
                guard media.type == .image else {
                    throw ToolError(
                        "show_dialog: mediaRef '\(mediaRef)' in section '\(section.id)' is "
                            + "\(media.type.rawValue), not an image."
                    )
                }
                guard usableIDs.contains(media.id) else {
                    throw ToolError(
                        "show_dialog: image choice '\(mediaRef)' is not currently usable. "
                            + "Wait for generation to finish or choose an available asset from get_media."
                    )
                }
            }
        }
    }

    /// Validation IS the execution: a strict parse failure returns the exact violation for the
    /// model to correct against. Rendering happens straight from the transcript's tool-use block
    /// (AgentBlocksView) — nothing to store.
    func showBlocks(_ args: [String: Any]) throws -> ToolResult {
        let blocks = try AgentBlocks.parse(args)
        return .ok("Rendered \(blocks.count) block(s) natively in the transcript. Don't repeat their content in prose.")
    }

    func showResultSummary(_ args: [String: Any]) throws -> ToolResult {
        _ = try AgentResultSummary.parse(args)
        return .ok("Rendered the result card natively in AI activity. Keep your closing reply to one short sentence and don't repeat its facts.")
    }

    /// Parses compile_prompt's `steering`: model-owned axes a 3.6.0 video prompt states, each with its
    /// recorded reason. Absent means nothing is steered.
    static func promptSteering(_ value: Any?) throws -> [PromptSteeringV1] {
        guard let value else { return [] }
        guard let items = value as? [[String: Any]] else {
            throw ToolError("steering must be an array of {axis, reason, basis[, camera]} objects.")
        }
        return try items.map { item -> PromptSteeringV1 in
            let axes = PromptSteeringAxisV1.allCases.map(\.rawValue)
            let reasons = PromptSteeringReasonV1.allCases.map(\.rawValue)
            guard let axisValue = item["axis"] as? String, let axis = PromptSteeringAxisV1(rawValue: axisValue) else {
                throw ToolError("steering.axis must be one of: \(axes.joined(separator: ", ")).")
            }
            guard let reasonValue = item["reason"] as? String, let reason = PromptSteeringReasonV1(rawValue: reasonValue) else {
                throw ToolError("steering.reason must be one of: \(reasons.joined(separator: ", ")).")
            }
            guard let basis = item["basis"] as? String,
                  !basis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolError("steering.basis must name the canon line, the look decision or the failed batch.")
            }
            var camera: String?
            if let value = item["camera"] {
                guard axis == .camera, let line = value as? String,
                      !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ToolError("steering.camera is the camera line of a free compile, on the camera axis only.")
                }
                camera = line
            }
            return PromptSteeringV1(axis: axis, reason: reason, basis: basis, camera: camera)
        }
    }

    /// Parses compile_prompt's `techniqueCandidate` (A, B or C); absent means the recorded technique.
    static func techniqueCandidate(_ value: Any?) throws -> ProductionTechniqueV1? {
        guard let value else { return nil }
        guard let raw = value as? String, let technique = ProductionTechniqueV1(rawValue: raw) else {
            throw ToolError("techniqueCandidate must be one of: A, B, C.")
        }
        return technique
    }

    func compilePrompt(_ editor: EditorViewModel, _ args: [String: Any], origin: ToolCallOrigin) async throws -> ToolResult {
        let intent = try args.requireString("intent")
        let frameRole = args["frameRole"] == nil ? nil : try args.requireString("frameRole")
        let requestedModel = try args.requireString("model")
        let imageID = modelCatalog.internalId(forLogical: requestedModel)
        let isImage = modelCatalog.image.contains { $0.id == imageID }
        let modelId = isImage ? imageID : ModelCatalog.shared.internalId(forLogical: requestedModel)
        let modality: PromptComposer.Modality = isImage ? .image : PromptCompiler.modalityForModel(modelId)
        let shotId = try args.requireString("shotId")
        let productionDesign = try modality == .image ? productionDesignImageBinding(tool: .compilePrompt, editor: editor) : nil
        if let binding = productionDesign?.binding {
            _ = try Self.requiredBriefImageModel(binding, requestedModelID: modelId, catalog: modelCatalog.image)
        }
        let requestInputs = try await compileRequestInputs(args, editor: editor,
            staged: try productionDesign.map { try Self.productionDesignReferenceSnapshot(dataRoot: $0.dataRoot) })
        // #231: `shotId` is REQUIRED and has no default — "none" is the explicit free-intent choice. It
        // used to be optional, so forgetting it degraded the compile silently: no camera projection from
        // the spec, no drift lint, no error. The contract now forces the decision instead of asking the
        // agent to remember it; an unknown id is refused rather than quietly treated as free intent.
        let projection = try PromptCompiler.currentShotProjection(
            editor: editor,
            shotId: shotId
        )
        // Composition runs the engine path (ledger directives + provider builder + PromptLinter) instead of
        // the old local ledger text-append, then the gate mints the token over the result.
        let compiled = try await PromptCompiler.compile(
            intent: intent, modelId: modelId,
            modality: modality, editor: editor,
            setting: args.string("setting") ?? "",
            lighting: args.string("lighting") ?? "",
            style: args.string("style") ?? "",
            shotId: shotId, shot: projection, modelCatalog: isImage ? modelCatalog : .shared, frameRole: frameRole,
            beforePublication: promptCompilationCheckpoint, steering: try Self.promptSteering(args["steering"]),
            techniqueCandidate: try Self.techniqueCandidate(args["techniqueCandidate"]),
            subjects: try imageObligation(args, editor: editor)?.subjects ?? [],
            requestInputs: requestInputs)
        let source = FinishedPromptGate.source(binding: compiled.binding, modality: modality, isStoryboardSketch: false,
            recipe: PromptCompiler.rememberedRecipe(token: compiled.token, text: compiled.text, modelId: modelId))
        let review = FinishedPromptGate.review(compiled.text, modality: modality, modelID: modelId, source: source)
        let rewriteOf = args.string("rewriteOf")
        guard review.refusals.isEmpty else {
            return try refusePrompt(review, source: source, rewriteOf: rewriteOf, editor: editor, origin: origin)
        }
        openPromptRefusals.close(rewriteOf)
        var body: [String: Any] = [
            "compiledPrompt": compiled.text,
            "compileToken": compiled.token,
            "shotId": compiled.binding.shotId,
            "notes": compiled.notes,
        ]
        if !review.readingTasks.isEmpty { body["readingTasks"] = review.readingTasks }
        if compiled.projection?.techniqueCandidate == true, let technique = compiled.projection?.technique {
            body["techniqueCandidate"] = technique.rawValue
        }
        guard let json = Self.jsonString(body) else { return .error("Failed to encode compiled prompt") }
        return .ok(json)
    }

    func generateAudio(
        _ editor: EditorViewModel,
        _ args: [String: Any],
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        let audioTask = Self.audioRequestTask(args)
            ?? compiledModelTasks(args).first(where: { $0.medium == .audio })
            ?? Self.videoSourcedAudioTask(
                args, choices: editor.agentService.oneTimeModelChoices, sessionID: origin.chatSessionID,
                scoresVideo: { id in AudioModelConfig.allModels.first(where: { $0.id == id })?.inputs.contains(.video) == true }
            )
        guard let routedModel = generationModel(
            requested: args.string("model").map({ ModelCatalog.shared.internalId(forLogical: $0) }),
            task: audioTask,
            editor: editor, origin: origin,
            available: AudioModelConfig.allModels.map(\.id), fallback: AudioModelConfig.allModels.first?.id
        ) else {
            throw ToolError("Model catalog not loaded yet. Try again in a moment.")
        }
        guard let model = AudioModelConfig.allModels.first(where: { $0.id == routedModel.id }) else {
            throw ToolError("Unknown model '\(routedModel.id)'. Available: \(AudioModelConfig.allModels.map(\.id).joined(separator: ", "))")
        }

        let prompt = (args.string("prompt") ?? "").trimmingCharacters(in: .whitespaces)
        let acceptsVideo = model.inputs.contains(.video)
        var videoReference: MediaAsset?
        var persistedVideoReferenceID: String?
        var preprocessReference: (@Sendable (Int, MediaAsset) async throws -> URL?)?
        var temporaryReferenceURLs: [URL] = []
        var spanSeconds: Double?
        var placementStartFrame: Int?   // set when a timeline span is given -> auto-place on the timeline
        if let ref = args.string("videoSourceMediaRef") {
            guard acceptsVideo else {
                throw ToolError("Model '\(model.id)' does not accept a video input (see list_models 'inputs').")
            }
            let videoAsset = try asset(ref, editor: editor, label: "Video source")
            guard videoAsset.type == .video else {
                throw ToolError("videoSourceMediaRef must be a video asset (got \(videoAsset.type.rawValue)).")
            }
            guard editor.mediaResolver.resolveURL(for: videoAsset.id) != nil else {
                throw ToolError("Could not read the video source file.")
            }
            spanSeconds = videoAsset.duration
            if let error = model.validate(spanSeconds: videoAsset.duration) {
                throw ToolError(error)
            }
            videoReference = videoAsset
            persistedVideoReferenceID = videoAsset.id
        } else if let start = args.int("videoSourceStartFrame"), let end = args.int("videoSourceEndFrame") {
            guard acceptsVideo else {
                throw ToolError("Model '\(model.id)' does not accept a video input (see list_models 'inputs').")
            }
            guard start >= 0, end > start else {
                throw ToolError("videoSourceEndFrame must be greater than videoSourceStartFrame (>= 0).")
            }
            let seconds = Double(end - start) / Double(max(1, editor.timeline.fps))
            if let error = model.validate(spanSeconds: seconds) {
                throw ToolError(error)
            }
            let mp4 = try await TimelineRenderer.render(
                timeline: editor.timeline, resolver: editor.mediaResolver,
                startFrame: start, frameCount: end - start,
                shortSide: 360, includeAudio: false
            )
            spanSeconds = seconds
            placementStartFrame = start
            temporaryReferenceURLs = [mp4]
            videoReference = MediaAsset(
                id: UUID().uuidString,
                url: mp4,
                type: .video,
                name: "Timeline source",
                duration: seconds
            )
            preprocessReference = { @Sendable _, asset in
                await MainActor.run { asset.url }
            }
        }

        // A video-only model (no text input, e.g. Mirelo) needs a source.
        if acceptsVideo && !model.inputs.contains(.text) && videoReference == nil {
            throw ToolError("Model '\(model.id)' generates audio from video. Provide videoSourceStartFrame + videoSourceEndFrame (a timeline span) or videoSourceMediaRef.")
        }

        let instrumental = args.bool("instrumental") ?? false
        let durationSeconds = args.int("duration") ?? spanSeconds.map { max(1, Int($0.rounded())) }
        let characterVoice = try Self.characterVoice(args, model: model,
            dataRoot: editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) })
        let voice = args.string("voice") ?? (model.voices == nil ? nil : characterVoice?.voice ?? model.defaultVoice)
        let lyrics = args.string("lyrics")
        let styleInstructions = args.string("styleInstructions")
        let voiceStability: Double?
        if let characterVoice { voiceStability = characterVoice.stability }
        else { voiceStability = try Self.voiceStability(args, model: model) }
        let name = args.string("name")
        let folderId = try resolveFolderId(args, editor: editor)
        let (precompiled, raw) = try await Self.agentPrompt(
            args,
            prompt: prompt,
            modality: .audio,
            modelId: model.id,
            inputs: try await compileRequestInputs(args, editor: editor),
            editor: editor
        )

        // Build the submission from the CONTROLLER-compiled prompt so the audio params + genInput
        // carry the same text the gate validated.
        func makeSubmission(_ compiled: String) -> AudioGenerationSubmission {
            let params = AudioGenerationParams(
                prompt: compiled, voice: voice, lyrics: lyrics,
                styleInstructions: styleInstructions,
                instrumental: model.supportsInstrumental ? instrumental : false,
                durationSeconds: durationSeconds, voiceStability: voiceStability)
            var genInput = GenerationInput(
                prompt: compiled, model: model.id, duration: durationSeconds ?? 0,
                aspectRatio: "", resolution: nil, voice: params.voice, lyrics: params.lyrics,
                styleInstructions: params.styleInstructions,
                instrumental: model.supportsInstrumental ? instrumental : nil)
            genInput.promptShotId = precompiled?.binding.shotId
            genInput.promptProjectKey = precompiled?.binding.projectKey
            genInput.promptShotFingerprint = precompiled?.binding.shotFingerprint
            genInput.referenceVideoAssetIds = persistedVideoReferenceID.map { [$0] }
            genInput.voiceStability = voiceStability
            return AudioGenerationSubmission.make(
                genInput: genInput,
                model: model,
                params: params,
                name: name,
                folderId: folderId,
                references: videoReference.map { [$0] } ?? [],
                preprocessRef: preprocessReference
            )
        }
        // Preflight validates the params; build them once with the raw prompt for validation (the
        // compiled text only differs by ledger merge and never invalidates model.validate).
        let preflight: GenerationController.Preflight = {
            model.validate(params: makeSubmission(prompt).params)
        }
        if let error = preflight() { throw ToolError(error) }
        let placement: GenerationRequest.Placement
        let successCopy: (String) -> String
        if let startFrame = placementStartFrame, let span = spanSeconds {
            placement = .timelineAt(startFrame: startFrame, spanSeconds: span, actionName: "Add \(model.category.label)")
            successCopy = { "Generation completed and was placed on the timeline at frame \(startFrame). Asset ID: \($0). Model: \(model.displayName), \(model.category.label) (scored from video)." }
        } else {
            placement = .mediaLibrary(folderId: folderId)
            let scored = videoReference != nil ? " (scored from video)" : ""
            successCopy = { "Generation completed. Asset ID: \($0). Model: \(model.displayName), \(model.category.label)\(scored). Place it with add_clips." }
        }
        let cleanupURLs = temporaryReferenceURLs
        return try await withSpendApproval(
            editor, currentModelId: model.id, currentModelName: model.displayName,
            actionLabel: "Generate \(model.category.label)",
            selectionScope: .audio,
            pipelineTool: .generateAudio,
            origin: origin,
            alternatives: { [] },
            replacedModelChoice: routedModel.replacedChoice,
            modelTask: primaryTask(of: model.id),
            cancel: { _ in
                for url in cleanupURLs { try? FileManager.default.removeItem(at: url) }
            },
            execute: { editor, approved in
                let request = GenerationRequest(
                    modality: .audio, modelId: model.id, intent: prompt,
                    durationSeconds: durationSeconds.map(Double.init),
                    placement: placement, origin: .agentTool,
                    target: approved.target,
                    precompiled: precompiled, rawPrompt: raw,
                    submission: .audio(make: { makeSubmission($0) }))
                return try await self.routeThroughController(
                    request,
                    editor: editor,
                    preflight: preflight,
                    success: successCopy
                )
            }
        )
    }

    func upscaleMedia(
        _ editor: EditorViewModel,
        _ args: [String: Any],
        origin: ToolCallOrigin
    ) async throws -> ToolResult {
        let mediaRef = try args.requireString("mediaRef")
        let asset = try asset(mediaRef, editor: editor)
        guard asset.type == .video || asset.type == .image else {
            throw ToolError("Upscale supports video and image assets only (got \(asset.type.rawValue))")
        }

        let trimmed = try trimmedSource(args, editor: editor, source: asset)
        let upDuration = max(
            1,
            trimmed?.durationSeconds ?? (asset.duration > 0 ? asset.duration : 1)
        )
        let targetResolution = args.string("targetResolution")
        let available = UpscaleModelConfig.models(for: asset.type)
        let candidates = available.flatMap {
            $0.selections(
                sourceType: asset.type,
                sourceWidth: asset.sourceWidth,
                sourceHeight: asset.sourceHeight,
                durationSeconds: upDuration
            )
        }.filter {
            guard let targetResolution else { return true }
            return $0.targetResolution?.caseInsensitiveCompare(targetResolution) == .orderedSame
        }
        let upscaleTask = GenerationTaskInference.upscale(video: asset.type == .video)
        guard let routedModel = generationModel(
            requested: args.string("model").map({ ModelCatalog.shared.internalId(forLogical: $0) }),
            task: upscaleTask, editor: editor, origin: origin,
            available: candidates.map(\.model.id), fallback: candidates.first?.model.id
        ) else {
            throw ToolError(
                "No upscaler supports this \(asset.type.rawValue) source"
                    + (targetResolution.map { " at \($0)" } ?? "")
            )
        }
        guard let selection = candidates.first(where: { $0.model.id == routedModel.id }) else {
            let options = candidates.map(\.displayName).joined(separator: ", ")
            throw ToolError(
                "Model '\(routedModel.id)' does not support this \(asset.type.rawValue) source"
                    + (targetResolution.map { " at \($0)" } ?? "")
                    + ". Available: \(options)"
            )
        }
        let model = selection.model
        let frameSource = PipelineProductionFrameUpscale.source(asset, editor: editor)

        // Cost-Guard (M7): approval before this paid upscale. Upscalers are type-specific, so no swap.
        return try await withSpendApproval(
            editor, currentModelId: model.id, currentModelName: model.displayName,
            actionLabel: "Upscale",
            selectionScope: .upscale,
            pipelineTool: .upscaleMedia,
            origin: origin,
            alternatives: { [] },
            replacedModelChoice: routedModel.replacedChoice,
            isFreeVisual: frameSource == nil,
            modelTask: upscaleTask,
            prepare: { editor, approved in
                let request = try EditSubmitter.upscaleRequest(asset: asset, model: model,
                    targetResolution: selection.targetResolution, trimmedSource: trimmed,
                    origin: .agentTool, target: approved.target, frameSource: frameSource)
                return try await self.prepareController(request, editor: editor,
                    success: { id in
                        "Upscale completed. Asset ID: \(id). Model: \(model.displayName)\(selection.targetResolution.map { ", target: \($0)" } ?? ""), source: \(asset.name)\(trimmed != nil ? " (trimmed range)" : "")"
                            + (frameSource.map { ". Record it with record_render (phase frames, shot_id \($0.shotID), role \($0.role)); the new image needs its own audit." } ?? "")
                    })
            }
        )
    }

    private func trimmedSource(
        _ args: [String: Any], editor: EditorViewModel, source: MediaAsset
    ) throws -> TrimmedSource? {
        guard let clipId = args.string("sourceClipId") else { return nil }
        guard let clip = editor.clipFor(id: clipId) else {
            throw ToolError("sourceClipId not found: \(clipId)")
        }
        guard clip.mediaRef == source.id else {
            throw ToolError("sourceClipId \(clipId) references a different asset than the source")
        }
        guard source.type == .video else {
            throw ToolError("sourceClipId only applies to video sources")
        }
        guard clip.trimStartFrame > 0 || clip.trimEndFrame > 0 else { return nil }
        return TrimmedSource(
            sourceURL: source.url,
            trimStartFrame: clip.trimStartFrame,
            trimEndFrame: clip.trimEndFrame,
            sourceFramesConsumed: clip.sourceFramesConsumed,
            fps: editor.timeline.fps
        )
    }

    static func videoModelInfo(
        _ m: VideoModelConfig,
        includeType: Bool = false,
        catalog: ModelCatalog = .shared,
        activation: ProviderActivation = .current()
    ) -> [String: Any] {
        let bindings = ProviderManifest.bindings(forModelId: m.id, catalog: catalog)
            .filter { binding in
                guard activation.isActive(binding.provider, binding.transport),
                      binding.kind == .generation,
                      let capabilities = binding.resolvedVideoCapabilities,
                      capabilities.contractViolation == nil else {
                    return false
                }
                return binding.productionInputPolicy == capabilities.inputPolicy
            }
            .sorted {
                ($0.provider.rawValue, $0.transport.rawValue, $0.providerRef,
                 $0.modelParam ?? "")
                    < ($1.provider.rawValue, $1.transport.rawValue, $1.providerRef,
                       $1.modelParam ?? "")
            }
        var info: [String: Any] = [
            "id": m.id, "displayName": m.displayName,
            "offerings": bindings.compactMap(videoOfferingInfo),
        ]
        if includeType { info["type"] = "video" }
        return info
    }

    private static func videoOfferingInfo(
        _ binding: ProviderBinding
    ) -> [String: Any]? {
        guard let capabilities = binding.resolvedVideoCapabilities else {
            return nil
        }
        guard capabilities.contractViolation == nil else { return nil }
        var duration: [String: Any] = [
            "discrete": capabilities.durationValues,
            "supportsAuto": capabilities.supportsAutomaticDuration,
        ]
        if let minimum = capabilities.durationMinimum,
           let maximum = capabilities.durationMaximum {
            duration["range"] = ["min": minimum, "max": maximum]
        }
        var info: [String: Any] = [
            "provider": binding.provider.rawValue,
            "transport": binding.transport.rawValue,
            "endpoint": binding.providerRef,
            "requiresSourceVideo": capabilities.inputPolicy.requiresSourceVideo,
            "duration": duration,
            "aspectRatios": capabilities.aspectRatios,
            "supportsNativeAudio": capabilities.supportsNativeAudio,
            "supportsFirstFrame": capabilities.supportsFirstFrame,
            "supportsLastFrame": capabilities.supportsLastFrame,
            "supportsReferences": capabilities.supportsReferences,
            "maxReferenceImages": capabilities.maxReferenceImages,
            "maxReferenceVideos": capabilities.maxReferenceVideos,
            "maxReferenceAudios": capabilities.maxReferenceAudios,
            "framesCountTowardImageReferenceLimit": capabilities.inputPolicy
                .framesCountTowardImageReferenceLimit,
            "framesCountTowardTotalReferenceLimit": capabilities.inputPolicy
                .framesCountTowardTotalReferenceLimit,
            "framesAndReferencesExclusive": capabilities.framesAndReferencesExclusive,
            "requiresReferenceImage": capabilities.requiresReferenceImage,
        ]
        if let modelParam = binding.modelParam { info["providerModel"] = modelParam }
        if let resolutions = capabilities.resolutions {
            info["resolutions"] = resolutions
        }
        if let maximum = capabilities.maxTotalReferences {
            info["maxTotalReferences"] = maximum
        }
        if let maximum = capabilities.maxReferenceImagesWhenVideoPresent {
            info["maxReferenceImagesWhenVideoPresent"] = maximum
        }
        if let seconds = capabilities.maxCombinedVideoReferenceSeconds {
            info["maxCombinedVideoRefSeconds"] = seconds
        }
        if let seconds = capabilities.maxCombinedAudioReferenceSeconds {
            info["maxCombinedAudioRefSeconds"] = seconds
        }
        return info
    }

    nonisolated static func imageModelInfo(_ m: ImageModelConfig, includeType: Bool = false) -> [String: Any] {
        var info: [String: Any] = [
            "id": m.id, "displayName": m.displayName,
            "aspectRatios": m.aspectRatios,
            "supportsImageReference": m.supportsImageReference,
            "requiresImageReference": m.requiresImageReference,
            "minReferenceImages": m.minReferenceImages,
            "maxImages": m.maxImages,
        ]
        switch m.referenceImageLimit {
        case .bounded(let maximum):
            info["maxReferenceImages"] = maximum
        case .capabilityProfile(let maximum):
            info["referenceImageLimit"] = "capability-profile"
            info["maxReferenceImages"] = maximum
        case .unknown:
            info["referenceImageLimit"] = "unknown"
        }
        if includeType { info["type"] = "image" }
        if let r = m.resolutions { info["resolutions"] = r }
        if let q = m.qualities { info["qualities"] = q }
        if let backgrounds = m.backgrounds { info["backgrounds"] = backgrounds }
        if let formats = m.outputFormats { info["outputFormats"] = formats }
        if let format = m.defaultOutputFormat { info["defaultOutputFormat"] = format }
        info["supportsOutputCompression"] = m.supportsOutputCompression
        info["supportsMask"] = m.supportsMask
        if let custom = m.customSize {
            let customInfo: [String: Any] = [
                "dimensionMultiple": custom.dimensionMultiple,
                "maxEdge": custom.maxEdge,
                "minPixels": custom.minPixels,
                "maxPixels": custom.maxPixels,
                "minAspectRatio": custom.minAspectRatio,
                "maxAspectRatio": custom.maxAspectRatio,
            ]
            info["customSize"] = customInfo
        }
        return info
    }

    nonisolated static func audioModelInfo(_ m: AudioModelConfig) -> [String: Any] {
        var info: [String: Any] = [
            "id": m.id, "displayName": m.displayName,
            "type": "audio",
            "category": m.category == .music ? "music" : (m.category == .sfx ? "sfx" : "tts"),
            "inputs": m.inputs.map(\.rawValue),
            "minPromptLength": m.minPromptLength,
            "supportsLyrics": m.supportsLyrics,
            "supportsInstrumental": m.supportsInstrumental,
            "supportsStyleInstructions": m.supportsStyleInstructions,
        ]
        if let voices = m.voices {
            info["voicesSample"] = Array(voices.prefix(3))
            info["voiceCount"] = voices.count
        }
        if let defaultVoice = m.defaultVoice { info["defaultVoice"] = defaultVoice }
        if let durations = m.durations { info["durations"] = durations }
        return info
    }

    nonisolated static func upscaleModelInfo(_ m: UpscaleModelConfig) -> [String: Any] {
        var info: [String: Any] = [
            "id": m.id, "displayName": m.displayName,
            "type": "upscale",
            "speed": m.speed,
            "supportedTypes": m.supportedTypes.map(\.rawValue).sorted(),
        ]
        if !m.caps.targets.isEmpty {
            info["targets"] = m.caps.targets.map {
                [
                    "resolution": $0.resolution,
                    "longEdge": $0.longEdge,
                    "shortEdge": $0.shortEdge,
                    "scaleFactors": $0.scaleFactors,
                ] as [String: Any]
            }
        }
        if let value = m.caps.maxDurationSecondsExclusive {
            info["sourceDurationMustBeLessThanSeconds"] = value
        }
        if let value = m.caps.maxInputLongEdgeExclusive {
            info["sourceLongEdgeMustBeLessThan"] = value
        }
        if let value = m.caps.maxInputShortEdgeExclusive {
            info["sourceShortEdgeMustBeLessThan"] = value
        }
        return info
    }
}
