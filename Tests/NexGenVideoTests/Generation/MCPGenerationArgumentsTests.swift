import Foundation
import Testing
import MCP

@testable import NexGenVideo

@Suite("MCP generation argument mapping")
struct MCPGenerationArgumentsTests {
    @Test func upscaleTargetAndFactorMapThroughProviderSchema() throws {
        let schema: Value = .object([
            "properties": .object([
                "source_url": .object(["type": .string("string")]),
                "resolution": .object(["type": .string("string")]),
                "scale_factor": .object(["type": .string("integer")]),
            ]),
            "required": .array([
                .string("source_url"),
                .string("resolution"),
                .string("scale_factor"),
            ]),
        ])
        let params = BackendGenerationParams.upscale(UpscaleGenerationParams(
            sourceURL: "media-1",
            durationSeconds: 12,
            targetResolution: "8K",
            scaleFactor: 4
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: nil,
            schema: schema
        )

        #expect(arguments["source_url"] == .string("media-1"))
        #expect(arguments["resolution"] == .string("8K"))
        #expect(arguments["scale_factor"] == .int(4))
    }

    @Test func higgsfieldNestedParamsReceiveCompiledRequest() throws {
        let schema: Value = .object([
            "type": .string("object"),
            "properties": .object([
                "params": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "model": .object(["type": .string("string")]),
                        "prompt": .object(["type": .string("string")]),
                        "aspect_ratio": .object(["type": .string("string")]),
                        "num_images": .object(["type": .string("integer")]),
                    ]),
                    "required": .array([.string("model"), .string("prompt")]),
                ]),
            ]),
            "required": .array([.string("params")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled lighting anchor",
            aspectRatio: "9:16",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "nano_banana_pro",
            schema: schema
        )

        guard case .object(let nested)? = arguments["params"] else {
            Issue.record("Expected nested params object")
            return
        }
        #expect(arguments["prompt"] == nil)
        #expect(nested["model"] == .string("nano_banana_pro"))
        #expect(nested["prompt"] == .string("compiled lighting anchor"))
        #expect(nested["aspect_ratio"] == .string("9:16"))
        #expect(nested["num_images"] == .int(1))
    }

    @Test func topLevelSchemaKeepsTopLevelArguments() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "wait": .object(["type": .string("boolean")]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "image-model",
            schema: schema
        )

        #expect(arguments["model"] == .string("image-model"))
        #expect(arguments["prompt"] == .string("compiled prompt"))
        #expect(arguments["wait"] == .bool(true))
    }

    @Test func jobSetTypeReceivesTheSelectedModel() throws {
        let schema: Value = .object([
            "properties": .object([
                "job_set_type": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
            ]),
            "required": .array([
                .string("job_set_type"),
                .string("prompt"),
            ]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "9:16",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "gpt_image_2",
            schema: schema
        )

        #expect(arguments["job_set_type"] == .string("gpt_image_2"))
        #expect(arguments["prompt"] == .string("compiled prompt"))
    }

    @Test func jobTypeReceivesTheSelectedModel() throws {
        let schema: Value = .object([
            "properties": .object([
                "job_type": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
            ]),
            "required": .array([
                .string("job_type"),
                .string("prompt"),
            ]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "9:16",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "nano_banana_pro",
            schema: schema
        )

        #expect(arguments["job_type"] == .string("nano_banana_pro"))
        #expect(arguments["prompt"] == .string("compiled prompt"))
    }

    @Test func rootSchemaAlternativesChooseTheCompleteMediaContract() throws {
        let textOnly: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let withMedia: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "image_urls": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                ]),
            ]),
            "required": .array([.string("model"), .string("prompt"), .string("image_urls")]),
        ])
        let schema: Value = .object(["oneOf": .array([textOnly, withMedia])])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: ["media-1"],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params, model: "image-model", schema: schema
        )

        #expect(arguments["image_urls"] == .array([.string("media-1")]))
    }

    @Test func higgsfieldMediasPreserveEveryReferenceAndDeclaredRole() throws {
        let schema: Value = .object([
            "properties": .object([
                "params": .object([
                    "properties": .object([
                        "model": .object(["type": .string("string")]),
                        "prompt": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("model"), .string("prompt")]),
                ]),
                "medias": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "value": .object(["type": .string("string")]),
                            "role": .object([
                                "type": .string("string"),
                                "enum": .array([.string("image_references")]),
                            ]),
                        ]),
                        "required": .array([.string("value"), .string("role")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("params"), .string("medias")]),
        ])
        let references = ["media-1", "media-2", "media-3", "media-4"]
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled lighting anchor",
            aspectRatio: "9:16",
            resolution: nil,
            quality: nil,
            imageURLs: references,
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "nano_banana_pro",
            schema: schema,
            mediaRoles: ["image_references"]
        )

        guard case .array(let medias)? = arguments["medias"] else {
            Issue.record("Expected medias array")
            return
        }
        #expect(medias.count == 4)
        for (index, media) in medias.enumerated() {
            #expect(media == .object([
                "value": .string(references[index]),
                "role": .string("image_references"),
            ]))
        }
    }

    @Test func optionalReferencesCannotBeSilentlyDropped() {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: ["media-1"],
            numImages: 1
        ))

        #expect(throws: MCPGenerationArguments.MappingError.unsupportedMediaRoles(["image"])) {
            try MCPGenerationArguments.make(for: params, model: "image-model", schema: schema)
        }
    }

    @Test func singularReferenceFieldRejectsMultipleInputs() {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "reference_image": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: ["media-1", "media-2"],
            numImages: 1
        ))

        #expect(throws: MCPGenerationArguments.MappingError.tooManyMedia(
            field: "reference_image", count: 2
        )) {
            try MCPGenerationArguments.make(for: params, model: "image-model", schema: schema)
        }
    }

    @Test func dedicatedFrameFieldMapsBeforeAggregateMedia() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "start_image": .object(["type": .string("string")]),
                "medias": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "value": .object(["type": .string("string")]),
                            "role": .object(["type": .string("string")]),
                        ]),
                        "required": .array([.string("value"), .string("role")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.video(VideoGenerationParams(
            prompt: "compiled prompt",
            duration: 5,
            aspectRatio: "16:9",
            resolution: nil,
            startFrameURL: "start-media",
            referenceImageURLs: ["reference-media"]
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "video-model",
            schema: schema,
            mediaRoles: ["start_image", "image"]
        )

        #expect(arguments["start_image"] == .string("start-media"))
        #expect(arguments["medias"] == .array([
            .object(["value": .string("reference-media"), "role": .string("image")]),
        ]))
    }

    @Test func singularAggregateMediaUsesItsObjectSchema() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "media": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "id": .object(["type": .string("string")]),
                        "role": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("id"), .string("role")]),
                ]),
            ]),
            "required": .array([.string("model"), .string("prompt"), .string("media")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: ["media-1"],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params, model: "image-model", schema: schema
        )

        #expect(arguments["media"] == .object([
            "id": .string("media-1"),
            "role": .string("image"),
        ]))
    }

    @Test func jobToolsAcceptNestedPluralIdentifiers() throws {
        let schema: Value = .object([
            "properties": .object([
                "params": .object([
                    "properties": .object([
                        "job_ids": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                        ]),
                        "sync": .object(["type": .string("boolean")]),
                    ]),
                    "required": .array([.string("job_ids")]),
                ]),
            ]),
            "required": .array([.string("params")]),
        ])

        let arguments = try MCPGenerationArguments.makeJob(
            jobID: "job-123", schema: schema, sync: true
        )

        #expect(arguments == [
            "params": .object([
                "job_ids": .array([.string("job-123")]),
                "sync": .bool(true),
            ]),
        ])
    }

    @Test func optionalIntegerWaitFieldDoesNotReceiveInjectedBoolean() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "wait": .object(["type": .string("integer")]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "image-model",
            schema: schema
        )

        #expect(arguments["wait"] == nil)
    }

    @Test func optionalStringSyncEnumDoesNotReceiveUnsupportedValue() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "sync_mode": .object([
                    "type": .string("string"),
                    "enum": .array([.string("queued"), .string("deferred")]),
                ]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "image-model",
            schema: schema
        )

        #expect(arguments["sync_mode"] == nil)
    }

    @Test func requiredIncompatibleWaitFieldFailsBeforeSubmission() {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "wait": .object(["type": .string("integer")]),
            ]),
            "required": .array([
                .string("model"), .string("prompt"), .string("wait"),
            ]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        #expect(throws: MCPGenerationArguments.MappingError.incompatibleField("wait")) {
            try MCPGenerationArguments.make(
                for: params,
                model: "image-model",
                schema: schema
            )
        }
    }

    @Test func liveHiggsfieldImageRequestFillsTheParamsWrapper() throws {
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled lighting anchor",
            aspectRatio: "16:9",
            resolution: nil,
            quality: nil,
            imageURLs: ["media-1", "media-2"],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "gpt_image_2_6",
            schema: HiggsfieldMCPSurface.generateImageSchema,
            mediaRoles: ["image_references"]
        )

        #expect(arguments == [
            "params": .object([
                "model": .string("gpt_image_2_6"),
                "prompt": .string("compiled lighting anchor"),
                "aspect_ratio": .string("16:9"),
                "count": .int(1),
                "use_unlim": .bool(false),
                "medias": .array([
                    .object(["value": .string("media-1"), "role": .string("image_references")]),
                    .object(["value": .string("media-2"), "role": .string("image_references")]),
                ]),
            ]),
        ])
    }

    @Test func liveHiggsfieldVideoRequestCarriesDurationAndFramesInsideParams() throws {
        let params = BackendGenerationParams.video(VideoGenerationParams(
            prompt: "compiled motion",
            duration: .seconds(6),
            aspectRatio: "16:9",
            resolution: nil,
            startFrameURL: "start-media",
            referenceImageURLs: ["reference-media"]
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params,
            model: "seedance_2_5",
            schema: HiggsfieldMCPSurface.generateVideoSchema,
            mediaRoles: ["start_image", "end_image", "image_references", "video_references", "audio_references"]
        )

        #expect(arguments == [
            "params": .object([
                "model": .string("seedance_2_5"),
                "prompt": .string("compiled motion"),
                "aspect_ratio": .string("16:9"),
                "duration": .int(6),
                "use_unlim": .bool(false),
                "medias": .array([
                    .object(["value": .string("start-media"), "role": .string("start_image")]),
                    .object(["value": .string("reference-media"), "role": .string("image_references")]),
                ]),
            ]),
        ])
    }

    @Test func liveHiggsfieldGeneratorsAreToldToPayWithCredits() throws {
        // Omitting use_unlim lets Higgsfield answer with an unlim_choice question and no job.
        let requests: [(Value, BackendGenerationParams, String)] = [
            (HiggsfieldMCPSurface.generateImageSchema, gptImageRequest(), "gpt_image_2_6"),
            (HiggsfieldMCPSurface.generateVideoSchema, .video(VideoGenerationParams(
                prompt: "compiled motion",
                duration: .seconds(5),
                aspectRatio: "16:9",
                resolution: nil
            )), "seedance_2_5"),
            (HiggsfieldMCPSurface.generateAudioSchema, .audio(AudioGenerationParams(
                prompt: "compiled cue",
                voice: nil,
                lyrics: nil,
                styleInstructions: nil,
                instrumental: false,
                durationSeconds: 8,
                videoURL: nil
            )), "seed_audio"),
        ]
        for (schema, params, model) in requests {
            let arguments = try MCPGenerationArguments.make(for: params, model: model, schema: schema)
            guard case .object(let wrapped)? = arguments["params"] else {
                Issue.record("Expected \(model)'s request inside params")
                continue
            }
            #expect(wrapped["use_unlim"] == .bool(false))
        }
    }

    private func declaredParameters(_ catalogItem: String) throws -> [MCPModelParameter] {
        let model = try JSONDecoder().decode(
            MCPModelDiscovery.ModelItem.self,
            from: Data(catalogItem.utf8)
        )
        return try #require(MCPModelDiscovery.declaredParameters(model))
    }

    private func gptImageRequest(
        resolution: String? = nil,
        quality: String? = nil,
        numImages: Int = 1,
        background: String? = nil,
        outputFormat: String? = nil
    ) -> BackendGenerationParams {
        .image(ImageGenerationParams(
            prompt: "compiled lighting anchor",
            aspectRatio: "16:9",
            resolution: resolution,
            quality: quality,
            imageURLs: [],
            numImages: numImages,
            background: background,
            outputFormat: outputFormat
        ))
    }

    @Test func liveHiggsfieldImageSettingsGoBesideTheModelUnderItsDeclaredNames() throws {
        let arguments = try MCPGenerationArguments.make(
            for: gptImageRequest(
                resolution: "2k",
                quality: "high",
                numImages: 3,
                background: "transparent",
                outputFormat: "png"
            ),
            model: "gpt_image_2_6",
            schema: HiggsfieldMCPSurface.generateImageSchema,
            mediaRoles: ["image_references"],
            modelParameters: try declaredParameters(HiggsfieldMCPSurface.gptImage26Detail)
        )

        // The image count goes to the model's own batch_size, never also to the tool's count.
        #expect(arguments == [
            "params": .object([
                "model": .string("gpt_image_2_6"),
                "prompt": .string("compiled lighting anchor"),
                "aspect_ratio": .string("16:9"),
                "resolution": .string("2k"),
                "quality": .string("high"),
                "batch_size": .int(3),
                "background": .string("transparent"),
                "output_format": .string("png"),
                "use_unlim": .bool(false),
            ]),
        ])
    }

    @Test func liveHiggsfieldVideoSendsTheDeclaredResolutionAndAudioSwitch() throws {
        let arguments = try MCPGenerationArguments.make(
            for: .video(VideoGenerationParams(
                prompt: "compiled motion",
                duration: .seconds(6),
                aspectRatio: "16:9",
                resolution: "1080p",
                generateAudio: false
            )),
            model: "seedance_2_5",
            schema: HiggsfieldMCPSurface.generateVideoSchema,
            mediaRoles: [],
            modelParameters: try declaredParameters(HiggsfieldMCPSurface.seedance25Item)
        )

        #expect(arguments == [
            "params": .object([
                "model": .string("seedance_2_5"),
                "prompt": .string("compiled motion"),
                "aspect_ratio": .string("16:9"),
                "duration": .int(6),
                "resolution": .string("1080p"),
                "generate_audio": .bool(false),
                "use_unlim": .bool(false),
            ]),
        ])
    }

    /// Seedance's default mode is prompt-only; frames and references need `omni_reference`.
    @Test func liveHiggsfieldSeedanceStatesItsReferenceModeOnlyWithMedia() throws {
        func request(_ references: [String]) throws -> [String: Value] {
            let arguments = try MCPGenerationArguments.make(
                for: .video(VideoGenerationParams(
                    prompt: "compiled motion",
                    duration: .seconds(6),
                    aspectRatio: "16:9",
                    resolution: "4k",
                    referenceImageURLs: references
                )),
                model: "seedance_2_6",
                schema: HiggsfieldMCPSurface.generateVideoSchema,
                mediaRoles: ["start_image", "end_image", "image_references", "video_references", "audio_references"],
                modelParameters: try declaredParameters(HiggsfieldMCPSurface.seedance26Item)
            )
            guard case .object(let params)? = arguments["params"] else { return [:] }
            return params
        }

        #expect(try request(["reference-media"])["mode"] == .string("omni_reference"))
        #expect(try request(["reference-media"])["resolution"] == .string("4k"))
        #expect(try request([])["mode"] == nil)
    }

    /// In its default mode Seedance ignores frames and references, so a tool that cannot carry the mode is refused.
    @Test func aToolWithoutRoomForTheReferenceModeIsRefusedWithMedia() throws {
        let schema = HiggsfieldMCPSurface.value(#"""
        {"type":"object","additionalProperties":false,"properties":{
          "model":{"type":"string"},"prompt":{"type":"string"},
          "medias":{"type":"array","items":{"type":"object","properties":{
            "value":{"type":"string"},"role":{"type":"string"}},"required":["value","role"]}}}}
        """#)
        #expect(throws: MCPGenerationArguments.MappingError.modelParameterNotAccepted(
            model: "seedance_2_6", parameter: "mode", value: "omni_reference"
        )) {
            try MCPGenerationArguments.make(
                for: .video(VideoGenerationParams(
                    prompt: "compiled motion", duration: .seconds(6), aspectRatio: "", resolution: nil,
                    referenceImageURLs: ["reference-media"]
                )),
                model: "seedance_2_6",
                schema: schema,
                mediaRoles: ["image_references"],
                modelParameters: try declaredParameters(HiggsfieldMCPSurface.seedance26Item)
            )
        }
    }

    @Test func liveHiggsfieldSettingOutsideTheModelsValuesFailsBeforeSubmission() throws {
        let parameters = try declaredParameters(HiggsfieldMCPSurface.gptImage26Detail)
        func make(_ params: BackendGenerationParams) throws -> [String: Value] {
            try MCPGenerationArguments.make(
                for: params,
                model: "gpt_image_2_6",
                schema: HiggsfieldMCPSurface.generateImageSchema,
                mediaRoles: ["image_references"],
                modelParameters: parameters
            )
        }

        #expect(throws: MCPGenerationArguments.MappingError.unsupportedModelParameterValue(
            model: "gpt_image_2_6",
            parameter: "resolution",
            value: "1080p",
            allowed: "1k, 2k, 4k"
        )) {
            try make(gptImageRequest(resolution: "1080p"))
        }
        #expect(throws: MCPGenerationArguments.MappingError.unsupportedModelParameterValue(
            model: "gpt_image_2_6",
            parameter: "batch_size",
            value: "6",
            allowed: "from 1 to 4"
        )) {
            try make(gptImageRequest(numImages: 6))
        }
    }

    @Test func requestedSettingTheModelDoesNotDeclareFailsBeforeSubmission() throws {
        // A model whose catalog entry declares no parameters at all.
        #expect(throws: MCPGenerationArguments.MappingError.undeclaredModelParameter(
            model: "plain_image",
            setting: "quality",
            value: "high"
        )) {
            try MCPGenerationArguments.make(
                for: gptImageRequest(quality: "high"),
                model: "plain_image",
                schema: HiggsfieldMCPSurface.generateImageSchema,
                modelParameters: []
            )
        }
        // A one-image request with no settings asks for nothing the model must declare.
        let plain = try MCPGenerationArguments.make(
            for: gptImageRequest(),
            model: "plain_image",
            schema: HiggsfieldMCPSurface.generateImageSchema,
            modelParameters: []
        )
        #expect(plain["params"] == .object([
            "model": .string("plain_image"),
            "prompt": .string("compiled lighting anchor"),
            "aspect_ratio": .string("16:9"),
            "count": .int(1),
            "use_unlim": .bool(false),
        ]))
    }

    @Test func modelSettingsFallBackToToolFieldsWhenTheObjectIsClosed() throws {
        // No additionalProperties: only declared fields may be sent, so the count goes to num_images.
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "num_images": .object(["type": .string("integer")]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let parameters = [MCPModelParameter(name: "batch_size", minimum: 1, maximum: 4)]

        let arguments = try MCPGenerationArguments.make(
            for: gptImageRequest(numImages: 2),
            model: "closed_model",
            schema: schema,
            modelParameters: parameters
        )

        #expect(arguments == [
            "model": .string("closed_model"),
            "prompt": .string("compiled lighting anchor"),
            "num_images": .int(2),
        ])
        #expect(throws: MCPGenerationArguments.MappingError.modelParameterNotAccepted(
            model: "closed_model",
            parameter: "resolution",
            value: "2k"
        )) {
            try MCPGenerationArguments.make(
                for: gptImageRequest(resolution: "2k"),
                model: "closed_model",
                schema: schema,
                modelParameters: [MCPModelParameter(name: "resolution", options: ["1k", "2k"])]
            )
        }
    }

    @Test func requiredParamsAlternativesReportTheFieldThatCannotBeFilled() {
        let schema = HiggsfieldMCPSurface.value(#"""
        {"type":"object","required":["params"],"properties":{"params":{"anyOf":[
          {"type":"object","required":["prompt","workspace_id"],"properties":{
            "prompt":{"type":"string"},"workspace_id":{"type":"string"}}},
          {"type":"object","required":["ref"],"properties":{"ref":{"type":"string"}}}]}}}
        """#)
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        #expect(throws: MCPGenerationArguments.MappingError.unsupportedRequiredFields([
            "params.workspace_id",
        ])) {
            try MCPGenerationArguments.make(for: params, model: nil, schema: schema)
        }
    }

    @Test func liveJobsWaitPollsOneIndexedJobAsAnImmediateSnapshot() throws {
        let jobID = HiggsfieldMCPSurface.completedJobID

        let poll = try MCPGenerationArguments.makeJob(
            jobID: jobID,
            schema: HiggsfieldMCPSurface.jobsWaitSchema,
            sync: false
        )
        let lookup = try MCPGenerationArguments.makeJob(
            jobID: jobID,
            schema: HiggsfieldMCPSurface.jobsWaitSchema
        )

        let jobs: Value = .array([.object(["index": .int(0), "job_id": .string(jobID)])])
        #expect(poll == ["jobs": jobs, "timeout_seconds": .int(0)])
        #expect(lookup == ["jobs": jobs])
        #expect(try MCPGenerationArguments.makeJob(
            jobID: jobID,
            schema: HiggsfieldMCPSurface.jobDisplaySchema
        ) == ["id": .string(jobID)])
    }

    @Test func statusToolsReceiveWaitAndIndexFieldsOnlyWhenTheyDeclareThem() throws {
        let jobStatus: Value = .object([
            "type": .string("object"),
            "properties": .object(["job_id": .object(["type": .string("string")])]),
            "required": .array([.string("job_id")]),
        ])
        let unindexedJobs: Value = .object([
            "type": .string("object"),
            "properties": .object([
                "jobs": .object([
                    "type": .string("array"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object(["job_id": .object(["type": .string("string")])]),
                        "required": .array([.string("job_id")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("jobs")]),
        ])

        #expect(try MCPGenerationArguments.makeJob(jobID: "job-1", schema: jobStatus, sync: false)
            == ["job_id": .string("job-1")])
        #expect(try MCPGenerationArguments.makeJob(jobID: "job-1", schema: jobStatus)
            == ["job_id": .string("job-1")])
        #expect(try MCPGenerationArguments.makeJob(jobID: "job-1", schema: unindexedJobs, sync: false)
            == ["jobs": .array([.object(["job_id": .string("job-1")])])])
    }

    @Test func liveHiggsfieldMediaUploadAndConfirmReceiveTheirIdentifiers() throws {
        let upload = try MCPGenerationArguments.makeMediaUpload(
            filename: "anchor.jpg",
            mimeType: "image/jpeg",
            mediaType: "image",
            fileSize: 1024,
            schema: HiggsfieldMCPSurface.mediaUploadSchema
        )
        let confirm = try MCPGenerationArguments.makeMediaConfirm(
            mediaID: "media-1",
            filename: "anchor.jpg",
            mediaType: "image",
            schema: HiggsfieldMCPSurface.mediaConfirmSchema
        )

        #expect(upload == ["filename": .string("anchor.jpg"), "content_type": .string("image/jpeg")])
        #expect(confirm == ["media_id": .string("media-1"), "type": .string("image")])
    }

    @Test func jobSetIdentifierMapsToStatusTool() throws {
        let schema: Value = .object([
            "properties": .object([
                "job_set_id": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("job_set_id")]),
        ])

        let arguments = try MCPGenerationArguments.makeJob(
            jobID: "job-set-123",
            schema: schema
        )

        #expect(arguments == ["job_set_id": .string("job-set-123")])
    }

    @Test func requiredSchemaDefaultsAreHonored() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "output_format": .object([
                    "type": .string("string"),
                    "default": .string("png"),
                ]),
            ]),
            "required": .array([.string("model"), .string("prompt"), .string("output_format")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params, model: "image-model", schema: schema
        )

        #expect(arguments["output_format"] == .string("png"))
    }

    @Test func optionalDefaultsRemainProviderOwned() throws {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "source": .object([
                    "type": .string("string"),
                    "const": .string("widget"),
                ]),
                "billing_mode": .object([
                    "type": .string("string"),
                    "default": .string("provider-default"),
                ]),
            ]),
            "required": .array([.string("model"), .string("prompt")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params, model: "image-model", schema: schema
        )

        #expect(arguments["source"] == nil)
        #expect(arguments["billing_mode"] == nil)
    }

    @Test func requiredNestedPromptWinsOverOptionalAlias() throws {
        let schema: Value = .object([
            "properties": .object([
                "description": .object(["type": .string("string")]),
                "params": .object([
                    "properties": .object([
                        "model": .object(["type": .string("string")]),
                        "prompt": .object(["type": .string("string")]),
                    ]),
                    "required": .array([.string("model"), .string("prompt")]),
                ]),
            ]),
            "required": .array([.string("params")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        let arguments = try MCPGenerationArguments.make(
            for: params, model: "image-model", schema: schema
        )

        #expect(arguments["description"] == nil)
        #expect(arguments["params"] == .object([
            "model": .string("image-model"),
            "prompt": .string("compiled prompt"),
        ]))
    }

    @Test func unsupportedRequiredFieldsFailBeforeSubmission() {
        let schema: Value = .object([
            "properties": .object([
                "params": .object([
                    "properties": .object([
                        "model": .object(["type": .string("string")]),
                        "prompt": .object(["type": .string("string")]),
                        "workspace_id": .object(["type": .string("string")]),
                    ]),
                    "required": .array([
                        .string("model"), .string("prompt"), .string("workspace_id"),
                    ]),
                ]),
            ]),
            "required": .array([.string("params")]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: [],
            numImages: 1
        ))

        #expect(throws: MCPGenerationArguments.MappingError.unsupportedRequiredFields([
            "params.workspace_id",
        ])) {
            try MCPGenerationArguments.make(
                for: params,
                model: "image-model",
                schema: schema
            )
        }
    }

    @Test func providerToolErrorPreservesItsMessage() {
        let error = MCPProviderClient.ClientError.toolFailed("Invalid params: prompt is required")
        #expect(error.localizedDescription == "Invalid params: prompt is required")
    }

    @Test func malformedProviderArrayBoundsAreRejectedWithoutConversion() {
        let schema: Value = .object([
            "properties": .object([
                "model": .object(["type": .string("string")]),
                "prompt": .object(["type": .string("string")]),
                "image_urls": .object([
                    "type": .string("array"),
                    "maxItems": .double(.infinity),
                    "items": .object(["type": .string("string")]),
                ]),
            ]),
            "required": .array([
                .string("model"), .string("prompt"), .string("image_urls"),
            ]),
        ])
        let params = BackendGenerationParams.image(ImageGenerationParams(
            prompt: "compiled prompt",
            aspectRatio: "1:1",
            resolution: nil,
            quality: nil,
            imageURLs: ["media-1"],
            numImages: 1
        ))

        #expect(throws: MCPGenerationArguments.MappingError.self) {
            try MCPGenerationArguments.make(
                for: params,
                model: "image-model",
                schema: schema
            )
        }
    }
}
