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
        #expect(catalog.discoveredModalities(for: .fal) == "Video")
        #expect(notifies({ _ = catalog.discoveredModalities(for: .fal) }, after: { catalog.applyDiscovered([], for: .fal) }))
        catalog.applyDiscovered([entry], for: .fal)
        #expect(catalog.discoveredModalities(for: .higgsfield) == nil)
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

    @MainActor final class PassLog {
        var events: [String] = []
        var checking: Set<GenerationProvider> = []
        var queued = false
    }

    @Test("a pass names its pending providers before the request returns, a queued pass before it runs")
    func passNamesPendingProvidersWhenItStarts() async {
        let catalog = ModelCatalog()
        let log = PassLog()
        CatalogDiscovery.runPasses(
            begin: { () -> Int in
                log.queued = false
                log.events.append("begin")
                log.checking = [.runway]
                return log.events.count
            },
            run: { (_: Int) in
                log.events.append("run")
                if log.events.count == 2 { log.queued = true }
                await Task.yield()
                log.checking = []
            },
            isQueued: { log.queued },
            ended: { log.events.append("ended") }
        )
        #expect(log.events == ["begin"], "the pass starts before the request returns")
        #expect(CatalogDiscovery.progress(isRunning: true, checking: log.checking).awaitsFirstCatalog(in: catalog),
            "a call that checks the catalog at once waits for the provider the pass is about to publish")
        for _ in 0..<10_000 where log.events.last != "ended" { await Task.yield() }
        #expect(log.events == ["begin", "run", "begin", "run", "ended"])
    }

    @Test("a starting pass names every set-up provider pending, also one that keeps a verified empty catalog")
    func passStartNamesSetUpProviders() {
        let catalog = ModelCatalog()
        catalog.setProviderDiscoveryState(.ready(modelCount: 0), for: .runway)
        let now = Date()
        let keys: Set<GenerationProvider> = [.fal, .runway, .elevenlabs]
        let access = CatalogDiscovery.ProviderAccess(
            hasMCPConfig: { $0 == .higgsfield || $0 == .ace },
            hasOAuthSignIn: { $0 == .higgsfield },
            hasKey: { keys.contains($0) }
        )
        let start = CatalogDiscovery.passStart(
            credentialGeneration: 7,
            forced: false,
            runtimeListingPasses: [.elevenlabs: .init(credentialGeneration: 7, completedAt: now)],
            now: now,
            catalog: catalog,
            access: access
        )

        #expect(start.pending == [.fal, .runway, .higgsfield, .ace])
        #expect(!start.providers.contains(.elevenlabs), "a fresh listing is reused")
        #expect(start.configuredOAuthProviders == [.higgsfield])
        #expect(start.providerStates[.runway] == .ready(modelCount: 0))
        #expect(start.providerStates[.google] == .inactive)
        #expect(start.providerStates[.higgsfield] == .checking)
        #expect(start.providerStates[.openart] == .inactive)
        #expect(start.providerStates[.ace] == .checking)
        #expect(start.directDiscoveries == [.fal, .runway])
        #expect(start.refreshingListings == [.fal])
        #expect(CatalogDiscovery.progress(isRunning: true, checking: start.pending).awaitsFirstCatalog(in: catalog))

        CatalogDiscovery.showChecking(start, in: catalog)
        #expect(catalog.providerDiscovery[.runway] == .ready(modelCount: 0))
        #expect(catalog.providerDiscovery[.higgsfield] == .checking)
        #expect(catalog.runtimeCatalogDiscovery[.fal]?.phase == .refreshing)
        #expect(catalog.runtimeCatalogDiscovery[.elevenlabs] == nil)
    }
}
