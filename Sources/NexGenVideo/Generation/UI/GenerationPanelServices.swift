import Foundation

@MainActor
struct GenerationPanelServices {
    let catalog: ModelCatalog
    let preferences: ModelPreferences
    let activation: () -> ProviderActivation
    let quoteLoader: GenerationBudgetGuard.QuoteLoader
    private(set) var project: EditorViewModel?

    init(catalog: ModelCatalog, preferences: ModelPreferences, activation: @escaping () -> ProviderActivation,
         quoteLoader: @escaping GenerationBudgetGuard.QuoteLoader) {
        self.catalog = catalog
        self.preferences = preferences
        self.activation = activation
        self.quoteLoader = quoteLoader
    }

    static var live: Self {
        .init(catalog: .shared, preferences: .shared, activation: { .current() }, quoteLoader: LiveGenerationPricing.quote)
    }

    /// The same services for the work of one project, whose routes and choices count as enabled.
    func scoped(to project: EditorViewModel) -> Self {
        var services = self
        services.project = project
        return services
    }

    func isEnabled(_ modelID: String) -> Bool { preferences.isEnabled(modelID, in: project) }

    func canRun(_ modelID: String) -> Bool {
        isEnabled(modelID) && target(modelID).binding != nil
    }

    func target(_ modelID: String, sourceVideo: Bool? = nil, preferred: ResolvedGenerationTarget? = nil) -> ResolvedGenerationTarget {
        let available = ProviderManifest.bindings(forModelId: modelID, catalog: catalog).filter {
            GenerationService.videoBindingIsCompatible($0, requiringSourceVideo: sourceVideo)
        }
        let active = activation()
        let previous = preferred.flatMap { target in
            available.first { target.modelId == modelID && $0.provider == target.provider && $0.transport == target.transport
                && ($0.providerRef ?? modelID) == target.endpoint && $0.modelParam == target.binding?.modelParam
                && active.isActive($0.provider, $0.transport) }
        }
        let binding = previous ?? ProviderResolver.resolve(bindings: available, activation: active, effectiveCost: ProviderManifest.effectiveCost)
        return ResolvedGenerationTarget(modelId: modelID,
            provider: binding?.provider ?? ProviderManifest.nominalProvider(forModelId: modelID),
            endpoint: binding?.providerRef ?? modelID, binding: binding)
    }

    func upscaleSelections(for asset: MediaAsset, duration: Double? = nil) -> [UpscaleSelection] {
        UpscaleModelConfig.availableModels(in: catalog.upscale, for: asset.type,
            isEnabled: isEnabled, canRun: canRun).flatMap {
                $0.selections(sourceType: asset.type, sourceWidth: asset.sourceWidth, sourceHeight: asset.sourceHeight,
                    durationSeconds: duration ?? asset.duration)
            }
    }

    func awaitModelIndex() async { await catalog.awaitIndex { activation() } }

    func isCurrent(_ target: ResolvedGenerationTarget) throws -> Bool {
        let active = activation()
        try catalog.requireIndex(activation: active)
        guard isEnabled(target.modelId), let binding = target.binding else { return false }
        return active.isActive(binding.provider, binding.transport)
            && ProviderManifest.bindings(forModelId: target.modelId, catalog: catalog).contains(binding)
    }

    func videoTarget(_ modelID: String, hasSource: Bool, preferred: ResolvedGenerationTarget? = nil) -> ResolvedGenerationTarget {
        let selected = target(modelID, sourceVideo: hasSource, preferred: preferred)
        return selected.binding == nil ? target(modelID, sourceVideo: !hasSource, preferred: preferred) : selected
    }
}
