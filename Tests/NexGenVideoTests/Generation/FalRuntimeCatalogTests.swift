import Foundation
import Testing

@testable import NexGenVideo

@Suite("fal runtime catalog store")
struct FalRuntimeCatalogTests {
    private static func discovery(_ fixtures: [String], partial: Bool = false) throws -> FalCatalogDiscovery {
        var discovery = FalCatalogDiscovery()
        for fixture in fixtures {
            let contract = try FalEndpointSchemaFixtures.contract(fixture)
            discovery.liveEndpoints[contract.endpointID] = FalListedEndpoint(
                endpointID: contract.endpointID,
                category: contract.metadata.category,
                updatedAt: contract.metadata.updatedAt
            )
            discovery.contracts[contract.endpointID] = contract
        }
        if partial { discovery.markPartial("test partial pass") }
        return discovery
    }

    private static func temporaryStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FalRuntimeCatalogTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("FalRuntimeCatalog.json", isDirectory: false)
    }

    @Test("A curated model resolves before a runtime model, and an uncovered endpoint resolves from the store")
    func curatedResolvesBeforeRuntime() throws {
        let store = FalRuntimeCatalog(storeURL: nil)
        store.apply(try Self.discovery(["fal-ai_topaz_upscale_video", "fal-ai_veo3.1"]))

        let curated = try #require(FalModelRegistry.model(for: "fal-ai/topaz/upscale/video", runtime: store))
        #expect(curated.schemaDialect == nil)
        #expect(store.model(for: "fal-ai/topaz/upscale/video") == nil)

        let runtime = try #require(FalModelRegistry.model(for: "fal-ai/veo3.1", runtime: store))
        #expect(runtime.schemaDialect?.endpointID == "fal-ai/veo3.1")
        #expect(try #require(runtime.entry.offers).map(\.provider) == [.fal])
        #expect(FalModelRegistry.model(for: "fal-ai/veo3.1", runtime: FalRuntimeCatalog(storeURL: nil)) == nil)
    }

    @Test("The last-known-good catalog survives a restart and is published again")
    func lastKnownGoodRoundTrip() throws {
        let url = Self.temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        FalRuntimeCatalog(storeURL: url).apply(try Self.discovery(["fal-ai_veo3.1", "minimax_h3_reference-to-video"]))

        let restarted = FalRuntimeCatalog(storeURL: url)
        let publication = restarted.publication()

        #expect(restarted.model(for: "fal-ai/veo3.1")?.schemaDialect != nil)
        #expect(restarted.model(for: "minimax/h3/reference-to-video")?.schemaDialect != nil)
        #expect(publication.entries.contains { $0.id == "fal-ai/veo3.1" })
        #expect(publication.liveEndpointIDs == ["fal-ai/veo3.1", "minimax/h3/reference-to-video"])
        #expect(restarted.discoveryState().phase == .completed)
        #expect(restarted.discoveryState().lastUpdated != nil)
    }

    @Test("A snapshot saved before gone ids were remembered still loads as last-known-good")
    func snapshotWithoutGoneIDsLoads() throws {
        let url = Self.temporaryStoreURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let legacy = FalRuntimeCatalogSnapshot(
            savedAt: Date(timeIntervalSinceReferenceDate: 820_000_000),
            hasCompletedPass: true,
            liveEndpoints: ["fal-ai/kept": FalListedEndpoint(endpointID: "fal-ai/kept")],
            contracts: [:],
            unusableSchemas: [:]
        )
        let data = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: data, as: UTF8.self).contains("goneEndpointIDs"))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)

        #expect(FalRuntimeCatalog(storeURL: url).snapshot() == legacy)
    }

    @Test("A 404-proven id is remembered until it expires or fal lists it again")
    func goneIDsExpireOrClearWhenListed() {
        let store = FalRuntimeCatalog(storeURL: nil)
        let start = Date(timeIntervalSinceReferenceDate: 820_000_000)
        var proven = FalCatalogDiscovery()
        proven.liveEndpoints["fal-ai/kept"] = FalListedEndpoint(endpointID: "fal-ai/kept")
        proven.missingEndpointIDs = ["fal-ai/gone", "fal-ai/returns"]
        store.apply(proven, now: start)
        #expect(store.snapshot()?.goneEndpointIDs == ["fal-ai/gone": start, "fal-ai/returns": start])
        #expect(!store.knownEndpointIDs(extra: ["fal-ai/gone"], now: start).contains("fal-ai/gone"))

        var relisted = FalCatalogDiscovery()
        relisted.liveEndpoints["fal-ai/kept"] = FalListedEndpoint(endpointID: "fal-ai/kept")
        relisted.liveEndpoints["fal-ai/returns"] = FalListedEndpoint(endpointID: "fal-ai/returns")
        store.apply(relisted, now: start.addingTimeInterval(60))
        #expect(store.snapshot()?.goneEndpointIDs == ["fal-ai/gone": start])

        let expired = start.addingTimeInterval(FalRuntimeCatalog.goneEndpointLifetime)
        #expect(store.knownEndpointIDs(extra: ["fal-ai/gone"], now: expired).contains("fal-ai/gone"))
        store.apply(relisted, now: expired)
        #expect(store.snapshot()?.goneEndpointIDs == [:])
    }

    @Test("A partial pass adds endpoints, removes only 404-proven ones, and never gates on its own")
    func partialPassNeverShrinks() throws {
        let store = FalRuntimeCatalog(storeURL: nil)
        let firstPartial = store.apply(try Self.discovery(["fal-ai_veo3.1"], partial: true))
        #expect(firstPartial.liveEndpointIDs == nil)
        #expect(firstPartial.state.phase == .partial)

        store.apply(try Self.discovery(["fal-ai_veo3.1", "fal-ai_veo3.1_first-last-frame-to-video"]))
        var partial = try Self.discovery(["fal-ai_kling-video_v3_pro_image-to-video"], partial: true)
        partial.missingEndpointIDs = ["fal-ai/veo3.1/first-last-frame-to-video"]
        let publication = store.apply(partial)

        #expect(publication.liveEndpointIDs == [
            "fal-ai/veo3.1",
            "fal-ai/kling-video/v3/pro/image-to-video",
        ])
        #expect(store.model(for: "fal-ai/veo3.1") != nil)
        #expect(store.model(for: "fal-ai/veo3.1/first-last-frame-to-video") == nil)
        #expect(publication.state.phase == .partial)
    }

    @Test("An endpoint without a usable schema is excluded with its reason instead of listed")
    func unusableSchemaIsExcludedWithReason() throws {
        let store = FalRuntimeCatalog(storeURL: nil)
        var discovery = FalCatalogDiscovery()
        discovery.liveEndpoints["fal-ai/broken"] = FalListedEndpoint(endpointID: "fal-ai/broken", updatedAt: "x")
        discovery.unusableSchemas["fal-ai/broken"] = FalUnusableSchema(updatedAt: "x", reason: "its OpenAPI schema is unusable")
        let publication = store.apply(discovery)

        #expect(store.model(for: "fal-ai/broken") == nil)
        #expect(!publication.entries.contains { $0.id == "fal-ai/broken" })
        #expect(store.exclusions() == [FalSchemaExclusion(endpointID: "fal-ai/broken", reason: "its OpenAPI schema is unusable")])
    }

    @Test("Known endpoint ids include curated aliases and the bundled unlisted seed without duplicates")
    func knownEndpointIDsCoverCuratedAndExtraIDs() {
        let store = FalRuntimeCatalog(storeURL: nil)
        let known = store.knownEndpointIDs(extra: ["fal-ai/veo3.1", "fal-ai/veo3.1", "fal-ai/nano-banana/edit"])

        #expect(known.contains("fal-ai/topaz/upscale/video"))
        #expect(known.contains("fal-ai/nano-banana/edit"))
        #expect(known.filter { $0 == "fal-ai/veo3.1" }.count == 1)
        #expect(Set(known).count == known.count)
        #expect(!FalRuntimeCatalog.bundledUnlistedEndpointIDs.isEmpty)
    }
}

@Suite("fal and ElevenLabs listing freshness")
struct RuntimeListingFreshnessTests {
    @MainActor
    @Test("A listing younger than an hour for the same key satisfies a refresh that does not force one")
    func listingFreshnessWindow() {
        let now = Date()
        let pass = CatalogDiscovery.RuntimeListingPass(
            credentialGeneration: 7,
            completedAt: now.addingTimeInterval(-50 * 60)
        )

        #expect(CatalogDiscovery.runtimeListingIsFresh(pass, credentialGeneration: 7, now: now))
        #expect(!CatalogDiscovery.runtimeListingIsFresh(pass, credentialGeneration: 8, now: now))
        #expect(!CatalogDiscovery.runtimeListingIsFresh(
            pass, credentialGeneration: 7, now: now.addingTimeInterval(11 * 60)
        ))
        #expect(!CatalogDiscovery.runtimeListingIsFresh(nil, credentialGeneration: 7, now: now))
    }
}

@Suite("fal live-set gating")
struct FalLiveSetGatingTests {
    private static func video(_ id: String, offers: [ProviderOffer]) -> CatalogEntry {
        CatalogEntry(
            id: id, kind: .video, displayName: id, allowedEndpoints: [id], responseShape: .video,
            uiCapabilities: .video(VideoCaps(
                durations: [5], resolutions: nil, aspectRatios: ["16:9"],
                supportsFirstFrame: true, supportsLastFrame: false,
                maxReferenceImages: 1, maxReferenceVideos: 0, maxReferenceAudios: 0, maxTotalReferences: 1,
                maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil,
                framesAndReferencesExclusive: false, referenceTagNoun: "image",
                requiresSourceVideo: false, requiresReferenceImage: false
            )),
            offers: offers
        )
    }

    private static func audio(_ id: String, offers: [ProviderOffer]) -> CatalogEntry {
        CatalogEntry(
            id: id, kind: .audio, displayName: id, allowedEndpoints: [id], responseShape: .audio,
            uiCapabilities: .audio(FalModelRegistry.ttsCaps), offers: offers
        )
    }

    private static func upscale(_ id: String) throws -> CatalogEntry {
        try #require(FalModelRegistry.entries.first { $0.id == id })
    }

    @MainActor
    @Test("After a completed pass, fal offers whose endpoint is gone disappear for video, audio and upscale")
    func completedPassGatesEveryModality() throws {
        let liveVideo = Self.video("fal-ai/live-video", offers: [ProviderOffer(provider: .fal, providerRef: "fal-ai/live-video")])
        let goneVideo = Self.video("fal-ai/gone-video", offers: [ProviderOffer(provider: .fal, providerRef: "fal-ai/gone-video")])
        let dualAudio = Self.audio("fal-ai/elevenlabs/sound-effects", offers: [
            ProviderOffer(provider: .elevenlabs, providerRef: "fal-ai/elevenlabs/sound-effects"),
            ProviderOffer(provider: .fal, providerRef: "fal-ai/elevenlabs/sound-effects"),
        ])
        let goneUpscale = try Self.upscale("fal-ai/topaz/upscale/video")
        let live: Set<String> = ["fal-ai/live-video"]

        let gated = ModelCatalog.gatingCompletedDirectProviders(
            in: [liveVideo, goneVideo, dualAudio, goneUpscale],
            completedProviders: [.fal],
            liveEndpointIDsByProvider: [.fal: live]
        )

        #expect(gated.map(\.id) == ["fal-ai/live-video", "fal-ai/elevenlabs/sound-effects"])
        #expect(try #require(gated.last?.offers).map(\.provider) == [.elevenlabs])
    }

    @MainActor
    @Test("Without a completed pass, a partial or failed refresh keeps every non-image fal offer")
    func partialPassKeepsBaseOffers() throws {
        let goneVideo = Self.video("fal-ai/gone-video", offers: [ProviderOffer(provider: .fal, providerRef: "fal-ai/gone-video")])
        let audio = Self.audio("fal-ai/stable-audio", offers: [ProviderOffer(provider: .fal, providerRef: "fal-ai/stable-audio")])
        let upscale = try Self.upscale("fal-ai/topaz/upscale/video")
        let store = FalRuntimeCatalog(storeURL: nil)
        var partial = FalCatalogDiscovery()
        partial.liveEndpoints["fal-ai/live-video"] = FalListedEndpoint(endpointID: "fal-ai/live-video")
        partial.markPartial("rate limited")
        let publication = store.apply(partial)
        #expect(publication.liveEndpointIDs == nil)

        let gated = ModelCatalog.gatingCompletedDirectProviders(
            in: [goneVideo, audio, upscale],
            completedProviders: [.fal],
            liveEndpointIDsByProvider: publication.liveEndpointIDs.map { [GenerationProvider.fal: $0] } ?? [:]
        )

        #expect(gated.map(\.id) == ["fal-ai/gone-video", "fal-ai/stable-audio", "fal-ai/topaz/upscale/video"])
        #expect(gated.allSatisfy { $0.offers?.contains { $0.provider == .fal } == true })
    }

    @Test("Live curated entries of every modality carry the fal offer for the live endpoint")
    func liveEntriesCoverEveryModality() {
        let entries = FalModelRegistry.liveEntries(availableModelIds: [
            "fal-ai/topaz/upscale/video", "fal-ai/stable-audio", "fal-ai/nano-banana/edit",
        ])
        #expect(Set(entries.map(\.id)) == [
            "fal-ai/topaz/upscale/video", "fal-ai/stable-audio", "fal-ai/gemini-25-flash-image/edit",
        ])
        #expect(entries.first { $0.id == "fal-ai/gemini-25-flash-image/edit" }?.offers?.first?.providerRef
            == "fal-ai/nano-banana/edit")
        #expect(FalModelRegistry.discoveredEntries(availableModelIds: ["fal-ai/topaz/upscale/video"]).isEmpty)
    }
}
