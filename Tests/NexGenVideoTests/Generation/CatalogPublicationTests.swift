import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Catalog publication: unchanged results stay silent, progress never waits")
struct CatalogPublicationTests {
    @Test("progress names the providers the running pass has not published yet")
    func progressNamesPendingProviders() {
        let catalog = ModelCatalog()
        catalog.setRuntimeCatalogDiscoveryState(RuntimeCatalogDiscoveryState(phase: .refreshing), for: .fal)
        catalog.setRuntimeCatalogDiscoveryState(RuntimeCatalogDiscoveryState(phase: .completed), for: .elevenlabs)
        catalog.setProviderDiscoveryState(.checking, for: .runway)
        catalog.setProviderDiscoveryState(.ready(modelCount: 2), for: .google)

        let running = CatalogDiscovery.progress(isRunning: true, catalog: catalog)
        #expect(running == CatalogDiscoveryProgress(isRunning: true, pendingProviders: [.fal, .runway]))
        #expect(CatalogDiscovery.progress(isRunning: false, catalog: catalog) == .idle)
    }
}
