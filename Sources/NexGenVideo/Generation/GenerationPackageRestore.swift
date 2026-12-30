import Foundation

extension GenerationPackageV1 {
    func pricingInput() throws -> GenerationPricingInput {
        let parameters = try restoreParameters()
        var duration: Double?
        var resolution: String?
        var quality: String?
        var generateAudio: Bool?
        switch parameters.parameters {
        case .image(let image):
            resolution = image.resolution
            quality = image.quality
        case .video(let video):
            duration = video.duration.seconds.map(Double.init)
                ?? (payload.generationInput.duration > 0
                    ? Double(payload.generationInput.duration)
                    : nil)
            resolution = video.resolution
            generateAudio = video.generateAudio
        case .upscale(let upscale):
            duration = Double(upscale.durationSeconds)
            resolution = upscale.targetResolution
        case .audio(let audio):
            duration = audio.durationSeconds.map(Double.init)
                ?? (payload.generationInput.duration > 0 ? Double(payload.generationInput.duration) : nil)
        default:
            throw GenerationRequestError.gate("This saved request has no supported pricing input.")
        }
        return GenerationPricingInput(
            modelId: payload.target.modelId,
            modality: payload.operation == "upscale" ? .upscale : (payload.operation == "music" ? .music
                : (payload.modality == "image" ? .image : (payload.modality == "audio" ? .audio : .video))),
            durationSeconds: duration,
            outputCount: payload.outputCount,
            resolution: resolution,
            quality: quality,
            promptCharacterCount: payload.prompt.count,
            promptUTF8ByteCount: payload.prompt.utf8.count,
            generateAudio: generateAudio,
            referenceCount: parameters.referenceSlots.count,
            prompt: payload.prompt
        )
    }

    func restoreParameters() throws -> PreparedProviderParameters {
        struct Parameters: Decodable {
            let kind: String
            let prompt: String?
            let aspectRatio: String?
            let resolution: String?
            let quality: String?
            let imageURLs: [String]?
            let numImages: Int?
            let maskURL: String?
            let background: String?
            let outputFormat: String?
            let outputCompression: Int?
            let duration: VideoDuration?
            let sourceVideoURL: String?
            let startFrameURL: String?
            let endFrameURL: String?
            let referenceImageURLs: [String]?
            let referenceVideoURLs: [String]?
            let referenceAudioURLs: [String]?
            let generateAudio: Bool?
            let voice: String?
            let lyrics: String?
            let styleInstructions: String?
            let instrumental: Bool?
            let durationSeconds: Int?
            let videoURL: String?
            let voiceStability: Double?
            let sourceURL: String?
            let targetResolution: String?
            let scaleFactor: Int?
        }
        try validate()
        let data = Data(payload.requestParametersJSON.utf8)
        let saved = try JSONDecoder().decode(Parameters.self, from: data)
        let parameters: BackendGenerationParams
        let prompt = saved.prompt ?? ""
        guard saved.kind == "upscale" ? (saved.prompt == nil && payload.operation == "upscale" && payload.prompt.isEmpty)
            : (saved.prompt != nil && payload.operation != "upscale") else {
            throw GenerationRequestError.gate("The saved operation does not match its reviewed parameters.")
        }
        switch saved.kind {
        case "image":
            guard let aspectRatio = saved.aspectRatio, let count = saved.numImages, count == payload.outputCount, payload.modality == "image" else {
                throw GenerationRequestError.gate("The saved image output count is invalid.")
            }
            parameters = .image(.init(prompt: prompt, aspectRatio: aspectRatio, resolution: saved.resolution,
                quality: saved.quality, imageURLs: saved.imageURLs ?? [], numImages: count,
                maskURL: saved.maskURL, background: saved.background, outputFormat: saved.outputFormat,
                outputCompression: saved.outputCompression))

        case "video":
            guard let aspectRatio = saved.aspectRatio, let duration = saved.duration, let audio = saved.generateAudio,
                  payload.modality == "video", payload.outputCount == 1 else {
                throw GenerationRequestError.gate("The saved video request is incomplete.")
            }
            parameters = .video(.init(prompt: prompt, duration: duration, aspectRatio: aspectRatio,
                resolution: saved.resolution, sourceVideoURL: saved.sourceVideoURL,
                startFrameURL: saved.startFrameURL, endFrameURL: saved.endFrameURL,
                referenceImageURLs: saved.referenceImageURLs ?? [], referenceVideoURLs: saved.referenceVideoURLs ?? [],
                referenceAudioURLs: saved.referenceAudioURLs ?? [], generateAudio: audio))
        case "audio":
            guard payload.modality == "audio", payload.outputCount == 1, let instrumental = saved.instrumental else {
                throw GenerationRequestError.gate("The saved audio request is incomplete.")
            }
            parameters = .audio(.init(prompt: prompt, voice: saved.voice, lyrics: saved.lyrics,
                styleInstructions: saved.styleInstructions, instrumental: instrumental,
                durationSeconds: saved.durationSeconds, videoURL: saved.videoURL,
                voiceStability: saved.voiceStability))
        case "upscale":
            guard ["image", "video"].contains(payload.modality), payload.outputCount == 1,
                  let sourceURL = saved.sourceURL, let duration = saved.durationSeconds, duration > 0 else {
                throw GenerationRequestError.gate("The saved upscale request is incomplete.")
            }
            parameters = .upscale(.init(sourceURL: sourceURL, durationSeconds: duration,
                targetResolution: saved.targetResolution, scaleFactor: saved.scaleFactor))
        default: throw GenerationRequestError.gate("This saved request has no supported generation operation.")
        }
        guard try Self.canonicalData(parameters) == data, prompt == payload.prompt else {
            throw GenerationRequestError.gate("The saved provider parameters cannot be restored without changing the request.")
        }
        let slots = payload.references.enumerated().map { "ngv-input://\($0.offset)/\($0.element.submittedSHA256)" }
        return try PreparedProviderParameters(parameters: parameters, referenceSlots: slots)
    }

    func restorePlacement() throws -> GenerationRequest.Placement {
        let destination = payload.destination
        switch destination.kind {
        case "media_library": return .mediaLibrary(folderId: destination.folderID)
        case "timeline":
            guard let start = destination.startFrame, start >= 0,
                  let span = destination.durationSeconds, span.isFinite, span > 0 else {
                throw GenerationRequestError.gate("The saved timeline destination is invalid.")
            }
            return .timelineAt(startFrame: start, spanSeconds: span, actionName: nil)
        case "replace_clip":
            guard let id = destination.clipID, let reset = destination.resetTrim else {
                throw GenerationRequestError.gate("The saved replacement destination is invalid.")
            }
            return .replaceClip(id: id, resetTrim: reset)
        default: throw GenerationRequestError.gate("The saved generation destination is unknown.")
        }
    }
}

extension GenerationController {
    static func restoreApprovedBatchItem(_ authorization: GenerationBatchAuthorization,
                                         editor: EditorViewModel) async throws -> PreparedGeneration {
        let coordinator = editor.generationBatchCoordinator
        await coordinator.modelCatalog.awaitIndex { coordinator.providerActivation() }
        guard let home = editor.workingRoot else { throw GenerationRequestError.storage("Open the batch project before resuming generation.") }
        let stored = try GenerationBatchStore.load(id: authorization.batchID, home: home)
        guard let item = stored.batch.payload.items.first(where: { $0.id == authorization.itemID }) else {
            throw GenerationRequestError.gate("This item is not part of the approved batch.")
        }
        let package = item.package
        try authorization.requireQueued(package: package, editor: editor, bible: try await authorization.confirmedBible(editor: editor))
        try await package.requireCurrentContext(editor: editor)
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        let parameters = try package.restoreParameters()
        let snapshot = try await GenerationPackageInputs.restore(package: package, editor: editor)
        let references = try GenerationPackageInputs.resolveReferences(package: package, editor: editor)
        let input = package.payload.generationInput
        let submission: GenerationRequest.Submission
        let prepared: PreparedSubmission
        let modality: GenerationRequest.Modality
        switch parameters.parameters {
        case .image:
            let value = ImageGenerationSubmission(genInput: input, references: references, name: item.purpose,
                numImages: package.payload.outputCount, folderId: package.payload.destination.folderID,
                buildParams: { _ in parameters.parameters })
            submission = .image { _ in value }
            prepared = .image(value, parameters)
            modality = .image
        case .video:
            guard let capabilities = package.payload.target.binding?.resolvedVideoCapabilities else {
                throw GenerationRequestError.gate("The approved video route has no exact capability contract.")
            }
            let value = VideoGenerationSubmission(genInput: input, placeholderDuration: Double(max(1, input.duration)),
                references: references, trimmedSourceOverride: nil, name: item.purpose, folderId: package.payload.destination.folderID,
                buildParams: { _ in parameters.parameters }, snapshotRefs: nil, preprocessRef: nil,
                resolvedVideoCapabilities: capabilities)
            submission = .video { _ in value }
            prepared = .video(value, parameters)
            modality = .video
        case .audio(let params):
            guard let model = editor.generationBatchCoordinator.modelCatalog.audio.first(where: { $0.id == package.payload.target.modelId }) else {
                throw GenerationRequestError.gate("The approved audio model is no longer in the current catalog. This item cannot switch models automatically.")
            }
            if let error = model.validate(params: params) { throw GenerationRequestError.optionsInvalid(error) }
            guard references.isEmpty || (references.count == 1 && references[0].type == .video && model.inputs.contains(.video)) else {
                throw GenerationRequestError.gate("The current audio model no longer accepts the approved source references.")
            }
            let value = AudioGenerationSubmission(genInput: input, model: model, params: params,
                placeholderDuration: AudioGenerationSubmission.placeholderDuration(model: model, params: params),
                name: item.purpose, folderId: package.payload.destination.folderID,
                references: references, trimmedSourceOverride: nil, preprocessRef: nil)
            submission = .audio { _ in value }
            prepared = .audio(value, parameters)
            modality = package.payload.operation == "music" ? .music : .audio
        case .upscale(let params):
            guard let source = references.first, references.count == 1, source.type.rawValue == package.payload.modality else {
                throw GenerationRequestError.gate("The approved upscale source is unavailable or changed its media type.")
            }
            let value = UpscaleGenerationSubmission(genInput: input, source: source, trimmedSource: nil,
                placeholderDuration: source.type == .image ? Defaults.imageDurationSeconds
                    : (input.sourceRange?.trim?.durationSeconds ?? source.duration),
                name: item.purpose, folderID: package.payload.destination.folderID,
                targetResolution: params.targetResolution, scaleFactor: params.scaleFactor)
            submission = .preparedUpscale(value)
            prepared = .preparedUpscale(value, parameters)
            modality = .upscale
        default: throw GenerationRequestError.gate("This batch item has no supported saved generation operation.")
        }
        let request = GenerationRequest(modality: modality, modelId: package.payload.target.modelId,
            intent: package.payload.intent, aspectRatio: input.aspectRatio, durationSeconds: Double(input.duration),
            placement: try package.restorePlacement(), origin: .panel, target: package.payload.target, submission: submission)
        let generation = PreparedGeneration(request: request, submission: prepared, target: package.payload.target,
            compiledPrompt: package.payload.prompt, notes: [], home: home, scope: scope,
            binding: package.payload.binding, compilerInputsSHA256: package.payload.compilerInputsSHA256,
            destination: package.payload.destination, recipe: package.payload.recipe, repairPlanID: package.payload.repairPlanID,
            references: snapshot, preflight: nil,
            replacementTarget: package.payload.destination.clipID.map {
                .init(clipID: $0, resetTrim: package.payload.destination.resetTrim ?? false, editor: editor)
            })
        try await package.requireCurrentContext(editor: editor)
        let bible = try await authorization.confirmedBible(editor: editor)
        try scope.requireCurrent(editor: editor)
        try generation.attachReview(package)
        try generation.attachBatch(authorization, editor: editor, bible: bible)
        return generation
    }
}
