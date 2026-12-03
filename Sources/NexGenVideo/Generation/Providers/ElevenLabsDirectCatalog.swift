import Foundation
import os

struct ElevenLabsDirectRefreshOutcome: Sendable {
    /// Nil when the listing failed; the caller keeps its last-known-good slice.
    let entries: [CatalogEntry]?
    let failure: RuntimeCatalogRefreshFailure?
    let state: RuntimeCatalogDiscoveryState
}

/// TTS models the ElevenLabs key lists, run directly by passing their `model_id`.
enum ElevenLabsDirectCatalog {
    static let idPrefix = "elevenlabs-api/"

    private struct State: Sendable {
        var textToSpeechModelIDs: Set<String> = []
        var discovery = RuntimeCatalogDiscoveryState.idle
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func isTextToSpeechModel(_ modelID: String) -> Bool {
        state.withLock { $0.textToSpeechModelIDs.contains(modelID) }
    }

    static func discoveryState() -> RuntimeCatalogDiscoveryState {
        state.withLock { $0.discovery }
    }

    /// Alpha-only models and the curated multilingual v2 (already offered directly) are left out.
    static func offeredModels(_ models: [ElevenLabsClient.Model]) -> [ElevenLabsClient.Model] {
        var seen = Set<String>()
        return models.filter {
            $0.canDoTextToSpeech && !$0.requiresAlphaAccess
                && $0.id != ElevenLabsClient.curatedTTSModelID
                && seen.insert($0.id).inserted
        }
    }

    static func entry(for model: ElevenLabsClient.Model) -> CatalogEntry {
        CatalogEntry(
            id: idPrefix + model.id,
            kind: .audio,
            displayName: model.name.isEmpty ? model.id : model.name,
            allowedEndpoints: [model.id],
            responseShape: .audio,
            uiCapabilities: .audio(FalModelRegistry.ttsCaps),
            offers: [ProviderOffer(provider: .elevenlabs, providerRef: model.id)]
        )
    }

    static func entry(forCatalogID id: String, providerRef: String) -> CatalogEntry? {
        guard id == idPrefix + providerRef, isTextToSpeechModel(providerRef) else { return nil }
        return entry(for: ElevenLabsClient.Model(
            id: providerRef, name: providerRef, canDoTextToSpeech: true, requiresAlphaAccess: false
        ))
    }

    /// Lists the key's models without making them dispatchable; see `publish`.
    static func refresh(using client: ElevenLabsClient, now: Date = Date()) async -> ElevenLabsDirectRefreshOutcome {
        do {
            let listed = try await client.models()
            let models = offeredModels(listed)
            let discovery = RuntimeCatalogDiscoveryState(phase: .completed, lastUpdated: now)
            return ElevenLabsDirectRefreshOutcome(entries: models.map(entry(for:)), failure: nil, state: discovery)
        } catch {
            let failure = RuntimeCatalogRefreshFailure.classify(error, provider: "ElevenLabs")
            let discovery = RuntimeCatalogDiscoveryState(
                phase: .failed,
                lastUpdated: discoveryState().lastUpdated,
                message: failure.message
            )
            return ElevenLabsDirectRefreshOutcome(entries: nil, failure: failure, state: discovery)
        }
    }

    /// Only a listing for the key that is still saved may become dispatchable.
    static func publish(_ entries: [CatalogEntry], discovery: RuntimeCatalogDiscoveryState) {
        let ids = Set(entries.flatMap(\.allowedEndpoints))
        state.withLock {
            $0.textToSpeechModelIDs = ids
            $0.discovery = discovery
        }
    }

    static func reset() {
        state.withLock { $0 = State() }
    }
}
