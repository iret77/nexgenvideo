import Foundation
import Testing
@testable import NexGenEngine
@testable import NexGenVideo

private enum FalSchemaRoutingFixtureError: Error {
    case missingProof
    case missingCapabilities
}

@Suite("Pipeline fal schema envelope")
struct PipelineFalSchemaEnvelopeTests {
    @MainActor
    @Test("MiniMax H3 reference envelope sends its integer duration under its own reference keys")
    func minimaxReferenceEnvelopeUsesSchemaKeys() throws {
        let modelID = "minimax/h3/reference-to-video"
        let model = try FalSchemaRoutingFixtures.schemaModel("minimax_h3_reference-to-video")
        let genInput = PipelineProductionRoutingTests.generationInput(
            requirement: FalSchemaRoutingFixtures.requirement(seconds: 8, resolution: "2K"),
            modelID: modelID
        )
        let params = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(8), aspectRatio: "16:9", resolution: "2K",
            referenceImageURLs: ["https://fal.media/i1.png"],
            referenceVideoURLs: ["https://fal.media/v1.mp4"],
            generateAudio: false
        )
        let schemaBody: [String: Any] = [
            "prompt": "Compiled prompt.",
            "duration": 8,
            "aspect_ratio": "16:9",
            "resolution": "2K",
            "reference_image_urls": ["https://fal.media/i1.png"],
            "reference_video_urls": ["https://fal.media/v1.mp4"],
        ]
        try FalSchemaRoutingFixtures.validate(genInput, params, schemaBody, model)
        try FalSchemaRoutingFixtures.validate(genInput, params, FalInputBuilder.videoInput(params, model: model), model)

        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["duration"] = "8" },
            { $0["duration"] = 9 },
            { body in
                let moved = body.removeValue(forKey: "reference_image_urls")
                body["image_urls"] = moved
            },
            { body in
                let moved = body.removeValue(forKey: "reference_video_urls")
                body["video_urls"] = moved
            },
            { $0["generate_audio"] = false },
            { $0["resolution"] = "2k" },
        ]
        for mutate in mutations {
            var changed = schemaBody
            mutate(&changed)
            #expect(throws: PipelineProductionRoutingError.self) {
                try FalSchemaRoutingFixtures.validate(genInput, params, changed, model)
            }
        }
    }

    @MainActor
    @Test("Veo first-last-frame envelope binds both frames to their schema keys and requires the last frame")
    func veoFirstLastFrameEnvelopeRequiresItsLastFrame() throws {
        let modelID = "fal-ai/veo3.1/first-last-frame-to-video"
        let model = try FalSchemaRoutingFixtures.schemaModel("fal-ai_veo3.1_first-last-frame-to-video")
        let genInput = PipelineProductionRoutingTests.generationInput(
            requirement: FalSchemaRoutingFixtures.requirement(
                firstFrame: true, lastFrame: true, seconds: 8, resolution: "720p", audio: true
            ),
            modelID: modelID
        )
        let first = "https://fal.media/first.png"
        let last = "https://fal.media/last.png"
        let params = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(8), aspectRatio: "16:9", resolution: "720p",
            startFrameURL: first, endFrameURL: last, generateAudio: true
        )
        let schemaBody: [String: Any] = [
            "prompt": "Compiled prompt.",
            "duration": "8s",
            "aspect_ratio": "16:9",
            "resolution": "720p",
            "generate_audio": true,
            "first_frame_url": first,
            "last_frame_url": last,
        ]
        try FalSchemaRoutingFixtures.validate(genInput, params, schemaBody, model)
        try FalSchemaRoutingFixtures.validate(genInput, params, FalInputBuilder.videoInput(params, model: model), model)

        let mutations: [(inout [String: Any]) -> Void] = [
            { body in
                body.removeValue(forKey: "first_frame_url")
                body.removeValue(forKey: "last_frame_url")
                body["image_url"] = first
                body["end_image_url"] = last
            },
            { body in
                body["first_frame_url"] = last
                body["last_frame_url"] = first
            },
            { $0["duration"] = "8" },
            { $0["generate_audio"] = false },
        ]
        for mutate in mutations {
            var changed = schemaBody
            mutate(&changed)
            #expect(throws: PipelineProductionRoutingError.self) {
                try FalSchemaRoutingFixtures.validate(genInput, params, changed, model)
            }
        }

        let startOnly = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(8), aspectRatio: "16:9", resolution: "720p",
            startFrameURL: first, generateAudio: true
        )
        var withoutLast = schemaBody
        withoutLast.removeValue(forKey: "last_frame_url")
        #expect(throws: PipelineProductionRoutingError.publicationInvalid(
            "fal-ai/veo3.1/first-last-frame-to-video requires last_frame_url."
        )) {
            try FalSchemaRoutingFixtures.validate(genInput, startOnly, withoutLast, model)
        }
    }

    @MainActor
    @Test("Seedance reference envelope keeps every reference array exact and never truncates")
    func seedanceReferenceEnvelopeKeepsReferenceArraysExact() throws {
        let modelID = "bytedance/seedance-2.0/fast/reference-to-video"
        let model = try FalSchemaRoutingFixtures.schemaModel("bytedance_seedance-2.0_fast_reference-to-video")
        let genInput = PipelineProductionRoutingTests.generationInput(
            requirement: FalSchemaRoutingFixtures.requirement(seconds: 5, resolution: "720p", audio: true),
            modelID: modelID
        )
        let params = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(5), aspectRatio: "16:9", resolution: "720p",
            referenceImageURLs: ["i1", "i2"], referenceVideoURLs: ["v1"], referenceAudioURLs: ["a1"],
            generateAudio: true
        )
        let schemaBody: [String: Any] = [
            "prompt": "Compiled prompt.",
            "duration": "5",
            "aspect_ratio": "16:9",
            "resolution": "720p",
            "generate_audio": true,
            "image_urls": ["i1", "i2"],
            "video_urls": ["v1"],
            "audio_urls": ["a1"],
        ]
        try FalSchemaRoutingFixtures.validate(genInput, params, schemaBody, model)
        try FalSchemaRoutingFixtures.validate(genInput, params, FalInputBuilder.videoInput(params, model: model), model)

        let mutations: [(inout [String: Any]) -> Void] = [
            { $0["image_urls"] = ["i2", "i1"] },
            { $0["image_urls"] = ["i1"] },
            { _ = $0.removeValue(forKey: "audio_urls") },
            { $0["image_url"] = "i1" },
            { $0["duration"] = 5 },
        ]
        for mutate in mutations {
            var changed = schemaBody
            mutate(&changed)
            #expect(throws: PipelineProductionRoutingError.self) {
                try FalSchemaRoutingFixtures.validate(genInput, params, changed, model)
            }
        }

        let tooManyVideos = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(5), aspectRatio: "16:9", resolution: "720p",
            referenceVideoURLs: ["v1", "v2", "v3", "v4"], generateAudio: true
        )
        #expect(throws: PipelineProductionRoutingError.self) {
            try FalSchemaRoutingFixtures.validate(
                genInput, tooManyVideos, FalInputBuilder.videoInput(tooManyVideos, model: model), model
            )
        }
    }

    @MainActor
    @Test("frame continuation sends the predecessor frame only under the schema's start-frame key")
    func frameContinuationBindsTheSchemaStartKey() throws {
        let response = try FalEndpointContract.parseFindResponse(
            FalEndpointSchemaFixtures.data("schema-minimax_h3_image-to-video")
        )
        let model = try FalModel.schemaModel(from: try #require(response.contracts.first)).get()
        var genInput = PipelineProductionRoutingTests.generationInput(
            requirement: FalSchemaRoutingFixtures.requirement(
                firstFrame: true, seconds: 6, resolution: "2K", aspectRatio: nil
            ),
            modelID: "minimax/h3/image-to-video"
        )
        genInput.aspectRatio = ""
        let frame = "https://fal.media/predecessor-last.png"
        let params = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(6), aspectRatio: "", resolution: "2K",
            startFrameURL: frame, generateAudio: false
        )
        let schemaBody: [String: Any] = [
            "prompt": "Compiled prompt.",
            "duration": 6,
            "resolution": "2K",
            "image_url": frame,
        ]
        try FalSchemaRoutingFixtures.validate(genInput, params, schemaBody, model)

        let mutations: [(inout [String: Any]) -> Void] = [
            { body in
                body.removeValue(forKey: "image_url")
                body["start_image_url"] = frame
            },
            { body in
                body.removeValue(forKey: "image_url")
                body["image_urls"] = [frame]
            },
            { _ = $0.removeValue(forKey: "image_url") },
        ]
        for mutate in mutations {
            var changed = schemaBody
            mutate(&changed)
            #expect(throws: PipelineProductionRoutingError.self) {
                try FalSchemaRoutingFixtures.validate(genInput, params, changed, model)
            }
        }
    }

    @MainActor
    @Test("native extension sends the predecessor video only to a forward-extension endpoint")
    func nativeExtensionBindsTheSchemaSourceKey() throws {
        let modelID = "fixture/video/extend"
        let model = try FalModel.schemaModel(from: FalSchemaRoutingFixtures.sourceVideoContract(modelID)).get()
        let capabilities = try FalSchemaRoutingFixtures.capabilities(model)
        #expect(capabilities.inputPolicy.sourceOperation == .extendForward)
        let requirement = FalSchemaRoutingFixtures.requirement(sourceVideo: "asset-predecessor", seconds: 5)
        let routed = PipelineProductionRoutingTests.generationInput(requirement: requirement, modelID: modelID)
        let genInput = try FalSchemaRoutingFixtures.replacingCapabilities(routed, with: capabilities)
        let video = "https://fal.media/predecessor.mp4"
        let params = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(5), aspectRatio: "16:9", resolution: nil,
            sourceVideoURL: video, generateAudio: false
        )
        let schemaBody: [String: Any] = [
            "prompt": "Compiled prompt.",
            "duration": 5,
            "aspect_ratio": "16:9",
            "video_url": video,
        ]
        try FalSchemaRoutingFixtures.validate(genInput, params, schemaBody, model)

        #expect(throws: PipelineProductionRoutingError.self) {
            try FalSchemaRoutingFixtures.validate(routed, params, schemaBody, model)
        }
        var asReference = schemaBody
        asReference.removeValue(forKey: "video_url")
        asReference["video_urls"] = [video]
        #expect(throws: PipelineProductionRoutingError.self) {
            try FalSchemaRoutingFixtures.validate(genInput, params, asReference, model)
        }
    }

    @MainActor
    @Test("curated fal models keep their legacy envelope encoding")
    func curatedEnvelopeIsUnchanged() throws {
        let modelID = "fal-ai/veo3"
        let model = try #require(FalModelRegistry.model(for: modelID))
        try #require(model.schemaDialect == nil)
        let genInput = PipelineProductionRoutingTests.generationInput(
            requirement: FalSchemaRoutingFixtures.requirement(seconds: 6, resolution: "720p", audio: true),
            modelID: modelID
        )
        let params = VideoGenerationParams(
            prompt: "Compiled prompt.", duration: .seconds(6), aspectRatio: "16:9", resolution: "720p",
            generateAudio: true
        )
        let legacyBody: [String: Any] = [
            "prompt": "Compiled prompt.",
            "duration": "6s",
            "aspect_ratio": "16:9",
            "resolution": "720p",
            "generate_audio": true,
        ]
        try FalSchemaRoutingFixtures.validate(genInput, params, legacyBody, model)
        try FalSchemaRoutingFixtures.validate(genInput, params, FalInputBuilder.videoInput(params, model: model), model)
        var integerDuration = legacyBody
        integerDuration["duration"] = 6
        #expect(throws: PipelineProductionRoutingError.self) {
            try FalSchemaRoutingFixtures.validate(genInput, params, integerDuration, model)
        }
    }
}

@Suite("Pipeline fal schema route compatibility")
struct PipelineFalSchemaRouteCompatibilityTests {
    @Test("a first-last-frame model is incompatible with a shot that plans no last frame")
    func requiredLastFrameMakesRouteIncompatible() throws {
        let model = try FalSchemaRoutingFixtures.schemaModel("fal-ai_veo3.1_first-last-frame-to-video")
        let dialect = try #require(model.schemaDialect)
        let policy = try FalSchemaRoutingFixtures.capabilities(model).inputPolicy
        let continuation = FalSchemaRoutingFixtures.requirement(
            firstFrame: true, seconds: 8, resolution: "720p", audio: true
        )
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(start: 1), inputPolicy: policy, requirement: continuation
        ) == "fal-ai/veo3.1/first-last-frame-to-video requires a last frame in last_frame_url, but this shot plans none.")
        let interpolation = FalSchemaRoutingFixtures.requirement(
            firstFrame: true, lastFrame: true, seconds: 8, resolution: "720p", audio: true
        )
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(start: 1, end: 1), inputPolicy: policy,
            requirement: interpolation
        ) == nil)
    }

    @Test("a required start frame cannot be satisfied by nothing or by an ordinary reference")
    func requiredStartFrameMakesRouteIncompatible() throws {
        let model = try FalSchemaRoutingFixtures.schemaModel("fal-ai_kling-video_v3_pro_image-to-video")
        let dialect = try #require(model.schemaDialect)
        let policy = try FalSchemaRoutingFixtures.capabilities(model).inputPolicy
        let requirement = FalSchemaRoutingFixtures.requirement(aspectRatio: nil, audio: true)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(), inputPolicy: policy, requirement: requirement
        ) == "fal-ai/kling-video/v3/pro/image-to-video requires a start frame in start_image_url, but this shot plans none.")
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(image: 1), inputPolicy: policy, requirement: requirement
        ) != nil)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(start: 1), inputPolicy: policy, requirement: requirement
        ) == nil)
    }

    @Test("a reference-only model never receives a continuation frame as a reference")
    func referenceModelRejectsAStartFrame() throws {
        let model = try FalSchemaRoutingFixtures.schemaModel("bytedance_seedance-2.0_fast_reference-to-video")
        let dialect = try #require(model.schemaDialect)
        let policy = try FalSchemaRoutingFixtures.capabilities(model).inputPolicy
        let requirement = FalSchemaRoutingFixtures.requirement(firstFrame: true, resolution: "720p", audio: true)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(start: 1), inputPolicy: policy, requirement: requirement
        ) == "bytedance/seedance-2.0/fast/reference-to-video has no start frame input, so this shot's planned start frame cannot be sent.")
        let references = FalSchemaRoutingFixtures.requirement(resolution: "720p", audio: true)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(image: 9, video: 3, audio: 3), inputPolicy: policy,
            requirement: references
        ) == nil)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            dialect, inputs: ProviderAdapterInputCounts(image: 10), inputPolicy: policy, requirement: references
        ) == "bytedance/seedance-2.0/fast/reference-to-video accepts at most 9 reference images in image_urls; this shot plans 10.")
    }

    @Test("required output fields need a schema input that accepts the routed value")
    func outputFieldsNeedSchemaInputs() throws {
        let reference = try FalSchemaRoutingFixtures.schemaModel("minimax_h3_reference-to-video")
        let referenceDialect = try #require(reference.schemaDialect)
        let referencePolicy = try FalSchemaRoutingFixtures.capabilities(reference).inputPolicy
        #expect(PipelineFalSchemaRouting.routeDeficit(
            referenceDialect, inputs: ProviderAdapterInputCounts(image: 1), inputPolicy: referencePolicy,
            requirement: FalSchemaRoutingFixtures.requirement(resolution: "2K", audio: true)
        ) == "minimax/h3/reference-to-video has no native-audio input for the required output audio.")
        #expect(PipelineFalSchemaRouting.routeDeficit(
            referenceDialect, inputs: ProviderAdapterInputCounts(image: 1), inputPolicy: referencePolicy,
            requirement: FalSchemaRoutingFixtures.requirement(resolution: "1080p")
        ) == "minimax/h3/reference-to-video does not accept resolution 1080p in resolution.")
        #expect(PipelineFalSchemaRouting.routeDeficit(
            referenceDialect, inputs: ProviderAdapterInputCounts(image: 1), inputPolicy: referencePolicy,
            requirement: FalSchemaRoutingFixtures.requirement(resolution: "2K")
        ) == nil)

        let response = try FalEndpointContract.parseFindResponse(
            FalEndpointSchemaFixtures.data("schema-minimax_h3_image-to-video")
        )
        let image = try FalModel.schemaModel(from: try #require(response.contracts.first)).get()
        let imageDialect = try #require(image.schemaDialect)
        let imagePolicy = try FalSchemaRoutingFixtures.capabilities(image).inputPolicy
        #expect(PipelineFalSchemaRouting.routeDeficit(
            imageDialect, inputs: ProviderAdapterInputCounts(start: 1), inputPolicy: imagePolicy,
            requirement: FalSchemaRoutingFixtures.requirement(firstFrame: true, resolution: "2K")
        ) == "minimax/h3/image-to-video has no aspect-ratio input for the required aspect ratio 16:9.")
    }

    @Test("a source video is bound only to a forward-extension endpoint, never replaced by a frame")
    func sourceVideoNeedsAForwardExtensionEndpoint() throws {
        let extend = try FalModel.schemaModel(
            from: FalSchemaRoutingFixtures.sourceVideoContract("fixture/video/extend")
        ).get()
        let extendDialect = try #require(extend.schemaDialect)
        let extendPolicy = try FalSchemaRoutingFixtures.capabilities(extend).inputPolicy
        let requirement = FalSchemaRoutingFixtures.requirement(sourceVideo: "asset-predecessor", seconds: 5)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            extendDialect, inputs: ProviderAdapterInputCounts(source: 1), inputPolicy: extendPolicy,
            requirement: requirement
        ) == nil)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            extendDialect, inputs: ProviderAdapterInputCounts(start: 1), inputPolicy: extendPolicy,
            requirement: requirement
        ) == "fixture/video/extend requires a source video in video_url, but this shot plans none.")

        let edit = try FalModel.schemaModel(
            from: FalSchemaRoutingFixtures.sourceVideoContract("fixture/video/edit")
        ).get()
        let editDialect = try #require(edit.schemaDialect)
        let editPolicy = try FalSchemaRoutingFixtures.capabilities(edit).inputPolicy
        #expect(editPolicy.sourceOperation == .transform)
        #expect(PipelineFalSchemaRouting.routeDeficit(
            editDialect, inputs: ProviderAdapterInputCounts(source: 1), inputPolicy: editPolicy,
            requirement: requirement
        ) == "fixture/video/edit is a videoEdit endpoint; a source video is sent to fal only as a native forward extension (videoExtend).")
    }
}

enum FalSchemaRoutingFixtures {
    static func schemaModel(_ fixture: String) throws -> FalModel {
        try FalModel.schemaModel(from: FalEndpointSchemaFixtures.contract(fixture)).get()
    }

    static func capabilities(_ model: FalModel) throws -> ResolvedVideoOfferingCapabilitiesV1 {
        guard let capabilities = model.entry.offers?.first?.resolvedVideoCapabilities else {
            throw FalSchemaRoutingFixtureError.missingCapabilities
        }
        return capabilities
    }

    static func requirement(
        firstFrame: Bool = false,
        lastFrame: Bool = false,
        sourceVideo: String? = nil,
        seconds: Double = 5,
        resolution: String? = nil,
        aspectRatio: String? = "16:9",
        audio: Bool = false
    ) -> ProductionRequirementV1 {
        ProductionRequirementV1(
            modalityID: CapabilityModalityV1.video.rawValue,
            modeIDs: ["image-to-video"],
            visibleEntityCount: 1,
            requiresFirstFrame: firstFrame,
            requiresLastFrame: lastFrame,
            sourceVideoAssetID: sourceVideo,
            duration: .init(preferredSeconds: seconds, minimumSeconds: seconds, maximumSeconds: seconds),
            resolution: resolution,
            aspectRatio: aspectRatio,
            requiresOutputAudio: audio
        )
    }

    @MainActor
    static func validate(
        _ genInput: GenerationInput,
        _ params: VideoGenerationParams,
        _ input: [String: Any],
        _ model: FalModel
    ) throws {
        try PipelineProductionRouting.validateFalProviderEnvelope(
            genInput: genInput,
            params: params,
            input: input,
            model: model
        )
    }

    static func replacingCapabilities(
        _ input: GenerationInput,
        with capabilities: ResolvedVideoOfferingCapabilitiesV1
    ) throws -> GenerationInput {
        guard let proof = input.productionRouting else { throw FalSchemaRoutingFixtureError.missingProof }
        var replaced = input
        replaced.productionRouting = ProductionGenerationRoutingProofV1(
            projectID: proof.projectID,
            shotID: proof.shotID,
            modelID: proof.modelID,
            providerID: proof.providerID,
            transportID: proof.transportID,
            endpointID: proof.endpointID,
            modelParam: proof.modelParam,
            offeringID: proof.offeringID,
            requirement: proof.requirement,
            route: proof.route,
            referencePlan: proof.referencePlan,
            routeArtifactSHA256: proof.routeArtifactSHA256,
            requirementSHA256: proof.requirementSHA256,
            capabilitiesSHA256: proof.capabilitiesSHA256,
            routeSHA256: proof.routeSHA256,
            referencePlanSHA256: proof.referencePlanSHA256,
            orderedBindingsSHA256: proof.orderedBindingsSHA256,
            orderedBindings: proof.orderedBindings,
            offeringCapabilities: capabilities,
            offeringCapabilitiesSHA256: proof.offeringCapabilitiesSHA256
        )
        return replaced
    }

    static func sourceVideoContract(_ endpointID: String) -> FalEndpointContract {
        func property(
            _ type: FalSchemaValueType,
            enumValues: [String] = [],
            minimum: Double? = nil,
            maximum: Double? = nil
        ) -> FalSchemaProperty {
            FalSchemaProperty(
                types: [type], enumValues: enumValues, defaultValue: nil, minimum: minimum, maximum: maximum,
                itemType: nil, minItems: nil, maxItems: nil, nullable: false, objectPropertyNames: []
            )
        }
        return FalEndpointContract(
            endpointID: endpointID,
            metadata: FalEndpointContract.Metadata(
                displayName: endpointID, category: "video-to-video", groupKey: nil, groupLabel: nil,
                status: .active, retiresAt: nil, replacement: nil, releaseDate: nil, updatedAt: nil,
                tags: [], licenseType: nil, kind: nil
            ),
            input: FalInputSchema(
                properties: [
                    "prompt": property(.string),
                    "video_url": property(.string),
                    "duration": property(.integer, minimum: 1, maximum: 10),
                    "aspect_ratio": property(.string, enumValues: ["16:9", "9:16"]),
                ],
                required: ["prompt", "video_url"]
            ),
            output: .video(key: "video")
        )
    }
}
