import Foundation
import os
import Testing

@testable import NexGenVideo

@Suite("Model index")
@MainActor
struct ModelIndexTests {
    /// The threads the index was built on; one build reads the endpoint contracts exactly once.
    private final class Builds: Sendable {
        private let threads = OSAllocatedUnfairLock(initialState: [Bool]())
        var onMain: [Bool] { threads.withLock { $0 } }

        @discardableResult
        func record() -> Int {
            let isMain = Thread.isMainThread
            return threads.withLock { $0.append(isMain); return $0.count }
        }
    }

    /// As many models as fal.ai and the connected providers list together.
    private static let fullSize = 1_200
    private static let fal = ProviderActivation(active: [.init(provider: .fal, transport: .api)])

    nonisolated private static func id(_ index: Int) -> String { "fal-ai/synthetic-\(index)/text-to-video" }

    nonisolated private static func entry(_ index: Int) -> CatalogEntry {
        CatalogEntry(
            id: id(index), kind: .video, displayName: "Synthetic \(index)", allowedEndpoints: [id(index)], responseShape: .video,
            uiCapabilities: .video(VideoCaps(
                durations: [5], resolutions: nil, aspectRatios: ["16:9"], supportsFirstFrame: false, supportsLastFrame: false,
                maxReferenceImages: 0, maxReferenceVideos: 0, maxReferenceAudios: 0, maxTotalReferences: nil,
                maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil, framesAndReferencesExclusive: false,
                referenceTagNoun: "image", requiresSourceVideo: false, requiresReferenceImage: false
            )),
            offers: [ProviderOffer(provider: .fal, providerRef: id(index))]
        )
    }

    nonisolated private static func contracts(_ count: Int, retiresAt: String?) -> [String: FalEndpointContract] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { index in
            (id(index), FalEndpointContract(
                endpointID: id(index),
                metadata: FalEndpointContract.Metadata(
                    displayName: "Synthetic \(index)", category: "text-to-video", groupKey: nil, groupLabel: nil,
                    status: .active, retiresAt: retiresAt, replacement: nil, releaseDate: "2026-09-29T00:00:00.000Z",
                    updatedAt: nil, tags: [], licenseType: nil, kind: nil
                ),
                input: FalInputSchema(properties: [:], required: []),
                output: .video(key: "video")
            ))
        })
    }

    private func loaded(_ count: Int, _ builds: Builds, retiresAt: String? = nil) -> ModelCatalog {
        let contracts = Self.contracts(count, retiresAt: retiresAt)
        let catalog = ModelCatalog(preferences: ModelPreferences(), endpointContracts: {
            builds.record()
            return contracts
        })
        catalog.load(entries: (0..<count).map(Self.entry))
        return catalog
    }

    @Test("an image request with a full catalog uses one index that was not built on the main thread")
    func requestsUseTheFinishedIndex() async throws {
        let builds = Builds()
        let catalog = loaded(Self.fullSize, builds)
        let image = try #require(FalModelRegistry.model(for: "fal-ai/qwen-image")?.entry)
        catalog.applyDiscovered([image], for: .fal)
        let tools = ToolHarness(providerActivation: { Self.fal }, modelCatalog: catalog,
            modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true })
        for _ in 0..<3 {
            _ = await tools.runRaw("generate_image", args: ["prompt": "", "shotId": "none", "model": image.id])
        }
        let index = ModelCatalogOverview.index(catalog: catalog, activation: Self.fal)
        #expect(builds.onMain == [false])
        #expect(index.overview.listings.count == Self.fullSize + 1)
        #expect(index.runnableIDs.count == Self.fullSize + 1)
        #expect(index.listing(Self.id(7))?.metadata.releaseDate == InternetDate.parse("2026-09-29T00:00:00Z"))

        catalog.setProviderDiscoveryState(.checking, for: .runway)
        _ = await tools.runRaw("list_models", args: ["task": "image_concept"])
        _ = await tools.runRaw("list_models", args: ["task": "image_concept"])
        #expect(builds.onMain == [false, false])
    }

    @Test("a question right after a change gets the new answer, and the outdated build never replaces it")
    func anOutdatedBuildIsDropped() async throws {
        let builds = Builds(), release = DispatchSemaphore(value: 0)
        let catalog = ModelCatalog(preferences: ModelPreferences(), endpointContracts: {
            if builds.record() == 1 { release.wait() }
            return [:]
        })
        catalog.load(entries: [Self.entry(0)])
        let preparing = Task { await catalog.prepareIndex(activation: Self.fal) }
        while builds.onMain.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        catalog.load(entries: [Self.entry(0), Self.entry(1)])
        #expect(ModelCatalogOverview.index(catalog: catalog, activation: Self.fal).listing(Self.id(1)) != nil)
        release.signal()
        await preparing.value
        #expect(ModelCatalogOverview.index(catalog: catalog, activation: Self.fal).listing(Self.id(1)) != nil)
        #expect(builds.onMain.count == 2)
    }

    @Test("each activation keeps its own answer")
    func activationsDoNotReplaceEachOther() {
        let builds = Builds()
        let catalog = loaded(3, builds)
        for _ in 0..<2 {
            #expect(ModelCatalogOverview.index(catalog: catalog, activation: Self.fal).runnableIDs.count == 3)
            #expect(ModelCatalogOverview.index(catalog: catalog, activation: ProviderActivation()).runnableIDs.isEmpty)
        }
        #expect(builds.onMain.count == 2)
    }

    @Test("a model that retires while the app runs is retired in the next answer")
    func retirementEndsAnIndex() throws {
        let date = "2030-01-01T00:00:00Z"
        let retirement = try #require(InternetDate.parse(date))
        let builds = Builds()
        let catalog = loaded(3, builds, retiresAt: date)
        for _ in 0..<2 {
            let before = catalog.index(activation: Self.fal, now: retirement.addingTimeInterval(-1))
            #expect(before.tags[Self.id(0)]?.status != .deprecated)
        }
        #expect(catalog.index(activation: Self.fal, now: retirement).tags[Self.id(0)]?.status == .deprecated)
        #expect(builds.onMain.count == 2)
    }
}

@Suite("Internet dates")
struct InternetDateTests {
    @Test("provider dates parse with and without fractional seconds and with an offset")
    func formats() {
        let expected = Date(timeIntervalSince1970: 1_893_456_000)
        #expect(InternetDate.parse("2030-01-01T00:00:00Z") == expected)
        #expect(InternetDate.parse("2030-01-01T00:00:00.000Z") == expected)
        #expect(InternetDate.parse("2030-01-01T01:00:00+01:00") == expected)
        #expect(InternetDate.parse("") == nil)
        #expect(InternetDate.parse("not a date") == nil)
    }

    @Test("parsing a date is far cheaper than creating its formatters")
    func parsingReusesItsFormatters() {
        let text = "2026-09-29T00:00:00.000Z", clock = ContinuousClock()
        func fastest(_ parse: () -> Date?) -> Duration {
            (0..<3).map { _ in clock.measure { for _ in 0..<300 { _ = parse() } } }.min() ?? .zero
        }
        let shared = fastest { InternetDate.parse(text) }
        let fresh = fastest {
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return plain.date(from: text) ?? fractional.date(from: text)
        }
        #expect(shared * 2 < fresh)
    }
}
