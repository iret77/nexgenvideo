import Foundation
import os
import Testing

@testable import NexGenVideo

extension ModelCatalog {
    /// The finished index for a test that asks for the model answers of one activation.
    @discardableResult
    func currentIndex(activation: ProviderActivation, now: Date = Date()) async -> ModelCatalogIndex {
        await ModelAvailabilityGate.shared.waitForIndex { (try? self.requireIndex(activation: activation, now: now)) != nil }
        return index(activation: activation, now: now)
    }
}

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
        let caps = VideoCaps(
            durations: [5], resolutions: nil, aspectRatios: ["16:9"], supportsFirstFrame: false, supportsLastFrame: false,
            maxReferenceImages: 0, maxReferenceVideos: 0, maxReferenceAudios: 0, maxTotalReferences: nil,
            maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil, framesAndReferencesExclusive: false,
            referenceTagNoun: "image", requiresSourceVideo: false, requiresReferenceImage: false
        )
        return CatalogEntry(
            id: id(index), kind: .video, displayName: "Synthetic \(index)", allowedEndpoints: [id(index)], responseShape: .video,
            uiCapabilities: .video(caps),
            offers: [ProviderOffer(
                provider: .fal, providerRef: id(index),
                productionInputPolicy: ProviderProductionInputPolicyV1(videoCapabilities: caps),
                resolvedVideoCapabilities: ResolvedVideoOfferingCapabilitiesV1(videoCapabilities: caps, supportsNativeAudio: false)
            )]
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

    private func loaded(
        _ count: Int, _ builds: Builds, preferences: ModelPreferences = ModelPreferences(), retiresAt: String? = nil
    ) throws -> ModelCatalog {
        let contracts = Self.contracts(count, retiresAt: retiresAt)
        let catalog = ModelCatalog(preferences: preferences, endpointContracts: {
            builds.record()
            return contracts
        })
        catalog.load(entries: (0..<count).map(Self.entry))
        try #require(catalog.video.count == count, "the catalog accepts every synthetic model")
        return catalog
    }

    @Test("an image request with a full catalog uses one index that was not built on the main thread")
    func requestsUseTheFinishedIndex() async throws {
        let builds = Builds()
        let catalog = try loaded(Self.fullSize, builds)
        let image = try #require(FalModelRegistry.model(for: "fal-ai/qwen-image")?.entry)
        catalog.applyDiscovered([image], for: .fal)
        let tools = ToolHarness(providerActivation: { Self.fal }, modelCatalog: catalog,
            modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true })
        for _ in 0..<3 {
            _ = await tools.runRaw("generate_image", args: ["prompt": "", "shotId": "none", "model": image.id])
        }
        let index = await catalog.currentIndex(activation: Self.fal)
        #expect(builds.onMain == [false])
        #expect(index.overview.listings.count == Self.fullSize + 1)
        #expect(index.runnableIDs.count == Self.fullSize + 1)
        #expect(index.listing(Self.id(7))?.metadata.releaseDate == InternetDate.parse("2026-09-29T00:00:00Z"))

        catalog.setProviderDiscoveryState(.checking, for: .runway)
        _ = await tools.runRaw("list_models", args: ["task": "image_concept"])
        _ = await tools.runRaw("list_models", args: ["task": "image_concept"])
        #expect(builds.onMain == [false, false])
    }

    @Test("a decision right after a change gets the new answer, and the outdated build never replaces it", .timeLimit(.minutes(1)))
    func anOutdatedBuildIsDropped() async throws {
        let builds = Builds(), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let catalog = ModelCatalog(preferences: ModelPreferences(), endpointContracts: {
            if builds.record() == 1 {
                start.yield()
                _ = release.wait(timeout: .now() + 30)
            }
            return [:]
        })
        catalog.load(entries: [Self.entry(0)])
        let first = Task { await catalog.currentIndex(activation: Self.fal) }
        for await _ in started { break }
        catalog.load(entries: [Self.entry(0), Self.entry(1)])
        #expect(throws: ToolError.self) { try catalog.requireIndex(activation: Self.fal) }
        let changed = await catalog.currentIndex(activation: Self.fal)
        #expect(changed.listing(Self.id(1)) != nil)
        release.signal()
        let answer = await first.value
        #expect(answer.listing(Self.id(1)) != nil)
        // A build that starts after the release ends after the outdated one.
        await catalog.currentIndex(activation: ProviderActivation())
        #expect(try catalog.requireIndex(activation: Self.fal).listing(Self.id(1)) != nil)
        #expect(builds.onMain == [false, false, false])
    }

    @Test("a catalog change while a spend approval is open renews the approval with the new index, never on the main thread")
    func anOpenApprovalGetsTheNewIndex() async throws {
        let builds = Builds()
        let preferences = ModelPreferences()
        let catalog = try loaded(1, builds, preferences: preferences)
        await catalog.currentIndex(activation: Self.fal)
        let editor = EditorViewModel(), service = editor.agentService
        // The approval card refreshes on the same notification; here it hears it before the setups can.
        let observer = NotificationCenter.default.addObserver(forName: .modelCatalogChanged, object: nil, queue: nil) { _ in
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { service.refreshSpendApproval() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        preferences.useSetups(from: catalog, activation: { Self.fal })
        func approval() -> SpendApproval {
            let options = preferences.state.index.runnableIDs.sorted().map { id in
                SpendOption(modelId: id, modelName: id, target: .init(modelId: id, provider: .fal, endpoint: id, binding: nil),
                            requiresCatalogAvailability: true)
            }
            return SpendApproval(id: "open", recommendedOptionId: options.first?.id ?? "", options: options, actionLabel: "Generate video")
        }
        func offered() -> [String]? { service.pendingSpendApproval?.options.map(\.modelId).sorted() }
        _ = try service.requestSpendApproval(approval(), origin: .direct, editor: editor, refresh: approval,
                                             execute: { _, _ in .ok("unexpected") })
        defer { service.declineSpend() }

        catalog.load(entries: [Self.entry(0), Self.entry(1)])
        service.refreshSpendApproval()
        #expect(offered() == [Self.id(0)])
        #expect(builds.onMain == [false])

        await catalog.currentIndex(activation: Self.fal)
        #expect(offered() == [Self.id(0), Self.id(1)])
        #expect(builds.onMain == [false, false])
    }

    @Test("each activation keeps its own answer")
    func activationsDoNotReplaceEachOther() async throws {
        let builds = Builds()
        let catalog = try loaded(3, builds)
        for _ in 0..<2 {
            let connected = await catalog.currentIndex(activation: Self.fal)
            let offline = await catalog.currentIndex(activation: ProviderActivation())
            #expect(connected.runnableIDs.count == 3)
            #expect(offline.runnableIDs.isEmpty)
        }
        #expect(catalog.index(activation: Self.fal).runnableIDs.count == 3)
        #expect(builds.onMain.count == 2)
    }

    @Test("a model that retires while the app runs is retired in the next answer, also for the setups")
    func retirementEndsAnIndex() async throws {
        let date = "2020-01-01T00:00:00Z"
        let retirement = try #require(InternetDate.parse(date)), before = retirement.addingTimeInterval(-1)
        let builds = Builds()
        var now = before, source: ModelCatalog?
        let preferences = ModelPreferences(setupSource: { source?.index(activation: Self.fal, now: now) ?? .empty })
        let catalog = try loaded(3, builds, preferences: preferences, retiresAt: date)
        source = catalog
        func isRetired() -> Bool? { preferences.state.index.tags[Self.id(0)].map { $0.status == .deprecated } }
        for _ in 0..<2 { await catalog.currentIndex(activation: Self.fal, now: before) }
        #expect(isRetired() == false)
        #expect(builds.onMain == [false])

        now = retirement
        let revision = preferences.revision
        #expect(isRetired() == false, "the last finished index stays visible")
        #expect(throws: ToolError.self, "reading the setups starts the renewal") {
            try catalog.requireIndex(activation: Self.fal, now: before)
        }
        let renewed = await catalog.currentIndex(activation: Self.fal, now: retirement)
        #expect(renewed.tags[Self.id(0)]?.status == .deprecated)
        #expect(isRetired() == true)
        #expect(preferences.revision > revision)
        #expect(builds.onMain == [false, false])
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
}
