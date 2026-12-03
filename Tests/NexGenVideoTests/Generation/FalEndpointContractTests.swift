import Foundation
import Testing
@testable import NexGenVideo

enum FalEndpointSchemaFixtures {
    static func data(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../Fixtures/FalEndpointSchemas/\(name).json")
            .standardizedFileURL
        return try Data(contentsOf: url)
    }

    static func contract(_ name: String) throws -> FalEndpointContract {
        try FalEndpointContract(jsonData: data(name))
    }

    static func dialect(_ name: String) throws -> FalSchemaDialect {
        try FalSchemaDialect.make(contract: contract(name)).get()
    }
}

@Suite("fal endpoint contract")
struct FalEndpointContractTests {
    @Test func veoReadsMetadataInputAndOutputFromItsQueueSchema() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_veo3.1")
        #expect(contract.endpointID == "fal-ai/veo3.1")
        #expect(contract.metadata.displayName == "Veo 3.1")
        #expect(contract.metadata.category == "text-to-video")
        #expect(contract.metadata.groupKey == "veo3.1")
        #expect(contract.metadata.groupLabel == "Text to Video")
        #expect(contract.metadata.status == .active)
        #expect(contract.metadata.releaseDate == "2025-10-08T17:01:21.561Z")
        #expect(contract.metadata.updatedAt == "2026-11-17T21:54:03.063Z")
        #expect(contract.metadata.licenseType == "commercial")
        #expect(contract.metadata.kind == "inference")
        #expect(contract.metadata.retiresAt == nil)
        #expect(contract.metadata.replacement == nil)
        #expect(contract.input.required == ["prompt"])
        let duration = try #require(contract.input.properties["duration"])
        #expect(duration.types == [.string])
        #expect(duration.enumValues == ["4s", "6s", "8s"])
        #expect(duration.defaultValue == .string("8s"))
        let negativePrompt = try #require(contract.input.properties["negative_prompt"])
        #expect(negativePrompt.nullable)
        #expect(negativePrompt.types == [.string])
        #expect(contract.input.properties["generate_audio"]?.defaultValue == .bool(true))
        #expect(contract.output == .video(key: "video"))
    }

    @Test func seedanceUsesTheSinglePostBodyEvenWhenItsPathDiffersFromTheEndpointID() throws {
        let contract = try FalEndpointSchemaFixtures.contract("bytedance_seedance-2.0_fast_reference-to-video")
        #expect(contract.endpointID == "bytedance/seedance-2.0/fast/reference-to-video")
        #expect(contract.input.required == ["prompt"])
        let images = try #require(contract.input.properties["image_urls"])
        #expect(images.types == [.array])
        #expect(images.itemType == .string)
        #expect(images.maxItems == 9)
        #expect(contract.input.properties["video_urls"]?.maxItems == 3)
        #expect(contract.input.properties["audio_urls"]?.maxItems == 3)
        #expect(contract.input.properties["duration"]?.enumValues.first == "auto")
        #expect(contract.output == .video(key: "video"))
    }

    @Test func klingResolvesNullableBranchesAndIgnoresNestedInputSchemas() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_kling-video_v3_pro_image-to-video")
        #expect(contract.input.required == ["start_image_url"])
        let endImage = try #require(contract.input.properties["end_image_url"])
        #expect(endImage.nullable)
        #expect(endImage.types == [.string])
        #expect(contract.input.properties["prompt"]?.nullable == true)
        let guidance = try #require(contract.input.properties["cfg_scale"])
        #expect(guidance.types == [.number])
        #expect(guidance.minimum == 0)
        #expect(guidance.maximum == 1)
        #expect(contract.input.properties["duration"]?.enumValues.count == 13)
        #expect(contract.input.properties["video_url"] == nil)
        #expect(contract.input.properties["elements"]?.itemType == .object)
    }

    @Test func nanoBananaProMergesTheEnumOfANullableAnyOfAndReadsAnImagesArray() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_nano-banana-pro")
        let aspectRatio = try #require(contract.input.properties["aspect_ratio"])
        #expect(aspectRatio.nullable)
        #expect(aspectRatio.types == [.string])
        #expect(aspectRatio.defaultValue == .string("1:1"))
        #expect(aspectRatio.enumValues.first == "auto")
        #expect(aspectRatio.enumValues.contains("21:9"))
        let imageCount = try #require(contract.input.properties["num_images"])
        #expect(imageCount.types == [.integer])
        #expect(imageCount.minimum == 1)
        #expect(imageCount.maximum == 4)
        #expect(contract.output == .images(key: "images"))
    }

    @Test func elevenLabsMusicKeepsANullableIntegerRangeWithoutRequiredFields() throws {
        let contract = try FalEndpointSchemaFixtures.contract("elevenlabs_music_v2")
        #expect(contract.input.required.isEmpty)
        #expect(contract.metadata.groupKey == nil)
        #expect(contract.metadata.category == "text-to-audio")
        let length = try #require(contract.input.properties["music_length_ms"])
        #expect(length.types == [.integer])
        #expect(length.nullable)
        #expect(length.minimum == 3_000)
        #expect(length.maximum == 600_000)
        #expect(contract.output == .audio(key: "audio"))
    }

    @Test func topazReadsANumberRangeWithAnIntegerDefaultAndAVideoOutput() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_topaz_upscale_video")
        #expect(contract.input.required == ["video_url"])
        let factor = try #require(contract.input.properties["upscale_factor"])
        #expect(factor.types == [.number])
        #expect(factor.minimum == 1)
        #expect(factor.maximum == 4)
        #expect(factor.defaultValue == .integer(2))
        #expect(contract.output == .video(key: "video"))
    }

    @Test func findResponseParsesEveryModelObject() throws {
        let response = try FalEndpointContract.parseFindResponse(
            FalEndpointSchemaFixtures.data("schema-minimax_h3_image-to-video")
        )
        #expect(response.failures.isEmpty)
        #expect(response.contracts.count == 1)
        let contract = try #require(response.contracts.first)
        #expect(contract.endpointID == "minimax/h3/image-to-video")
        let duration = try #require(contract.input.properties["duration"])
        #expect(duration.types == [.integer])
        #expect(duration.minimum == 5)
        #expect(duration.maximum == 15)
        #expect(contract.input.properties["image_url"]?.nullable == true)
    }

    @Test func findResponseKeepsUsableModelsAndNamesTheUnusableOnes() throws {
        let body = ##"""
        {"models": [
          {"endpoint_id": "example/listing-only", "metadata": {"display_name": "Listing only"}},
          {"endpoint_id": "example/image", "metadata": {"display_name": "Example", "category": "text-to-image"},
           "openapi": {"components": {"schemas": {
             "ExampleInput": {"type": "object", "required": ["prompt"], "properties": {"prompt": {"type": "string"}}},
             "ExampleOutput": {"type": "object", "properties": {"images": {"type": "array", "items": {"$ref": "#/components/schemas/File"}}}},
             "File": {"type": "object", "properties": {"url": {"type": "string"}}}}}}}
        ]}
        """##
        let response = try FalEndpointContract.parseFindResponse(Data(body.utf8))
        #expect(response.contracts.map(\.endpointID) == ["example/image"])
        #expect(response.failures == ["example/listing-only": .missingOpenAPI(endpointID: "example/listing-only")])
        #expect(response.contracts.first?.output == .images(key: "images"))
    }

    @Test func withoutQueuePathsTheUnreferencedInputComponentIsTheRequestBody() throws {
        let body = ##"""
        {"endpoint_id": "example/video", "replacement": "example/video-v2", "retires_at": "2026-12-31T08:00:00.000Z",
         "metadata": {"display_name": "Example", "category": "text-to-video", "status": "deprecated", "tags": ["Motion"]},
         "openapi": {"components": {"schemas": {
           "ExampleInput": {"type": "object", "required": ["prompt"], "properties": {
             "prompt": {"type": "string"},
             "elements": {"type": "array", "items": {"$ref": "#/components/schemas/ElementInput"}}}},
           "ElementInput": {"type": "object", "properties": {"video_url": {"type": "string"}}},
           "ExampleOutput": {"type": "object", "properties": {"video": {"$ref": "#/components/schemas/File"}}},
           "File": {"type": "object", "properties": {"url": {"type": "string"}}}}}}}
        """##
        let contract = try FalEndpointContract(jsonData: Data(body.utf8))
        #expect(Set(contract.input.properties.keys) == ["prompt", "elements"])
        #expect(contract.input.properties["elements"]?.itemType == .object)
        #expect(contract.output == .video(key: "video"))
        #expect(contract.metadata.status == .deprecated)
        #expect(contract.metadata.replacement == "example/video-v2")
        #expect(contract.metadata.retiresAt == "2026-12-31T08:00:00.000Z")
        #expect(contract.metadata.tags == ["Motion"])
    }

    @Test func structurallyUnusableModelObjectsThrow() {
        #expect(throws: FalEndpointContractError.missingOpenAPI(endpointID: "example/listing-only")) {
            try FalEndpointContract(jsonData: Data(
                ##"{"endpoint_id": "example/listing-only", "metadata": {"display_name": "Listing only"}}"##.utf8
            ))
        }
        #expect(throws: FalEndpointContractError.missingEndpointID) {
            try FalEndpointContract(jsonData: Data(##"{"metadata": {}, "openapi": {}}"##.utf8))
        }
        #expect(throws: FalEndpointContractError.inputSchemaNotFound(endpointID: "example/empty")) {
            try FalEndpointContract(jsonData: Data(##"{"endpoint_id": "example/empty", "openapi": {}}"##.utf8))
        }
    }

    @Test func contractRoundTripsThroughItsCacheEncoding() throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_kling-video_v3_pro_image-to-video")
        let decoded = try JSONDecoder().decode(FalEndpointContract.self, from: JSONEncoder().encode(contract))
        #expect(decoded == contract)
    }
}
