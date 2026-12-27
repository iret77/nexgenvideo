import Foundation
import os

enum ModelDiscoveryStatus: Sendable, Equatable {
    case refreshing(lastUpdated: Date?, message: String? = nil)
    case updated(Date?)
    case partial(lastUpdated: Date?, message: String?)
    case failed(message: String?, lastUpdated: Date?)

    init?(runtime state: RuntimeCatalogDiscoveryState?) {
        guard let state else { return nil }
        switch state.phase {
        case .idle: return nil
        case .refreshing: self = .refreshing(lastUpdated: state.lastUpdated, message: state.message)
        case .completed: self = .updated(state.lastUpdated)
        case .partial: self = .partial(lastUpdated: state.lastUpdated, message: state.message)
        case .failed: self = .failed(message: state.message, lastUpdated: state.lastUpdated)
        }
    }

    init?(provider state: ProviderDiscoveryState?) {
        switch state {
        case nil, .inactive?: return nil
        case .checking?: self = .refreshing(lastUpdated: nil)
        case .ready?: self = .updated(nil)
        case .stale(_, let message)?: self = .partial(lastUpdated: nil, message: message)
        case .actionRequired(let message)?, .unavailable(let message)?:
            self = .failed(message: message, lastUpdated: nil)
        }
    }
}

/// Discovery progress per provider, which the catalog reports from two sources.
@MainActor
struct ModelCatalogFacts {
    let discoveryStatus: @MainActor (GenerationProvider) -> ModelDiscoveryStatus?

    static func live(catalog: ModelCatalog) -> ModelCatalogFacts {
        ModelCatalogFacts(discoveryStatus: { provider in
            ModelDiscoveryStatus(runtime: catalog.runtimeCatalogDiscovery[provider])
                ?? ModelDiscoveryStatus(provider: catalog.providerDiscovery[provider])
        })
    }
}

extension ModelEndpointMetadata {
    init(fal metadata: FalEndpointContract.Metadata) {
        self.init(
            displayName: metadata.displayName.isEmpty ? nil : metadata.displayName,
            category: metadata.category,
            groupKey: metadata.groupKey,
            status: metadata.status == .deprecated ? .deprecated : .active,
            replacement: metadata.replacement,
            retiresAt: metadata.retiresAt.flatMap(InternetDate.parse),
            releaseDate: metadata.releaseDate.flatMap(InternetDate.parse),
            providerTags: metadata.tags
        )
    }
}

/// Everything one index build reads, copied from the catalog so that the build can run on any thread.
struct ModelIndexInput: Sendable {
    let entries: [CatalogEntry]
    let offersByID: [String: [ProviderOffer]]
    let discoveredByProvider: [GenerationProvider: [CatalogEntry]]
    let providerDiscovery: [GenerationProvider: ProviderDiscoveryState]
    let activation: ProviderActivation
    let endpointContracts: ModelCatalog.EndpointContracts
    let now: Date

    func index() -> ModelCatalogIndex {
        let contracts = endpointContracts()
        let overview = ModelOverview.build(entries.map { entry in
            let fal = FalModelRegistry.model(for: entry.id)
            return ModelListingInput(
                entry: entry,
                schemaTask: fal?.schemaDialect.map { GenerationTask($0.task) },
                isWorldModel: MarbleModelRegistry.isMarbleModel(entry.id),
                metadata: contracts[entry.id].map { ModelEndpointMetadata(fal: $0.metadata) },
                promptInput: fal?.schemaDialect.map { $0.prompt != nil },
                generatesAudio: fal?.videoGeneratesAudio ?? false
            )
        }, store: .shared)
        var discovered: [String: [GenerationProvider: [CatalogEntry]]] = [:]
        for (provider, entries) in discoveredByProvider {
            for entry in entries { discovered[entry.id, default: [:]][provider, default: []].append(entry) }
        }
        var providers: [String: [GenerationProvider]] = [:]
        var runnable = Set<String>()
        for listing in overview.listings {
            let bindings = ProviderManifest.bindings(
                from: offersByID[listing.id] ?? ProviderManifest.defaultOffers(forModelId: listing.id), modelId: listing.id)
            let offered = Set(bindings.map(\.provider))
            providers[listing.id] = GenerationProvider.allCases.filter { offered.contains($0) }
            let active = ModelCatalog.settingsBindings(bindings, modelID: listing.id, kind: listing.kind, activation: activation,
                discoveredByProvider: discovered[listing.id] ?? [:], providerDiscovery: providerDiscovery)
            if !active.isEmpty { runnable.insert(listing.id) }
        }
        return ModelCatalogIndex(overview: overview, runnableIDs: runnable, providers: providers, now: now)
    }
}

/// One index of one catalog state: whoever needs it first computes it, everyone else gets that result.
final class ModelIndexBuild: Sendable {
    private let input: ModelIndexInput
    private let finished = OSAllocatedUnfairLock<ModelCatalogIndex?>(initialState: nil)

    init(input: ModelIndexInput) { self.input = input }

    func index() -> ModelCatalogIndex {
        finished.withLock { [input] stored in
            if let stored { return stored }
            let index = input.index()
            stored = index
            return index
        }
    }

    @concurrent
    func finish() async { _ = index() }
}

@MainActor
enum ModelCatalogOverview {
    /// Overview, tags and runnability for the catalog's current revision.
    static func index(catalog: ModelCatalog, activation: ProviderActivation) -> ModelCatalogIndex {
        catalog.index(activation: activation)
    }
}
