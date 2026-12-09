import Foundation
import Observation
import os
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Catalog publication: unchanged results stay silent, progress never waits")
struct CatalogPublicationTests {
    /// True when `mutate` set a property that `read` observes; an equal value counts as a set.
    private func notifies(_ read: () -> Void, after mutate: () -> Void) -> Bool {
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            read()
        } onChange: {
            changed.withLock { $0 = true }
        }
        mutate()
        return changed.withLock { $0 }
    }

    @Test("an idle provider's repeated empty answer does not rebuild the catalog, a real change still does")
    func emptyRepeatDoesNotRebuild() throws {
        let catalog = ModelCatalog()
        catalog.load(entries: [])
        let entry = try #require(FalModelRegistry.model(for: "fal-ai/veo3")?.entry)

        #expect(notifies({ _ = catalog.byId }, after: { catalog.applyDiscovered([], for: .runway) }),
            "the first answer completes the provider and rebuilds once")
        #expect(!notifies({ _ = catalog.byId }, after: { catalog.applyDiscovered([], for: .runway) }))
        #expect(!notifies({ _ = catalog.byId }, after: { catalog.beginDirectDiscovery(for: .runway) }))
        #expect(notifies({ _ = catalog.byId }, after: { catalog.beginDirectDiscovery(for: .google) }))

        #expect(notifies({ _ = catalog.byId }, after: { catalog.applyDiscovered([entry], for: .fal) }))
        #expect(catalog.byId[entry.id] != nil)
        #expect(notifies({ _ = catalog.byId }, after: { catalog.applyDiscovered([], for: .fal) }),
            "clearing a provider's models still rebuilds")
        #expect(catalog.discoveredModelCount(for: .fal) == 0)
    }

    @Test("repeating a provider's discovery state publishes nothing")
    func repeatedDiscoveryStateIsSilent() {
        let catalog = ModelCatalog()
        let refreshing = RuntimeCatalogDiscoveryState(phase: .refreshing)
        let runtime = { _ = catalog.runtimeCatalogDiscovery }
        #expect(notifies(runtime, after: { catalog.setRuntimeCatalogDiscoveryState(refreshing, for: .fal) }))
        #expect(!notifies(runtime, after: { catalog.setRuntimeCatalogDiscoveryState(refreshing, for: .fal) }))
        #expect(notifies(runtime, after: { catalog.setRuntimeCatalogDiscoveryState(.idle, for: .fal) }))

        let provider = { _ = catalog.providerDiscovery }
        #expect(notifies(provider, after: { catalog.setProviderDiscoveryState(.checking, for: .runway) }))
        #expect(!notifies(provider, after: { catalog.setProviderDiscoveryState(.checking, for: .runway) }))
        #expect(notifies(provider, after: { catalog.setProviderDiscoveryState(.ready(modelCount: 3), for: .runway) }))
    }

    @Test("progress names the providers the running pass has not published yet")
    func progressNamesPendingProviders() {
        let running = CatalogDiscovery.progress(isRunning: true, checking: [.runway, .fal])
        #expect(running == CatalogDiscoveryProgress(isRunning: true, pendingProviders: [.fal, .runway]))
        #expect(CatalogDiscovery.progress(isRunning: false, checking: [.runway, .fal]) == .idle)
    }

    @Test("only a pending provider without any discovered models leaves the catalog unknown")
    func firstCatalogIsAwaitedOnlyWhileNothingIsKnown() throws {
        let catalog = ModelCatalog()
        let entry = try #require(FalModelRegistry.model(for: "fal-ai/veo3")?.entry)
        #expect(CatalogDiscovery.progress(isRunning: true, checking: [.fal]).awaitsFirstCatalog(in: catalog))
        catalog.applyDiscovered([entry], for: .fal)
        #expect(!CatalogDiscovery.progress(isRunning: true, checking: [.fal]).awaitsFirstCatalog(in: catalog),
            "a persisted listing is used while it refreshes")
        #expect(CatalogDiscovery.progress(isRunning: true, checking: [.fal, .runway]).awaitsFirstCatalog(in: catalog))
        #expect(!CatalogDiscovery.progress(isRunning: false, checking: [.fal, .runway]).awaitsFirstCatalog(in: catalog))
    }

    @Test("a provider re-checked in the background stays pending while it keeps its verified empty catalog")
    func revalidatedProviderStaysPending() {
        let catalog = ModelCatalog()
        let verified = ProviderDiscoveryState.ready(modelCount: 0)
        var checking: Set<GenerationProvider> = []
        let shown = CatalogDiscovery.beginChecking(
            .runway, current: verified, isConfigured: true, revalidating: true, pending: &checking
        )
        _ = CatalogDiscovery.beginChecking(
            .google, current: nil, isConfigured: false, revalidating: true, pending: &checking
        )
        catalog.setProviderDiscoveryState(shown, for: .runway)
        #expect(catalog.providerDiscovery[.runway] == verified)
        let progress = CatalogDiscovery.progress(isRunning: true, checking: checking)
        #expect(progress.pendingProviders == [.runway])
        #expect(progress.awaitsFirstCatalog(in: catalog))
    }
}
