import Foundation
import Testing
@testable import NexGenVideo

@Suite("GPT Image versions the app does not know by name")
struct GPTImageEndpointTests {
    private static let generate = "openai_gpt-image-2.6_flare_text-to-image"
    private static let edit = "openai_gpt-image-2.6_flare_edit"

    private func model(_ fixture: String) throws -> (dialect: FalSchemaDialect, config: ImageModelConfig) {
        let dialect = try FalEndpointSchemaFixtures.dialect(fixture)
        let entry = dialect.catalogEntry(displayName: "GPT Image")
        guard case .image(let caps) = entry.uiCapabilities else { throw CapabilityError.notImage }
        return (dialect, ImageModelConfig(entry: entry, caps: caps))
    }

    private enum CapabilityError: Error { case notImage }

    @Test func offersSizesAndOutputOptionsFromTheLiveSchema() throws {
        let generate = try model(Self.generate).config
        #expect(generate.backgrounds == ["auto", "transparent", "opaque"])
        #expect(generate.supportsOutputCompression)
        #expect(generate.outputFormats == ["jpeg", "png", "webp"])
        #expect(generate.maxImages == 10)
        #expect(!generate.supportsMask)
        let edit = try model(Self.edit).config
        #expect(edit.supportsMask)
        #expect(edit.requiresImageReference)
        #expect(edit.maxReferenceImages == 16)
        for aspect in generate.aspectRatios {
            let resolution = try #require(generate.matchingResolution(for: aspect))
            #expect(generate.validate(
                aspectRatio: aspect, resolution: resolution, quality: "high", imageRefCount: 0, numImages: 1
            ) == nil)
        }
    }

    @Test func everyOfferedSizeMeetsTheProviderLimits() {
        let limits = GPTImageEndpoint.customSize
        for resolution in GPTImageEndpoint.resolutions where resolution != "auto" {
            guard let (width, height) = ImageModelConfig.parseWxH(resolution) else {
                Issue.record("\(resolution) is not WxH")
                continue
            }
            #expect(width.isMultiple(of: limits.dimensionMultiple) && height.isMultiple(of: limits.dimensionMultiple))
            #expect(max(width, height) <= limits.maxEdge)
            #expect((limits.minPixels...limits.maxPixels).contains(width * height))
        }
    }

    @Test func anEndpointWithNumericSizesOnlyIsNotOfferedAuto() throws {
        var contract = try FalEndpointSchemaFixtures.contract(Self.generate)
        contract.input.properties["image_size"]?.enumValues = []
        let dialect = try FalSchemaDialect.make(contract: contract).get()
        let entry = dialect.catalogEntry(displayName: "GPT Image")
        guard case .image(let caps) = entry.uiCapabilities else { throw CapabilityError.notImage }
        #expect(caps.resolutions == GPTImageEndpoint.resolutions.filter { $0 != "auto" })
        #expect(caps.aspectRatios == GPTImageEndpoint.aspectRatios.filter { $0 != "auto" })
        let config = ImageModelConfig(entry: entry, caps: caps)
        for aspect in config.aspectRatios {
            let params = ImageGenerationParams(
                prompt: "a lighthouse", aspectRatio: aspect, resolution: config.matchingResolution(for: aspect),
                quality: nil, imageURLs: [], numImages: 1
            )
            #expect(dialect.imageRequestViolation(params, count: 1) == nil)
        }
        #expect(try model(Self.generate).config.aspectRatios.contains("auto"))
    }

    @Test func onlyVersionTwoPointFiveUsesTheFixedPrices() {
        func price(_ version: String) -> Double? {
            FalModelRegistry.gptImage25VerifiedGenerationPriceUSD(
                modelID: "openai/gpt-image-\(version)/flare/text-to-image",
                resolution: "1024x1024", quality: "low", outputCount: 1
            )
        }
        #expect(price("2.5") == 0.0060)
        #expect(price("2.5.1") == nil)
        #expect(GPTImageEndpoint("openai/gpt-image-2.5.1/flare/edit")?.hasVerifiedPrices == false)
    }

    @Test func sendsSizeBackgroundAndCompression() throws {
        let dialect = try model(Self.generate).dialect
        let params = ImageGenerationParams(
            prompt: "a lighthouse", aspectRatio: "16:9", resolution: "1920x1088", quality: "high",
            imageURLs: [], numImages: 1, background: "transparent", outputFormat: "webp", outputCompression: 80
        )
        let input = dialect.imageInput(params, count: 1)
        #expect(input["image_size"] as? [String: Int] == ["width": 1920, "height": 1088])
        #expect(input["background"] as? String == "transparent")
        #expect(input["output_format"] as? String == "webp")
        #expect(input["output_compression"] as? Int == 80)
        #expect(dialect.imageRequestViolation(params, count: 1) == nil)
    }

    @MainActor
    @Test func rerunOfAnImageStoredWithoutASizeStaysValid() throws {
        let config = try model(Self.generate).config
        var stored = GenerationInput(prompt: "p", model: config.id, duration: 0, aspectRatio: "16:9", resolution: nil)
        stored = EditSubmitter.withExplicitImageSize(stored, model: config)
        #expect(stored.resolution == "1920x1088")
        #expect(config.validate(
            aspectRatio: stored.aspectRatio, resolution: stored.resolution, quality: "high",
            imageRefCount: 0, numImages: 1
        ) == nil)
        stored.resolution = nil
        #expect(GenerationPanelSeed.imageSize(stored, model: config, panelAspect: "1:1").resolution == "1920x1088")
        stored.resolution = "2560x1440"
        #expect(GenerationPanelSeed.imageSize(stored, model: config, panelAspect: "1:1").resolution == "2560x1440")
        #expect(EditSubmitter.withExplicitImageSize(stored, model: config).resolution == "2560x1440")
    }

    @MainActor
    @Test func anEditWithoutAStoredSizeOpensWithAPairTheModelAccepts() throws {
        let config = try model(Self.edit).config
        let seed = GenerationInput(prompt: "", model: config.id, duration: 0, aspectRatio: "", resolution: nil)
        for (panel, aspect, resolution) in [("16:9", "16:9", "1920x1088"), ("21:9", "1:1", "1024x1024"), ("auto", "auto", "auto")] {
            let size = GenerationPanelSeed.imageSize(seed, model: config, panelAspect: panel)
            #expect(size.aspectRatio == aspect)
            #expect(size.resolution == resolution)
            #expect(config.validate(
                aspectRatio: size.aspectRatio, resolution: size.resolution, quality: "high", imageRefCount: 1, numImages: 1
            ) == nil)
        }
    }

    @MainActor
    @Test func aRestoredCustomSizeStaysSelectedAndAmongTheChoices() throws {
        let config = try model(Self.generate).config
        var stored = GenerationInput(prompt: "p", model: config.id, duration: 0, aspectRatio: "2.4:1", resolution: "2400x1008")
        let size = GenerationPanelSeed.imageSize(stored, model: config, panelAspect: "16:9")
        #expect(size.aspectRatio == "2.4:1")
        #expect(size.resolution == "2400x1008")
        let kept = GenerationPanelSeed.storedSize(stored, model: config)
        #expect(GenerationPanelSeed.choices(config.aspectRatios, adding: kept?.aspectRatio) == config.aspectRatios + ["2.4:1"])
        let resolutions = try #require(config.resolutions)
        #expect(GenerationPanelSeed.choices(resolutions, adding: kept?.resolution) == resolutions + ["2400x1008"])
        #expect(GenerationPanelSeed.choices(resolutions, adding: "1024x1024") == resolutions)
        #expect(GenerationPanelSeed.resolution(forPicked: "2.4:1", stored: stored, model: config) == "2400x1008")
        #expect(GenerationPanelSeed.resolution(forPicked: "16:9", stored: stored, model: config) == "1920x1088")

        stored.resolution = "2400x1600"
        #expect(GenerationPanelSeed.storedSize(stored, model: config)?.resolution == nil)
        let replaced = GenerationPanelSeed.imageSize(stored, model: config, panelAspect: "16:9")
        #expect(replaced.aspectRatio == "1:1")
        #expect(replaced.resolution == "1024x1024")
    }

    @Test func fallbackPrefersThePricedRouteThenTheNewestStandardRoute() {
        let curated = "fal-ai/gpt-image-2.5/flare/edit"
        let newer = ["openai/gpt-image-2.6/flare/edit", "openai/gpt-image-2.10/flare/edit",
                     "openai/gpt-image-2.10/sunburst/edit", "openai/gpt-image-3/flare/text-to-image"]
        #expect(GPTImageEndpoint.defaultModelID(edit: true, available: newer + [curated]) == curated)
        #expect(GPTImageEndpoint.defaultModelID(edit: true, available: newer) == newer[1])
        #expect(GPTImageEndpoint.defaultModelID(edit: false, available: newer) == newer[3])
        #expect(GPTImageEndpoint.defaultModelID(edit: false, available: ["fal-ai/flux/dev"]) == nil)
        #expect(GPTImageEndpoint.defaultModelID(edit: true, available: newer + ["openai/gpt-image-3/edit"])
            == "openai/gpt-image-3/edit")
        #expect(GPTImageEndpoint("openai/gpt-image-3")?.isEdit == false)
        #expect(GPTImageEndpoint("openai/gpt-image-2/flare/edit") == nil)
        #expect(GPTImageEndpoint("openai/gpt-image-2.x/flare/edit") == nil)
    }

    @MainActor
    @Test func priceEstimateDescribesTheRequestThatWillBeSent() throws {
        let contract = try FalEndpointSchemaFixtures.contract(Self.generate)
        var discovery = FalCatalogDiscovery()
        discovery.liveEndpoints[contract.endpointID] = FalListedEndpoint(endpointID: contract.endpointID)
        discovery.contracts[contract.endpointID] = contract
        let store = FalRuntimeCatalog(storeURL: nil)
        store.apply(discovery)
        func body(resolution: String?) -> Data? {
            LiveGenerationPricing.falEstimateBody(
                endpoint: contract.endpointID,
                input: GenerationPricingInput(
                    modelId: contract.endpointID, modality: .image, durationSeconds: nil, outputCount: 2,
                    resolution: resolution, quality: "low", promptCharacterCount: 1, generateAudio: nil,
                    prompt: "a lighthouse"
                ),
                runtime: store
            )
        }
        let data = try #require(body(resolution: "1024x1024"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let item = try #require((json["items"] as? [[String: Any]])?.first)
        let input = try #require(item["input"] as? [String: Any])
        #expect(item["endpoint_id"] as? String == contract.endpointID)
        #expect(input["prompt"] as? String == "a lighthouse")
        #expect(input["quality"] as? String == "low")
        #expect(input["num_images"] as? Int == 2)
        #expect(input["image_size"] as? [String: Int] == ["width": 1024, "height": 1024])
        #expect(body(resolution: nil) == nil)
    }

    @Test func onlyACompleteEstimateBecomesAPrice() {
        func estimate(_ json: String) -> FalCostEstimate? { .complete(from: Data(json.utf8)) }
        #expect(estimate(#"{"currency":"USD","status":"complete","cost_total":"0.053000000"}"#)
            == FalCostEstimate(amount: 0.053, currency: "USD"))
        #expect(estimate(#"{"currency":"USD","status":"partial","cost_total":"0.010000000"}"#) == nil)
        #expect(estimate(#"{"currency":"USD","status":"complete","cost_total":null}"#) == nil)
    }
}
