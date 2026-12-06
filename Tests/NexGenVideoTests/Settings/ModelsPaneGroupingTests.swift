import Foundation
import Testing

@testable import NexGenVideo

@Suite("Models settings: setup rows, notices, search and discovery status")
struct ModelsPaneGroupingTests {
    private static func setup(_ ids: [String], index: ModelCatalogIndex = ModelSetupFixture.index()) throws -> ModelSetup {
        let state = ModelSetupState(index: index, choices: ModelSetupChoices(manual: [.videoFromText: ids]), protectedIDs: [])
        return try #require(state.setup(for: .videoFromText))
    }

    @Test("setup rows keep the stored order, mark the default and warn about models the agent skips")
    func setupRows() throws {
        let index = ModelSetupFixture.index()
        let rows = ModelsPaneProjection.setupRows(
            try Self.setup(["wan/3", "kling/v2-std", "veo/4", "missing/x"], index: index), index: index
        )
        #expect(rows.map(\.id) == ["wan/3", "kling/v2-std", "veo/4", "missing/x"])
        #expect(rows.map(\.isDefault) == [false, true, false, false])
        #expect(rows[0].warning == "Can't run")
        #expect(rows[1].warning == nil)
        #expect(rows[1].detail == "2 · Production")
        #expect(rows[2].warning == "Deprecated")
        #expect(rows[3].warning == "Not available")
        #expect(rows[3].displayName == "missing/x")

        let fallback = ModelsPaneProjection.setupRows(try Self.setup(["wan/3"], index: index), index: index)
        #expect(fallback.map(\.isDefault) == [false], "a fallback setup has no default of its own")
    }

    @Test("a manual setup that cannot run names the automatic choice it falls back to")
    func fallbackText() throws {
        let index = ModelSetupFixture.index()
        #expect(ModelsPaneProjection.fallbackText(try Self.setup(["kling/v2-std"], index: index), index: index) == nil)
        let text = try #require(ModelsPaneProjection.fallbackText(try Self.setup(["wan/3"], index: index), index: index))
        #expect(text.hasSuffix("seedance/2.5, kling/v3-pro, seedance/2.5-lite, kling/v3-std."))
        let nothing = ModelSetupFixture.index(ModelSetupFixture.base, unrunnable: Set(ModelSetupFixture.base.map(\.id)))
        let empty = try #require(ModelsPaneProjection.fallbackText(try Self.setup(["wan/3"], index: nothing), index: nothing))
        #expect(empty.hasPrefix("No model can run for this use case."))
    }

    @Test("an automatic change reads as old → new, or as added or removed models")
    func changeText() throws {
        let index = ModelSetupFixture.index(ModelSetupFixture.base + [ModelSetupFixture.klingFour])
        let replaced = try #require(ModelSetupChange(seen: ["seedance/2.5", "kling/v3-pro"], current: ["seedance/2.5", "kling/v4-pro"]))
        #expect(ModelsPaneProjection.changeText(replaced, index: index) == "Updated automatically: kling/v3-pro → kling/v4-pro.")
        let added = try #require(ModelSetupChange(seen: ["seedance/2.5"], current: ["seedance/2.5", "acme/x1"]))
        #expect(ModelsPaneProjection.changeText(added, index: index) == "Updated automatically: added acme/x1.")
        let removed = try #require(ModelSetupChange(seen: ["seedance/2.5", "acme/x1"], current: ["seedance/2.5"]))
        #expect(ModelsPaneProjection.changeText(removed, index: index) == "Updated automatically: removed acme/x1.")
        #expect(ModelSetupChange(seen: ["a", "b"], current: ["b", "a"]) == nil, "a reorder alone is no change")
    }

    @Test("the mode line and the Automatic button follow the setup's mode")
    func modeAndAutomaticButton() throws {
        let manual = try Self.setup(["kling/v2-std"])
        let automatic = try #require(ModelSetupState(index: ModelSetupFixture.index(), choices: ModelSetupChoices(),
            protectedIDs: []).setup(for: .videoFromText))
        #expect(automatic.mode == .automatic)
        #expect(ModelsPaneProjection.modeText(automatic).hasPrefix("Automatic."))
        #expect(ModelsPaneProjection.modeText(manual).hasPrefix("Manual."))
        #expect(!ModelsPaneProjection.canResetToAutomatic(automatic))
        #expect(ModelsPaneProjection.canResetToAutomatic(manual))
    }

    @Test("search matches a setup by use case or by any member's name, family, endpoint or provider")
    func setupSearch() throws {
        let listings = ModelSetupFixture.base
        let index = ModelCatalogIndex(
            overview: ModelOverview(listings: listings, hiddenIDs: []),
            runnableIDs: Set(listings.map(\.id)).subtracting(ModelSetupFixture.unrunnable),
            providers: ["kling/v2-std": [.runway]],
            now: Date()
        )
        let setup = try Self.setup(["kling/v2-std", "seedance/2.0"], index: index)
        func matches(_ query: String) -> Bool { ModelsPaneProjection.setupMatches(setup, query: query, index: index) }
        #expect(matches(""))
        #expect(matches("  text to VIDEO "))
        #expect(matches("seedance"))
        #expect(matches(GenerationProvider.runway.displayName))
        #expect(!matches("veo"))
    }

    @Test("Add Model lists runnable models first, then newest, best known, by name, and applies tag filters")
    func addCandidates() {
        let index = ModelSetupFixture.index()
        let pool = index.listings(serving: .videoFromText)
        #expect(ModelsPaneProjection.addCandidates(pool, index: index, filter: ModelTagFilter()).map(\.id) == [
            "seedance/2.5", "acme/relight", "acme/x1", "kling/v3-pro", "kling/v3-std", "seedance/2.5-lite",
            "kling/v2-std", "seedance/2.0", "veo/4", "wan/3",
        ])
        var tools = ModelTagFilter()
        tools.kinds = [.tool]
        #expect(ModelsPaneProjection.addCandidates(pool, index: index, filter: tools).map(\.id) == ["acme/relight"])
        var draft = ModelTagFilter()
        draft.tiers = [.draft]
        draft.statuses = [.newest]
        #expect(ModelsPaneProjection.addCandidates(pool, index: index, filter: draft).map(\.id) == ["seedance/2.5-lite"])
    }

    @Test("discovery states map to one status line per provider")
    func discoveryLines() {
        let now = Date()
        let refreshing = ModelsPaneProjection.discoveryLine(.refreshing(lastUpdated: nil), now: now)
        #expect(refreshing.label == "Refreshing…")
        #expect(refreshing.tone == .neutral)
        #expect(refreshing.detail == nil)
        let waiting = ModelsPaneProjection.discoveryLine(.refreshing(lastUpdated: nil, message: "Rate limited."), now: now)
        #expect(waiting.label == "Refreshing…")
        #expect(waiting.tone == .neutral)
        #expect(waiting.detail == "Rate limited.")
        let upToDate = ModelsPaneProjection.discoveryLine(.updated(nil), now: now)
        #expect(upToDate.label == "Up to date")
        #expect(upToDate.tone == .success)
        #expect(ModelsPaneProjection.discoveryLine(.updated(now), now: now).label.hasPrefix("Updated "))
        let partial = ModelsPaneProjection.discoveryLine(.partial(lastUpdated: nil, message: "3 schemas skipped."), now: now)
        #expect(partial.label == "Partially updated")
        #expect(partial.tone == .warning)
        #expect(partial.detail == "3 schemas skipped.")
        let failed = ModelsPaneProjection.discoveryLine(.failed(message: "Key rejected.", lastUpdated: now), now: now)
        #expect(failed.label == "Refresh failed")
        #expect(failed.tone == .error)
        #expect(failed.detail?.hasPrefix("Key rejected. Last updated ") == true)
    }

    @Test("runtime discovery state wins over provider state and idle shows nothing")
    func discoveryStatusMapping() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ModelDiscoveryStatus(runtime: .idle) == nil)
        #expect(ModelDiscoveryStatus(runtime: RuntimeCatalogDiscoveryState(phase: .refreshing, lastUpdated: date))
            == .refreshing(lastUpdated: date))
        #expect(ModelDiscoveryStatus(runtime: RuntimeCatalogDiscoveryState(phase: .refreshing, message: "w"))
            == .refreshing(lastUpdated: nil, message: "w"))
        #expect(ModelDiscoveryStatus(runtime: RuntimeCatalogDiscoveryState(phase: .completed, lastUpdated: date))
            == .updated(date))
        #expect(ModelDiscoveryStatus(runtime: RuntimeCatalogDiscoveryState(phase: .partial, message: "m"))
            == .partial(lastUpdated: nil, message: "m"))
        #expect(ModelDiscoveryStatus(runtime: RuntimeCatalogDiscoveryState(phase: .failed, message: "x"))
            == .failed(message: "x", lastUpdated: nil))
        #expect(ModelDiscoveryStatus(provider: .inactive) == nil)
        #expect(ModelDiscoveryStatus(provider: .checking) == .refreshing(lastUpdated: nil))
        #expect(ModelDiscoveryStatus(provider: .unavailable("down")) == .failed(message: "down", lastUpdated: nil))
    }

    @MainActor
    @Test("the live facts read each provider's discovery state from the catalog")
    func liveFactsWiring() {
        let catalog = ModelCatalog()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        catalog.setRuntimeCatalogDiscoveryState(
            RuntimeCatalogDiscoveryState(phase: .partial, lastUpdated: date, message: "2 skipped"), for: .fal
        )
        catalog.setProviderDiscoveryState(.checking, for: .higgsfield)
        let facts = ModelCatalogFacts.live(catalog: catalog)
        #expect(facts.discoveryStatus(.fal) == .partial(lastUpdated: date, message: "2 skipped"))
        #expect(facts.discoveryStatus(.higgsfield) == .refreshing(lastUpdated: nil))
        #expect(facts.discoveryStatus(.elevenlabs) == nil)
    }

    @MainActor
    @Test("a fal rate-limit wait explains a running refresh but never overwrites a finished one")
    func falRateLimitWaitNotice() {
        let catalog = ModelCatalog()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        catalog.setRuntimeCatalogDiscoveryState(RuntimeCatalogDiscoveryState(phase: .refreshing, lastUpdated: date), for: .fal)
        CatalogDiscovery.showFalRateLimitWait(FalRuntimeCatalog.rateLimitWaitMessage, catalog: catalog)
        #expect(catalog.runtimeCatalogDiscovery[.fal] == RuntimeCatalogDiscoveryState(
            phase: .refreshing, lastUpdated: date, message: FalRuntimeCatalog.rateLimitWaitMessage
        ))

        let finished = RuntimeCatalogDiscoveryState(phase: .completed, lastUpdated: date)
        catalog.setRuntimeCatalogDiscoveryState(finished, for: .fal)
        CatalogDiscovery.showFalRateLimitWait(FalRuntimeCatalog.rateLimitWaitMessage, catalog: catalog)
        #expect(catalog.runtimeCatalogDiscovery[.fal] == finished)
    }
}
