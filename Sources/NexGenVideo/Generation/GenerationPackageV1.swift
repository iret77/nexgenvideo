import Foundation
import NexGenEngine

struct GenerationPackageV1: Codable, Sendable, Equatable {
    struct Destination: Codable, Sendable, Equatable {
        let kind: String
        let folderID: String?
        let clipID: String?
        let startFrame: Int?
        let durationSeconds: Double?
        let resetTrim: Bool?
        let timelineFPS: Int?
        let clipSHA256: String?
        var linkedSourcesSHA256: String? = nil

        @MainActor
        init(_ placement: GenerationRequest.Placement, editor: EditorViewModel) throws {
            switch placement {
            case .mediaLibrary(let folder):
                kind = "media_library"; folderID = folder; clipID = nil; startFrame = nil; durationSeconds = nil; resetTrim = nil
                timelineFPS = nil; clipSHA256 = nil
            case .timelineAt(let start, let span, _):
                kind = "timeline"; folderID = nil; clipID = nil; startFrame = start; durationSeconds = span; resetTrim = nil
                timelineFPS = editor.timeline.fps; clipSHA256 = nil
            case .replaceClip(let id, let reset):
                kind = "replace_clip"; folderID = nil; clipID = id; startFrame = nil; durationSeconds = nil; resetTrim = reset
                timelineFPS = editor.timeline.fps
                guard let clip = editor.clipFor(id: id) else { throw GenerationRequestError.optionsInvalid("The replacement clip is no longer available.") }
                clipSHA256 = FileDigest.sha256(of: try GenerationPackageV1.canonicalData(clip))
                linkedSourcesSHA256 = FileDigest.sha256(of: try GenerationPackageV1.canonicalData(
                    GenerationClipReplacement.Snapshot.targets(clipID: id, timeline: editor.timeline)))
            }
            try requireCurrent(editor: editor)
        }

        @MainActor
        func requireCurrent(editor: EditorViewModel) throws {
            if let folderID, editor.folder(id: folderID) == nil { throw GenerationRequestError.outdated("The destination folder changed. Prepare the request again.") }
            if let timelineFPS, timelineFPS != editor.timeline.fps { throw GenerationRequestError.outdated("The timeline frame rate changed. Prepare the request again.") }
            if let clipID {
                if let linkedSourcesSHA256 {
                    guard try FileDigest.sha256(of: GenerationPackageV1.canonicalData(
                        GenerationClipReplacement.Snapshot.targets(clipID: clipID, timeline: editor.timeline))) == linkedSourcesSHA256 else {
                        throw GenerationRequestError.outdated("The destination clip or linked sources changed. Prepare the replacement again.")
                    }
                }
                guard let clip = editor.clipFor(id: clipID), try FileDigest.sha256(of: GenerationPackageV1.canonicalData(clip)) == clipSHA256 else {
                    throw GenerationRequestError.outdated("The destination clip changed. Prepare the replacement again.")
                }
            }
        }
    }
    struct Payload: Codable, Sendable, Equatable {
        let target: ResolvedGenerationTarget
        let modality: String
        let operation: String
        let intent: String
        let prompt: String
        let promptRevisionID: String
        let generationInput: GenerationInput
        let binding: PromptBinding
        let compilerInputsSHA256: String
        let recipe: GenerationCompileRecipe?
        let repairPlanID: String?
        let destination: Destination
        let outputCount: Int
        let references: [GenerationReferenceReceipt]
        let referenceRoles: [String]
        let requestParametersJSON: String
        let routing: ProductionGenerationRoutingProofV1?
        let routeReceipt: GenerationRouteReceipt
        let estimate: GenerationMoney?
        let pricingFailure: GenerationPricingFailure?
        /// The Render Slate of an executed prompt (skill rule 11).
        var renderSlate: RenderSlateV1? = nil
        /// What a single image must show; another view or expectation is another request. A batch keeps it with its item.
        var imageRequestSHA256: String? = nil
    }
    let schema: String
    let id: String
    let renderID: String
    let payload: Payload

    private enum CodingKeys: String, CodingKey { case schema, id, renderID, payload }

    init(from decoder: Decoder) throws {
        self = try RoomyStack.run { try Self(verifying: decoder) }
    }

    func encode(to encoder: Encoder) throws {
        try RoomyStack.run {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(schema, forKey: .schema)
            try values.encode(id, forKey: .id)
            try values.encode(renderID, forKey: .renderID)
            try values.encode(payload, forKey: .payload)
        }
    }

    private init(verifying decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try values.decode(String.self, forKey: .schema)
        let id = try values.decode(String.self, forKey: .id)
        let renderID = try values.decode(String.self, forKey: .renderID)
        try self.init(payload: values.decode(Payload.self, forKey: .payload))
        guard self.schema == schema, self.id == id, self.renderID == renderID else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "The generation package hash does not match its payload."))
        }
    }

    init(payload: Payload) throws {
        guard payload.outputCount > 0, payload.outputCount <= 10,
              !payload.target.modelId.isEmpty, !payload.target.endpoint.isEmpty,
              payload.generationInput.model == payload.target.modelId, payload.generationInput.prompt == payload.prompt,
              payload.generationInput.referenceReceipts == payload.references,
              payload.referenceRoles.count == payload.references.count,
              (payload.binding.compilerInputsSHA256 ?? "none") == payload.compilerInputsSHA256,
              payload.routeReceipt == GenerationRouteReceipt(target: payload.target, checks: payload.routeReceipt.checks,
                capabilitySnapshot: payload.routing?.route.capabilitySnapshot),
              JSONSerialization.isValidJSONObject(try JSONSerialization.jsonObject(with: Data(payload.requestParametersJSON.utf8))) else {
            throw GenerationRequestError.optionsInvalid("The generation package has no executable request.")
        }
        guard payload.estimate == nil || payload.pricingFailure == nil else {
            throw GenerationRequestError.optionsInvalid("The package has conflicting pricing results.")
        }
        if let failure = payload.pricingFailure {
            guard !failure.endpoint.isEmpty,
                  !failure.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GenerationRequestError.optionsInvalid("The package has no valid pricing failure.")
            }
            switch failure.reason {
            case .exchangeRateUnavailable:
                guard failure.provider == nil else {
                    throw GenerationRequestError.optionsInvalid("The package has an invalid exchange-rate failure.")
                }
            case .unsupportedCombination, .priceQueryUnavailable:
                guard failure.provider == payload.target.provider,
                      failure.endpoint == payload.target.endpoint else {
                    throw GenerationRequestError.optionsInvalid("The pricing failure does not match the package route.")
                }
            }
        }
        if let slate = payload.renderSlate {
            guard (slate.medium == .video) == (payload.modality == "video") else {
                throw GenerationRequestError.optionsInvalid("The Render Slate does not match the package's medium.")
            }
            guard slate.lint?.styleExclusion == nil || Self.admitsKling4StyleExclusion(payload) else {
                throw GenerationRequestError.optionsInvalid(
                    "The Render Slate admits a style exclusion, which only a Kling 4.x prompt may carry."
                )
            }
            do {
                try slate.validate(prompt: payload.prompt)
            } catch {
                throw GenerationRequestError.optionsInvalid(error.localizedDescription)
            }
        }
        if let estimate = payload.estimate {
            guard estimate.eurAmount.isFinite, estimate.eurAmount >= 0, estimate.nativeAmount.isFinite,
                  estimate.nativeAmount >= 0, estimate.eurPerNativeUnit.isFinite, estimate.eurPerNativeUnit > 0,
                  estimate.nativeCurrency.count == 3, !estimate.pricingSource.isEmpty,
                  !estimate.exchangeRateSource.isEmpty, !estimate.exchangeRateDate.isEmpty else {
                throw GenerationRequestError.optionsInvalid("The package has no valid monetary estimate.")
            }
        }
        schema = "generation-package/v1"
        id = FileDigest.sha256(of: try Self.canonicalData(payload))
        let subject = payload.binding.shotId == "none" ? "asset" : payload.binding.shotId
        renderID = [subject, payload.target.modelId, payload.operation, String(id.prefix(12))].joined(separator: " / ")
        self.payload = payload
    }

    func validate() throws {
        let rebuilt = try Self(payload: payload)
        guard self == rebuilt else { throw GenerationRequestError.gate("The generation package changed after review.") }
    }

    func replacingPricing(
        estimate: GenerationMoney?,
        failure: GenerationPricingFailure?
    ) throws -> Self {
        try validate()
        return try Self(payload: .init(
            target: payload.target,
            modality: payload.modality,
            operation: payload.operation,
            intent: payload.intent,
            prompt: payload.prompt,
            promptRevisionID: payload.promptRevisionID,
            generationInput: payload.generationInput,
            binding: payload.binding,
            compilerInputsSHA256: payload.compilerInputsSHA256,
            recipe: payload.recipe,
            repairPlanID: payload.repairPlanID,
            destination: payload.destination,
            outputCount: payload.outputCount,
            references: payload.references,
            referenceRoles: payload.referenceRoles,
            requestParametersJSON: payload.requestParametersJSON,
            routing: payload.routing,
            routeReceipt: payload.routeReceipt,
            estimate: estimate,
            pricingFailure: failure,
            renderSlate: payload.renderSlate,
            imageRequestSHA256: payload.imageRequestSHA256
        ))
    }

    static func canonicalData<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try RoomyStack.run { try encoder.encode(value) }
    }

    static func requestJSON(parameters: PreparedProviderParameters, references: [GenerationReferenceReceipt]) throws -> String {
        let locations = references.enumerated().map { "ngv-input://\($0.offset)/\($0.element.submittedSHA256)" }
        let data = try canonicalData(parameters.bind(locations))
        guard let text = String(data: data, encoding: .utf8) else { throw GenerationRequestError.optionsInvalid("The generation request cannot be encoded.") }
        return text
    }

    static func referenceRoles(parameters: PreparedProviderParameters) -> [String] {
        parameters.referenceSlots.map { slot in
            switch parameters.parameters {
            case .image(let image): return image.maskURL == slot ? "image_mask" : "image_reference"
            case .audio: return "source_video"
            case .upscale: return "source"

            case .video(let video):
                if video.sourceVideoURL == slot { return "source_video" }
                if video.startFrameURL == slot { return "start_frame" }
                if video.endFrameURL == slot { return "end_frame" }
                if video.referenceImageURLs.contains(slot) { return "image_reference" }
                if video.referenceVideoURLs.contains(slot) { return "video_reference" }
                return "audio_reference"
            default: return "reference"
            }
        }
    }

    static func normalized(_ input: GenerationInput) -> GenerationInput {
        var value = input
        value.createdAt = nil; value.spendTransactionId = nil; value.generationPackageID = nil
        value.imageURLs = nil; value.referenceImageURLs = nil; value.referenceVideoURLs = nil; value.referenceAudioURLs = nil
        value.imageMaskURL = nil
        return value
    }

    func requireRequest(input: GenerationInput, target: ResolvedGenerationTarget,
                        parameters: PreparedProviderParameters, references: [GenerationReferenceReceipt]) throws {
        try validate()
        guard target == payload.target, Self.normalized(input) == payload.generationInput,
              references == payload.references,
              try Self.requestJSON(parameters: parameters, references: references) == payload.requestParametersJSON else {
            throw GenerationRequestError.gate("The provider request differs from its reviewed generation package.")
        }
    }

    @MainActor
    func requireCurrentContext(editor: EditorViewModel) async throws {
        let modality: PromptComposer.Modality
        switch payload.operation == "upscale" ? "image" : (payload.operation == "music" ? "music" : payload.modality) {
        case "image": modality = .image
        case "video": modality = .video
        case "audio": modality = .audio
        case "music": modality = .music
        default: throw GenerationRequestError.gate("The generation package has an unsupported modality.")
        }
        let home = editor.workingRoot
        // A reviewed package runs only while its project still names a known knowledge revision.
        _ = try PromptComposer.knowledgeRevision(projectDir: home)
        guard try await PromptCompiler.currentBinding(
            editor: editor,
            shotId: payload.binding.shotId,
            modality: modality,
            modelId: payload.target.modelId, frameRole: payload.binding.frameRole
        ).matchesCurrentState(of: payload.binding),
              try await PromptComposer.inputFingerprint(projectDir: home) == payload.compilerInputsSHA256,
              editor.workingRoot == home else {
            throw GenerationRequestError.outdated("The project direction changed after generation review. Prepare and review the request again.")
        }
        if let receipt = payload.generationInput.storyboardCompileReceipt {
            try PipelineStoryboardSketchGeneration.requireCurrentRequest(path: receipt, plan: payload.generationInput.frameReferencePlan,
                editor: editor)
        }
        if let source = payload.generationInput.frameUpscaleSource {
            guard let root = home.flatMap({ DataRootResolver.dataRoot(of: $0) }) else { throw GenerationRequestError.gate("The project of this frame is not open.") }
            try PipelineProductionFrameUpscale.requireCurrent(source, references: payload.references, dataRoot: root)
        }
        try payload.destination.requireCurrent(editor: editor)
        try Task.checkCancellation()
    }

    static func load(id: String, home: URL) throws -> Self {
        guard id.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw GenerationRequestError.gate("Invalid generation package identity.")
        }
        let file = try ProjectLocalFile.resolve("generation-packages/\(id).json", dataRoot: home)
        let bytes = try Data(contentsOf: file)
        let package = try JSONDecoder().decode(Self.self, from: bytes)
        guard package.id == id, try Self.canonicalData(package) == bytes else {
            throw GenerationRequestError.gate("The immutable generation package changed. Restore its recorded bytes.")
        }
        return package
    }

    @MainActor
    func persist(editor: EditorViewModel) throws {
        try validate()
        guard let home = editor.workingRoot else { return }
        let scope = try GenerationProjectMutationScope(projectHome: home, editor: editor)
        try scope.requireCurrent(editor: editor)
        if let key = editor.openWorkingCopyKey { try ProjectWorkingCopy.markDirty(key: key) }
        let directory: URL
        do {
            directory = try ProjectLocalFile.ensureDirectory(
                "generation-packages",
                dataRoot: home
            )
        } catch {
            throw GenerationRequestError.storage(
                "Generation package storage is not a safe project-local directory."
            )
        }
        let file = directory.appendingPathComponent(id + ".json")
        let bytes = try Self.canonicalData(self)
        if FileManager.default.fileExists(atPath: file.path) {
            guard try Data(contentsOf: ProjectLocalFile.resolve("generation-packages/\(id).json", dataRoot: home)) == bytes else {
                throw GenerationRequestError.storage("An immutable generation package has different bytes.")
            }
        } else { try bytes.write(to: file, options: .atomic) }
    }
}
