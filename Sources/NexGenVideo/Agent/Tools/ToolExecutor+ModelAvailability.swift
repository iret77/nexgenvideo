import Foundation

extension ToolExecutor {
    static let catalogStillLoading = "Model discovery is still running, and the catalog does not offer "
        + "what this call needs yet. Nothing was generated or charged. Do not call this tool again right "
        + "away: tell the user that the models are still loading. list_models shows when discovery has finished."

    /// Each need is a generation tool and the logical model it requests, if any.
    func awaitOfferedModels(_ needs: [(ToolName, String?)]) async throws {
        try await awaitCatalog { [self] in
            needs.allSatisfy { catalogOffersModel(for: $0.0, requested: $0.1) }
        }
    }

    /// Routes resolve against the current catalog unless an activated provider has published nothing yet.
    func awaitProviderCatalogs() async throws {
        try await awaitCatalog { [self] in
            !catalogDiscoveryProgress().awaitsFirstCatalog(in: modelCatalog)
        }
    }

    /// The requested model, or without one any model of the tool's kind, has a live activated offering.
    func catalogOffersModel(for tool: ToolName, requested logicalID: String?) -> Bool {
        let activation = providerActivation()
        func offered(_ id: String) -> Bool {
            !modelCatalog.settingsBindings(forModelID: id, activation: activation).isEmpty
        }
        if let logicalID { return offered(modelCatalog.internalId(forLogical: logicalID)) }
        switch tool {
        case .generateVideo: return modelCatalog.video.contains { offered($0.id) }
        case .generateImage: return modelCatalog.image.contains { offered($0.id) }
        case .generateAudio: return modelCatalog.audio.contains { offered($0.id) }
        case .upscaleMedia: return modelCatalog.upscale.contains { offered($0.id) }
        default: return true
        }
    }

    private func awaitCatalog(_ isUsable: @escaping @MainActor () -> Bool) async throws {
        guard await modelAvailability.waitUntilUsable(isUsable) != .stillLoading else {
            throw ToolError(Self.catalogStillLoading, kind: .hostBusy)
        }
        try await awaitModelIndex()
    }

    /// The call's only wait for the model index, before it checks anything.
    func awaitModelIndex() async throws {
        await modelCatalog.awaitIndex(gate: modelAvailability) { self.providerActivation() }
        try modelIndex()
    }

    /// The index every later decision of the call takes, for the providers active at that moment.
    @discardableResult
    func modelIndex() throws -> ModelCatalogIndex {
        try modelCatalog.requireIndex(activation: providerActivation())
    }
}
