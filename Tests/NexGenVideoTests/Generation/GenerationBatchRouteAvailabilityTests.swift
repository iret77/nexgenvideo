import Testing
@testable import NexGenVideo

@Suite("Batch route availability remains exact")
@MainActor
struct GenerationBatchRouteAvailabilityTests {
    @Test func instanceActivationStillRequiresTheExactCurrentCatalogBinding() async throws {
        let catalog = ModelCatalog()
        catalog.load(entries: ModelCatalog.launchEntries)
        let modelID = "bytedance/seedance-2.5/reference-to-video"
        let binding = try #require(ProviderManifest.bindings(forModelId: modelID, catalog: catalog).first)
        let active = ProviderActivation(active: [.init(provider: binding.provider, transport: binding.transport)])
        func option(_ selected: ProviderBinding?, model: String? = nil) -> SpendOption {
            let model = model ?? modelID
            return SpendOption(modelId: model, modelName: model,
                target: .init(modelId: model, provider: binding.provider,
                    endpoint: selected?.providerRef ?? binding.providerRef, binding: selected),
                requiresCatalogAvailability: true)
        }
        #expect(throws: ToolError.self) { try option(binding).isAvailable(activation: active, catalog: catalog) }
        await catalog.currentIndex(activation: active)
        #expect(throws: ToolError.self, "another activation's index never answers") {
            try option(binding).isAvailable(activation: .init(), catalog: catalog)
        }
        await catalog.currentIndex(activation: .init())
        #expect(try option(binding).isAvailable(activation: active, catalog: catalog))
        #expect(try !option(binding).isAvailable(activation: .init(), catalog: catalog))
        #expect(try !option(nil).isAvailable(activation: active, catalog: catalog))
        #expect(try !option(binding, model: "absent-model").isAvailable(activation: active, catalog: catalog))
        let changed = ProviderBinding(provider: binding.provider, transport: binding.transport, kind: binding.kind,
            providerRef: binding.providerRef + "-different", billing: binding.billing)
        #expect(try !option(changed).isAvailable(activation: active, catalog: catalog))
        catalog.load(entries: [])
        #expect(throws: ToolError.self, "the previous catalog's index never answers") {
            try option(binding).isAvailable(activation: active, catalog: catalog)
        }
        await catalog.currentIndex(activation: active)
        #expect(try !option(binding).isAvailable(activation: active, catalog: catalog))
    }
}
