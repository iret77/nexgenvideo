import Foundation
import NexGenEngine
import Testing
@testable import NexGenVideo

@MainActor
@Suite("Settings persistence and actual capability application")
struct SettingsIsolationTests {
    @Test func modelPreferencesPersistInTheirOwnStore() throws {
        let name = "settings-isolation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let actual = UserDefaults.standard.stringArray(forKey: "disabledModelIds")
        let first = ModelPreferences(defaults: defaults)
        first.setEnabled("fal-ai/qwen-image", false)
        #expect(!ModelPreferences(defaults: defaults).isEnabled("fal-ai/qwen-image"))
        first.setEnabled("fal-ai/qwen-image", true)
        #expect(ModelPreferences(defaults: defaults).isEnabled("fal-ai/qwen-image"))
        #expect(UserDefaults.standard.stringArray(forKey: "disabledModelIds") == actual)
    }

    @Test func acceptedEvidenceActuallyChangesTheCatalogAndDisabledEvidenceRestoresItsBase() async throws {
        let catalog = ModelCatalog()
        let entry = try #require(FalModelRegistry.model(for: "fal-ai/qwen-image")?.entry)
        catalog.load(entries: [entry])
        let original = catalog.offeringCapabilitiesByModelID
        let capability = try #require(original[entry.id]?.first)
        let corpus = try #require(CatalogCapabilityRuntime.corpus)
        let resolved = ModelCapabilityResearchIdentityPolicy.binding(profile: capability.intrinsic, offering: capability.offering, corpus: corpus)
        let request = ModelCapabilityResearchRequestV1(binding: resolved.value, scope: .intrinsic, trigger: .defensiveProfile,
            fallbackResolution: .defensive, fallbackProfileID: "native-settings-test", allowedSourceHosts: ["fal.ai"])
        let evidence = CapabilityEvidenceV1(sourceURL: "https://fal.ai/synthetic-settings-test",
            sourceTitle: "Synthetic isolated Settings regression", observedAt: request.observedAt, kind: .documentedAPI, confidence: 1)
        let fieldID = CapabilityFieldIDV1.imageVisibleCharacters
        let candidate = ModelCapabilityResearchCandidateV1(binding: request.binding, scope: .intrinsic,
            fields: .init(integers: [fieldID: .init(value: 2, semantics: .reliableCapacity, evidence: [evidence])]))
        let review = try ModelCapabilityResearchReviewBuilder.build(request: request, candidate: candidate,
            fallback: ModelCapabilityResearchIdentityPolicy.bindingProfile(capability.intrinsic, to: resolved.value.identity))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("settings-capability-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelCapabilityResearchStore(fileURL: directory.appendingPathComponent("records.json"))
        let record = try await store.accept(review, fieldIDs: [fieldID])
        #expect(catalog.offeringCapabilitiesByModelID == original)
        catalog.applyResearchRecords(try await store.snapshot().records)
        #expect(catalog.curatedOfferingCapabilitiesByModelID == original)
        #expect(catalog.offeringCapabilitiesByModelID[entry.id]?.first?.effective.fields.integers[fieldID]?.value == 2)
        try await store.disable(record.id)
        catalog.applyResearchRecords(try await store.snapshot().records)
        #expect(catalog.offeringCapabilitiesByModelID == original)
        try await store.enable(record.id)
        catalog.applyResearchRecords(try await store.snapshot().records)
        #expect(catalog.offeringCapabilitiesByModelID[entry.id]?.first?.effective.fields.integers[fieldID]?.value == 2)
        try await store.delete(record.id)
        catalog.applyResearchRecords(try await store.snapshot().records)
        #expect(catalog.offeringCapabilitiesByModelID == original)
        #expect(catalog.settingsBindings(forModelID: entry.id, activation: .init()).isEmpty)
        #expect(catalog.settingsBindings(forModelID: entry.id, activation: .init(active: [.init(provider: .fal, transport: .api)])).isEmpty)
        catalog.applyDiscovered([entry], for: .fal)
        #expect(!catalog.settingsBindings(forModelID: entry.id, activation: .init(active: [.init(provider: .fal, transport: .api)])).isEmpty)
        catalog.applyDiscovered([], for: .fal)
        #expect(catalog.settingsBindings(forModelID: entry.id, activation: .init(active: [.init(provider: .fal, transport: .api)])).isEmpty)
    }

    @Test("Models settings offer research only for the models in scope, not for the whole provider catalog")
    func researchTargetsFollowTheModelScope() throws {
        let catalog = ModelCatalog()
        let qwen = try #require(FalModelRegistry.model(for: "fal-ai/qwen-image")?.entry)
        let flux = try #require(FalModelRegistry.model(for: "fal-ai/flux/dev")?.entry)
        catalog.load(entries: [qwen, flux])
        catalog.applyDiscovered(FalModelRegistry.discoveredEntries(availableModelIds: [qwen.id, flux.id]), for: .fal)
        let corpus = try #require(CatalogCapabilityRuntime.corpus)
        let activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
        // Past every corpus deadline, so exact profiles are eligible too.
        let later = Date().addingTimeInterval(10 * 365 * 86_400)
        func targetIDs(_ scope: Set<String>?, model: String? = nil) -> [String] {
            ModelCapabilityResearchTargetBuilder.targets(catalog: catalog, records: [], corpus: corpus, now: later,
                activation: activation, modelIDs: scope)
                .filter { target in model.map { target.request.binding.catalogModelID == $0 } ?? true }
                .map(\.id)
        }

        let unscoped = ModelCapabilityResearchTargetBuilder.targets(catalog: catalog, records: [], corpus: corpus,
            now: later, activation: activation)
        #expect(Set(unscoped.map(\.request.binding.catalogModelID)) == [qwen.id, flux.id])
        #expect(!targetIDs([qwen.id]).isEmpty)
        #expect(targetIDs([qwen.id]) == targetIDs(nil, model: qwen.id))
        #expect(targetIDs([qwen.id, "fal-ai/not-in-this-catalog"]) == targetIDs([qwen.id]))
        #expect(targetIDs([]).isEmpty)
    }
}
