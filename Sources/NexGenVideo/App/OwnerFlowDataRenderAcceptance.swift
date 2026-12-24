import AppKit
import AVFoundation
import Foundation
import NexGenEngine

/// The isolated provider of the owner flows' generated media.
extension OwnerFlowData {
    /// The in-process HTTP provider of the generated media; it never reaches the network.
    @MainActor final class Simulator {
        let route: Route
        let session: URLSession

        init(route: Route) {
            self.route = route
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MusicvideoGenerationHTTP.self]
            configuration.timeoutIntervalForRequest = 10
            session = URLSession(configuration: configuration)
        }

        func close() { session.invalidateAndCancel(); MusicvideoGenerationHTTP.clear() }

        func configure(editor: EditorViewModel) {
            let activation = route.activation
            editor.generationService.reconciliation = ProviderRunReconciliation(session: session,
                providerKey: { $0 == .fal ? "simulator-only-key" : nil }, falCharge: { _, _, _ in nil })
            editor.generationBatchCoordinator.catalogReadiness = {}
            editor.generationBatchCoordinator.providerActivation = { activation }
            editor.generationBatchCoordinator.modelCatalog = route.catalog
            editor.generationBatchCoordinator.quoteLoader = { _, _ in
                throw GenerationBackendError.transport("The isolated acceptance provider has no live price.")
            }
        }
    }
}
