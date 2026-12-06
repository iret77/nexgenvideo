import Foundation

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

/// Runtime facts the catalog itself does not carry: provider listing metadata and discovery progress.
@MainActor
struct ModelCatalogFacts {
    let endpointMetadata: @MainActor (String) -> ModelEndpointMetadata?
    let discoveryStatus: @MainActor (GenerationProvider) -> ModelDiscoveryStatus?

    init(
        endpointMetadata: @escaping @MainActor (String) -> ModelEndpointMetadata? = { _ in nil },
        discoveryStatus: @escaping @MainActor (GenerationProvider) -> ModelDiscoveryStatus? = { _ in nil }
    ) {
        self.endpointMetadata = endpointMetadata
        self.discoveryStatus = discoveryStatus
    }

    /// The single wiring point between provider discovery and the model overview, Settings and list_models.
    static func live(catalog: ModelCatalog, falRuntime: FalRuntimeCatalog = .shared) -> ModelCatalogFacts {
        ModelCatalogFacts(
            endpointMetadata: { id in
                falRuntime.snapshot()?.contracts[id].map { ModelEndpointMetadata(fal: $0.metadata) }
            },
            discoveryStatus: { provider in
                ModelDiscoveryStatus(runtime: catalog.runtimeCatalogDiscovery[provider])
                    ?? ModelDiscoveryStatus(provider: catalog.providerDiscovery[provider])
            }
        )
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
            retiresAt: Self.date(metadata.retiresAt),
            releaseDate: Self.date(metadata.releaseDate),
            providerTags: metadata.tags
        )
    }

    static func date(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: text) ?? fractional.date(from: text)
    }
}

@MainActor
enum ModelCatalogOverview {
    static func inputs(catalog: ModelCatalog, facts: ModelCatalogFacts) -> [ModelListingInput] {
        let entries = catalog.image.map(\.entry) + catalog.video.map(\.entry)
            + catalog.audio.map(\.entry) + catalog.upscale.map(\.entry)
        return entries.map { entry in
            let fal = FalModelRegistry.model(for: entry.id)
            return ModelListingInput(
                entry: entry,
                schemaTask: fal?.schemaDialect.map { GenerationTask($0.task) },
                isWorldModel: MarbleModelRegistry.isMarbleModel(entry.id),
                metadata: facts.endpointMetadata(entry.id),
                promptInput: fal?.schemaDialect.map { $0.prompt != nil },
                generatesAudio: fal?.videoGeneratesAudio ?? false
            )
        }
    }

    static func overview(
        catalog: ModelCatalog,
        facts: ModelCatalogFacts,
        store: ModelKnowledgeStore = .shared
    ) -> ModelOverview {
        ModelOverview.build(inputs(catalog: catalog, facts: facts), store: store)
    }

    /// Settings' notion of runnable: an active provider offers a live binding.
    static func runnableIDs(
        in overview: ModelOverview,
        catalog: ModelCatalog,
        activation: ProviderActivation
    ) -> Set<String> {
        Set(overview.listings.filter {
            !catalog.settingsBindings(forModelID: $0.id, activation: activation).isEmpty
        }.map(\.id))
    }

    /// Overview, tags and runnability for the catalog's current revision.
    static func index(
        catalog: ModelCatalog,
        activation: ProviderActivation,
        facts: ModelCatalogFacts? = nil,
        store: ModelKnowledgeStore = .shared,
        now: Date = Date()
    ) -> ModelCatalogIndex {
        let current = overview(catalog: catalog, facts: facts ?? .live(catalog: catalog), store: store)
        var providers: [String: [GenerationProvider]] = [:]
        for listing in current.listings {
            let offered = Set(ProviderManifest.bindings(forModelId: listing.id, catalog: catalog).map(\.provider))
            providers[listing.id] = GenerationProvider.allCases.filter { offered.contains($0) }
        }
        return ModelCatalogIndex(
            overview: current,
            runnableIDs: runnableIDs(in: current, catalog: catalog, activation: activation),
            providers: providers,
            now: now
        )
    }
}
