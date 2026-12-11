import Foundation
import Testing

@testable import NexGenVideo

@Suite("fal runtime catalog discovery", .serialized)
struct FalCatalogDiscoveryTests {
    final class DiscoveryURLProtocol: URLProtocol, @unchecked Sendable {
        typealias Handler = @Sendable (URLComponents) -> (status: Int, body: Data)
        typealias Replier = @Sendable (URLComponents) -> (status: Int, headers: [String: String], body: Data)

        private static let lock = NSLock()
        nonisolated(unsafe) private static var replier: Replier?
        nonisolated(unsafe) private static var log: [URLComponents] = []

        static func install(headers: [String: String] = [:], _ handler: @escaping Handler) {
            serve { components in
                let reply = handler(components)
                return (reply.status, headers, reply.body)
            }
        }

        static func serve(_ replies: @escaping Replier) {
            lock.withLock {
                replier = replies
                log = []
            }
        }

        static func requests() -> [URLComponents] {
            lock.withLock { log }
        }

        static func session() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [DiscoveryURLProtocol.self]
            return URLSession(configuration: configuration)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let replier = Self.lock.withLock({ () -> Replier? in
                      Self.log.append(components)
                      return Self.replier
                  }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let reply = replier(components)
            let response = HTTPURLResponse(
                url: url,
                statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: reply.headers.merging(["Content-Type": "application/json"]) { _, fixed in fixed }
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @Test("Find mode isolates an unknown endpoint by halving the batch fal answered 404 for")
    func findModeBisectsOn404() async throws {
        let known = ["fal-ai/live-one", "fal-ai/gone", "fal-ai/live-two", "fal-ai/live-three"]
        DiscoveryURLProtocol.install { components in
            let ids = falQueryValues("endpoint_id", in: components)
            if ids.isEmpty { return (200, falListingPage([])) }
            if ids.contains("fal-ai/gone") { return (404, Data("{\"detail\":\"not found\"}".utf8)) }
            return (200, falListingPage(ids.map { falListedItem($0) }))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: known,
            categories: ["text-to-video"]
        )

        #expect(discovery.missingEndpointIDs == ["fal-ai/gone"])
        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/live-one", "fal-ai/live-two", "fal-ai/live-three"])
        #expect(!discovery.isPartial)
        let lookups = DiscoveryURLProtocol.requests()
            .filter { !falQueryValues("endpoint_id", in: $0).isEmpty && falQueryValues("expand", in: $0).isEmpty }
            .map { falQueryValues("endpoint_id", in: $0) }
        #expect(lookups == [
            known,
            ["fal-ai/live-one", "fal-ai/gone"],
            ["fal-ai/live-one"],
            ["fal-ai/gone"],
            ["fal-ai/live-two", "fal-ai/live-three"],
        ])
    }

    @Test("Listing follows cursors, skips malformed items and stops when fal says there is no more")
    func listingPaginatesAndSkipsMalformedItems() async throws {
        DiscoveryURLProtocol.install { components in
            if !falQueryValues("endpoint_id", in: components).isEmpty {
                return (200, falListingPage(falQueryValues("endpoint_id", in: components).map { falListedItem($0) }))
            }
            switch falQueryValues("cursor", in: components).first {
            case nil:
                return (200, falListingPage([
                    falListedItem("fal-ai/one"),
                    "{\"endpoint_id\":5}",
                    "\"not an object\"",
                    "{\"metadata\":{\"category\":\"text-to-video\"}}",
                    falListedItem("fal-ai/two"),
                ], hasMore: true, cursor: "page-2"))
            case "page-2":
                return (200, falListingPage([falListedItem("fal-ai/three")], hasMore: false))
            default:
                return (500, Data())
            }
        }

        let discovery = try await discoveryClient().discoverCatalog(knownEndpointIDs: [], categories: ["text-to-video"])

        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/one", "fal-ai/two", "fal-ai/three"])
        #expect(!discovery.isPartial)
        let listings = DiscoveryURLProtocol.requests().filter { falQueryValues("endpoint_id", in: $0).isEmpty }
        #expect(listings.map { falQueryValues("cursor", in: $0) } == [[], ["page-2"]])
        #expect(listings.allSatisfy { falQueryValues("status", in: $0) == ["active"] })
    }

    @Test("Rate limits with and without Retry-After are waited out, and the pass answers no request twice")
    func rateLimitedPassCompletes() async throws {
        let unlisted = (1...120).map { "fal-ai/unlisted-\($0)" }
        let pattern: [[String?]] = [["3", nil], [nil], []]
        let server = FakeFalServer(limits: { pattern[$0 % 3] }) { components in
            let ids = falQueryValues("endpoint_id", in: components)
            if !ids.isEmpty { return (200, falListingPage(ids.map { falListedItem($0) })) }
            if falQueryValues("category", in: components) == ["text-to-image"] {
                return (200, falListingPage([falListedItem("fal-ai/image-one", category: "text-to-image")]))
            }
            if falQueryValues("cursor", in: components) == ["page-2"] {
                return (200, falListingPage([falListedItem("fal-ai/video-three")]))
            }
            return (200, falListingPage(
                [falListedItem("fal-ai/video-one"), falListedItem("fal-ai/video-two")], hasMore: true, cursor: "page-2"
            ))
        }
        DiscoveryURLProtocol.serve { server.reply($0) }
        let waits = Recorder<TimeInterval>()
        let notices = Recorder<TimeInterval>()

        let discovery = try await discoveryClient(pacing: testPacing(waits: waits)).discoverCatalog(
            knownEndpointIDs: unlisted,
            categories: ["text-to-image", "text-to-video"],
            onRateLimitWait: { notices.append($0) }
        )

        #expect(!discovery.isPartial)
        #expect(discovery.issues.isEmpty)
        #expect(discovery.liveEndpoints.count == 124)
        #expect(discovery.liveEndpoints.keys.allSatisfy { discovery.unusableSchemas[$0] != nil })
        let distinct = server.distinctRequests()
        #expect(distinct.count == 9, "3 listing pages, 3 lookup batches and 3 schema batches")
        #expect(server.answered() == Dictionary(uniqueKeysWithValues: distinct.map { ($0, 1) }))
        let cycle: [[TimeInterval]] = [[3, 2], [1], []]
        let expectedWaits = distinct.indices.flatMap { cycle[$0 % 3] }
        #expect(waits.all == expectedWaits)
        #expect(notices.all == expectedWaits)
    }

    @Test("A rate limit that outlasts the pass budget ends the pass partial and names what is missing")
    func exhaustedBudgetNamesMissingWork() async throws {
        DiscoveryURLProtocol.install { _ in (429, Data("{\"detail\":\"slow down\"}".utf8)) }
        let waits = Recorder<TimeInterval>()

        let discovery = try await discoveryClient(pacing: testPacing(budget: 10, waits: waits)).discoverCatalog(
            knownEndpointIDs: ["fal-ai/known"],
            categories: ["text-to-image", "text-to-video"]
        )

        #expect(discovery.isPartial)
        #expect(discovery.liveEndpoints.isEmpty)
        #expect(waits.all == [1, 2, 4])
        #expect(discovery.issues == [
            "fal.ai kept limiting requests, so the refresh stopped. Not refreshed: the text-to-image and "
                + "text-to-video listings, endpoint lookups and model schemas. Choose Refresh models to continue from here.",
        ])
        let requests = DiscoveryURLProtocol.requests()
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { falQueryValues("category", in: $0) == ["text-to-image"] })
    }

    @Test("A pass that runs out of budget while reading schemas counts the schemas it could not read")
    func exhaustedBudgetCountsMissingSchemas() async throws {
        DiscoveryURLProtocol.install { components in
            if !falQueryValues("expand", in: components).isEmpty { return (429, Data()) }
            return (200, falListingPage([falListedItem("fal-ai/one"), falListedItem("fal-ai/two")]))
        }

        let discovery = try await discoveryClient(pacing: testPacing(budget: 10)).discoverCatalog(
            knownEndpointIDs: [],
            categories: ["text-to-video"]
        )

        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/one", "fal-ai/two"])
        #expect(discovery.listedCategories == ["text-to-video"])
        #expect(discovery.issues == [
            "fal.ai kept limiting requests, so the refresh stopped. Not refreshed: 2 model schemas. "
                + "Choose Refresh models to continue from here.",
        ])
    }

    @Test("A resumed pass skips the listings and lookups the stopped pass finished and repeats no answered request")
    func resumedPassContinuesWhereItStopped() async throws {
        let unlisted = (1...120).map { "fal-ai/unlisted-\($0)" }
        let categories = ["text-to-image", "text-to-video"]
        let server = FakeFalServer { components in
            let ids = falQueryValues("endpoint_id", in: components)
            if !ids.isEmpty { return (200, falListingPage(ids.map { falListedItem($0) })) }
            let category = falQueryValues("category", in: components).first ?? ""
            return (200, falListingPage([falListedItem("fal-ai/\(category)-listed", category: category)]))
        }
        server.throttle { components in
            let ids = falQueryValues("endpoint_id", in: components)
            return !ids.isEmpty && ids.first != "fal-ai/unlisted-1"
        }
        DiscoveryURLProtocol.serve { server.reply($0) }
        let client = discoveryClient(pacing: testPacing(budget: 10))

        let stopped = try await client.discoverCatalog(knownEndpointIDs: unlisted, categories: categories)

        #expect(stopped.isPartial)
        #expect(stopped.listedCategories == Set(categories))
        #expect(stopped.lookedUpEndpointIDs == Set(unlisted.prefix(50)))
        #expect(stopped.issues == [
            "fal.ai kept limiting requests, so the refresh stopped. Not refreshed: 70 endpoint lookups and "
                + "model schemas. Choose Refresh models to continue from here.",
        ])

        server.throttle { _ in false }
        DiscoveryURLProtocol.serve { server.reply($0) }
        let resumed = try await client.discoverCatalog(knownEndpointIDs: unlisted, resuming: stopped, categories: categories)

        #expect(!resumed.isPartial)
        #expect(resumed.liveEndpoints.count == 122)
        let requests = DiscoveryURLProtocol.requests()
        #expect(requests.allSatisfy { !falQueryValues("endpoint_id", in: $0).isEmpty }, "no listing is sent again")
        let lookedUpAgain = requests.filter { falQueryValues("expand", in: $0).isEmpty }
            .flatMap { falQueryValues("endpoint_id", in: $0) }
        #expect(Set(lookedUpAgain).isDisjoint(with: unlisted.prefix(50)))
        #expect(server.answered().values.allSatisfy { $0 == 1 })
    }

    @Test("A schema whose updated_at is unchanged is reused instead of fetched again")
    func unchangedSchemaComesFromTheCache() async throws {
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_veo3.1")
        let updatedAt = try #require(contract.metadata.updatedAt)
        DiscoveryURLProtocol.install { components in
            if !falQueryValues("expand", in: components).isEmpty { return (500, Data()) }
            return (200, falListingPage([falListedItem("fal-ai/veo3.1", updatedAt: updatedAt)]))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: [],
            cachedContracts: ["fal-ai/veo3.1": contract],
            categories: ["text-to-video"]
        )

        #expect(discovery.contracts["fal-ai/veo3.1"] == contract)
        #expect(!discovery.isPartial)
        #expect(DiscoveryURLProtocol.requests().allSatisfy { falQueryValues("expand", in: $0).isEmpty })
    }

    @Test("A changed updated_at fetches the schema through find mode with the OpenAPI expansion")
    func changedSchemaIsFetchedWithExpansion() async throws {
        let schema = try FalEndpointSchemaFixtures.data("fal-ai_veo3.1")
        let cached = try FalEndpointSchemaFixtures.contract("fal-ai_veo3.1")
        DiscoveryURLProtocol.install { components in
            if falQueryValues("expand", in: components) == ["openapi-3.0"],
               falQueryValues("endpoint_id", in: components) == ["fal-ai/veo3.1"] {
                return (200, Data("{\"models\":[".utf8) + schema + Data("],\"has_more\":false}".utf8))
            }
            return (200, falListingPage([falListedItem("fal-ai/veo3.1", updatedAt: "2027-01-01T00:00:00Z")]))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: [],
            cachedContracts: ["fal-ai/veo3.1": cached],
            categories: ["text-to-video"]
        )

        #expect(discovery.contracts["fal-ai/veo3.1"]?.endpointID == "fal-ai/veo3.1")
        #expect(!discovery.isPartial)
        #expect(DiscoveryURLProtocol.requests().contains { falQueryValues("expand", in: $0) == ["openapi-3.0"] })
    }

    @Test("A Retry-After longer than the budget left ends the pass at once instead of sleeping")
    func longRetryAfterEndsThePassAtOnce() async throws {
        DiscoveryURLProtocol.install(headers: ["Retry-After": "120"]) { _ in
            (429, Data("{\"detail\":\"slow down\"}".utf8))
        }
        let waits = Recorder<TimeInterval>()

        let discovery = try await discoveryClient(pacing: testPacing(budget: 60, waits: waits)).discoverCatalog(
            knownEndpointIDs: ["fal-ai/known"],
            categories: ["text-to-image", "text-to-video"]
        )

        #expect(waits.all.isEmpty)
        #expect(discovery.isPartial)
        #expect(discovery.issues.first?.hasPrefix("fal.ai kept limiting requests, so the refresh stopped.") == true)
        #expect(DiscoveryURLProtocol.requests().count == 1)
    }

    @Test("A request that outlasts its deadline ends the pass with a readable reason")
    func exhaustedDeadlineEndsThePass() async throws {
        DiscoveryURLProtocol.install { _ in (503, Data("{\"detail\":\"busy\"}".utf8)) }
        let client = FalClient(
            apiKey: "test-key",
            session: DiscoveryURLProtocol.session(),
            retryBaseDelayNanoseconds: 5_000_000_000,
            discoveryRequestSeconds: 0.2,
            discoveryPacing: testPacing()
        )

        let discovery = try await client.discoverCatalog(
            knownEndpointIDs: ["fal-ai/known"],
            categories: ["text-to-image", "text-to-video"]
        )

        #expect(discovery.isPartial)
        #expect(discovery.issues == ["fal.ai did not answer the text-to-image listing in time."])
        #expect(DiscoveryURLProtocol.requests().allSatisfy { falQueryValues("category", in: $0) == ["text-to-image"] })
    }

    @Test("A 404 for every endpoint, the live control included, marks the pass partial instead of proving them gone")
    func blanket404IsPartial() async throws {
        DiscoveryURLProtocol.install { components in
            guard falQueryValues("endpoint_id", in: components).isEmpty else { return falNotFound() }
            return (200, falListingPage([falListedItem("fal-ai/listed")]))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: ["fal-ai/known-one", "fal-ai/known-two"],
            categories: ["text-to-video"]
        )

        #expect(discovery.isPartial)
        #expect(discovery.missingEndpointIDs.isEmpty)
        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/listed"])
    }

    @Test("An all-404 lookup proves endpoints gone once find mode still returns a live control endpoint")
    func confirmed404RecordsMissing() async throws {
        DiscoveryURLProtocol.install { components in
            let ids = falQueryValues("endpoint_id", in: components)
            guard ids.isEmpty || ids == ["fal-ai/listed"] else { return falNotFound() }
            return (200, falListingPage([falListedItem("fal-ai/listed")]))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: ["fal-ai/gone-one", "fal-ai/gone-two"],
            categories: ["text-to-video"]
        )

        #expect(discovery.missingEndpointIDs == ["fal-ai/gone-one", "fal-ai/gone-two"])
        #expect(!discovery.isPartial)
        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/listed"])
    }

    @Test("One live control endpoint proves every all-404 lookup batch of a pass")
    func oneControlProvesEveryAll404Batch() async throws {
        let gone = (1...(FalClient.findBatchLimit + 1)).map { "fal-ai/gone-\($0)" }
        DiscoveryURLProtocol.install { components in
            let ids = falQueryValues("endpoint_id", in: components)
            guard ids.isEmpty || ids == ["fal-ai/listed"] else { return falNotFound() }
            return (200, falListingPage([falListedItem("fal-ai/listed")]))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: gone,
            categories: ["text-to-video"]
        )

        #expect(!discovery.isPartial)
        #expect(discovery.missingEndpointIDs == Set(gone))
        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/listed"])
    }

    @Test("A control that answered an endpoint lookup still proves an all-404 schema batch")
    func lookupControlStillProvesSchemaBatch() async throws {
        let schema = try FalEndpointSchemaFixtures.data("fal-ai_veo3.1")
        let contract = try FalEndpointSchemaFixtures.contract("fal-ai_veo3.1")
        let updatedAt = try #require(contract.metadata.updatedAt)
        DiscoveryURLProtocol.install { components in
            let ids = falQueryValues("endpoint_id", in: components)
            if ids.isEmpty {
                return (200, falListingPage([
                    falListedItem("fal-ai/veo3.1", updatedAt: updatedAt),
                    falListedItem("fal-ai/zz-withdrawn"),
                ]))
            }
            guard ids == ["fal-ai/veo3.1"] else { return falNotFound() }
            if falQueryValues("expand", in: components).isEmpty {
                return (200, falListingPage([falListedItem("fal-ai/veo3.1", updatedAt: updatedAt)]))
            }
            return (200, Data("{\"models\":[".utf8) + schema + Data("],\"has_more\":false}".utf8))
        }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: ["fal-ai/zz-gone"],
            cachedContracts: ["fal-ai/veo3.1": contract],
            categories: ["text-to-video"]
        )

        #expect(!discovery.isPartial)
        #expect(discovery.missingEndpointIDs == ["fal-ai/zz-gone", "fal-ai/zz-withdrawn"])
        #expect(Set(discovery.liveEndpoints.keys) == ["fal-ai/veo3.1"])
        let controlLookups = DiscoveryURLProtocol.requests()
            .filter { falQueryValues("endpoint_id", in: $0) == ["fal-ai/veo3.1"] }
            .map { falQueryValues("expand", in: $0) }
        #expect(controlLookups == [[], ["openapi-3.0"]])
    }

    @Test("A pass that finds no live endpoint fails transiently and keeps the last-known-good catalog")
    func passWithoutLiveEndpointsKeepsLastKnownGood() async throws {
        let store = FalRuntimeCatalog(storeURL: nil)
        var good = FalCatalogDiscovery()
        good.liveEndpoints["fal-ai/kept"] = FalListedEndpoint(endpointID: "fal-ai/kept")
        store.apply(good)
        DiscoveryURLProtocol.install { components in
            let ids = falQueryValues("endpoint_id", in: components)
            return (200, falListingPage(ids.map { falListedItem($0, retiresAt: "2000-01-01T00:00:00Z") }))
        }

        let outcome = await store.refresh(using: discoveryClient(), extraKnownEndpointIDs: [])

        guard case .transient? = outcome.failure else {
            Issue.record("expected a transient failure, got \(String(describing: outcome.failure))")
            return
        }
        #expect(outcome.publication.liveEndpointIDs == ["fal-ai/kept"])
        #expect(store.snapshot()?.liveEndpoints.keys.sorted() == ["fal-ai/kept"])
    }

    @Test("A 404-proven id is skipped by later passes, also after a restart, until its memory expires")
    func goneEndpointIsNotLookedUpAgain() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FalCatalogDiscoveryTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("FalRuntimeCatalog.json", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let handler: DiscoveryURLProtocol.Handler = { components in
            let ids = falQueryValues("endpoint_id", in: components)
            if ids.contains("fal-ai/gone") { return falNotFound() }
            if !ids.isEmpty { return (200, falListingPage(ids.map { falListedItem($0) })) }
            guard falQueryValues("category", in: components) == ["text-to-video"] else { return (200, falListingPage([])) }
            return (200, falListingPage([falListedItem("fal-ai/listed")]))
        }
        let start = Date(timeIntervalSinceReferenceDate: 820_000_000)
        func refresh(_ store: FalRuntimeCatalog, after seconds: TimeInterval) async -> FalRuntimeRefreshOutcome {
            DiscoveryURLProtocol.install(handler)
            return await store.refresh(
                using: discoveryClient(), extraKnownEndpointIDs: ["fal-ai/gone"], now: start.addingTimeInterval(seconds)
            )
        }
        func lookedUpGone() -> Bool {
            DiscoveryURLProtocol.requests().contains { falQueryValues("endpoint_id", in: $0).contains("fal-ai/gone") }
        }

        let first = await refresh(FalRuntimeCatalog(storeURL: url), after: 0)
        #expect(first.publication.state.phase == .completed)
        #expect(lookedUpGone())

        let restarted = FalRuntimeCatalog(storeURL: url)
        #expect(restarted.snapshot()?.goneEndpointIDs == ["fal-ai/gone": start])
        let second = await refresh(restarted, after: 60 * 60)
        #expect(second.publication.state.phase == .completed)
        #expect(!lookedUpGone())

        _ = await refresh(restarted, after: FalRuntimeCatalog.goneEndpointLifetime + 60)
        #expect(lookedUpGone())
    }

    @Test("Within the session a refresh continues the stopped pass instead of listing again, until it completes or expires")
    func refreshResumesTheStoppedPass() async throws {
        let server = FakeFalServer { components in
            let ids = falQueryValues("endpoint_id", in: components)
            if !ids.isEmpty { return (200, falListingPage(ids.map { falListedItem($0) })) }
            guard falQueryValues("category", in: components) == ["text-to-video"] else { return (200, falListingPage([])) }
            return (200, falListingPage([falListedItem("fal-ai/listed")]))
        }
        let store = FalRuntimeCatalog(storeURL: nil)
        let notices = Recorder<String>()
        let start = Date(timeIntervalSinceReferenceDate: 820_000_000)
        func refresh(after seconds: TimeInterval) async -> FalRuntimeRefreshOutcome {
            DiscoveryURLProtocol.serve { server.reply($0) }
            return await store.refresh(
                using: discoveryClient(pacing: testPacing(budget: 3)),
                extraKnownEndpointIDs: [],
                now: start.addingTimeInterval(seconds),
                onRateLimitWait: { notices.append($0) }
            )
        }
        func listings() -> Int {
            DiscoveryURLProtocol.requests().filter { falQueryValues("endpoint_id", in: $0).isEmpty }.count
        }
        let categoryCount = FalClient.discoveryCategories.count

        server.throttle { !falQueryValues("endpoint_id", in: $0).isEmpty }
        let stopped = await refresh(after: 0)
        #expect(stopped.publication.state.phase == .partial)
        #expect(stopped.publication.state.message?.hasPrefix("fal.ai kept limiting requests, so the refresh stopped.") == true)
        #expect(notices.all == [FalRuntimeCatalog.rateLimitWaitMessage], "one notice although the pass waited twice")
        #expect(listings() == categoryCount)

        let expired = await refresh(after: FalRuntimeCatalog.resumeLifetime + 60)
        #expect(expired.publication.state.phase == .partial)
        #expect(listings() == categoryCount)
        #expect(notices.all.count == 2)

        server.throttle { _ in false }
        let resumed = await refresh(after: FalRuntimeCatalog.resumeLifetime + 120)
        #expect(resumed.failure == nil)
        #expect(resumed.publication.state.phase == .completed)
        #expect(listings() == 0)

        let fresh = await refresh(after: FalRuntimeCatalog.resumeLifetime + 180)
        #expect(fresh.publication.state.phase == .completed)
        #expect(listings() == categoryCount)
    }
}

private func discoveryClient(pacing: FalDiscoveryPacing = testPacing()) -> FalClient {
    FalClient(
        apiKey: "test-key",
        session: FalCatalogDiscoveryTests.DiscoveryURLProtocol.session(),
        retryBaseDelayNanoseconds: 0,
        discoveryPacing: pacing
    )
}

/// Backoff 1, 2, 4, 8 s, recorded instead of slept.
private func testPacing(budget: TimeInterval = 600, waits: Recorder<TimeInterval> = Recorder()) -> FalDiscoveryPacing {
    FalDiscoveryPacing(budget: budget, initialBackoff: 1, maxBackoff: 8, sleep: { waits.append($0) })
}

private final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    func append(_ value: Value) {
        lock.withLock { values.append(value) }
    }

    var all: [Value] {
        lock.withLock { values }
    }
}

/// Answers like fal's model API, rate-limits chosen first attempts and throttled requests, and counts its answers.
private final class FakeFalServer: @unchecked Sendable {
    typealias Answer = @Sendable (URLComponents) -> (status: Int, body: Data)

    private let lock = NSLock()
    private let limits: @Sendable (Int) -> [String?]
    private let answer: Answer
    private var throttleRule: @Sendable (URLComponents) -> Bool = { _ in false }
    private var order: [String] = []
    private var pendingLimits: [String: [String?]] = [:]
    private var answers: [String: Int] = [:]

    /// `limits` gives the n-th distinct request the Retry-After values (nil: none) of the 429s it gets first.
    init(limits: @escaping @Sendable (Int) -> [String?] = { _ in [] }, answer: @escaping Answer) {
        self.limits = limits
        self.answer = answer
    }

    func throttle(_ rule: @escaping @Sendable (URLComponents) -> Bool) {
        lock.withLock { throttleRule = rule }
    }

    func distinctRequests() -> [String] {
        lock.withLock { order }
    }

    func answered() -> [String: Int] {
        lock.withLock { answers }
    }

    func reply(_ components: URLComponents) -> (status: Int, headers: [String: String], body: Data) {
        let key = components.string ?? ""
        let limit = lock.withLock { () -> (limited: Bool, retryAfter: String?) in
            if throttleRule(components) { return (true, nil) }
            if pendingLimits[key] == nil {
                pendingLimits[key] = limits(order.count)
                order.append(key)
            }
            guard var queue = pendingLimits[key], !queue.isEmpty else {
                answers[key, default: 0] += 1
                return (false, nil)
            }
            let retryAfter = queue.removeFirst()
            pendingLimits[key] = queue
            return (true, retryAfter)
        }
        guard !limit.limited else {
            let headers = limit.retryAfter.map { ["Retry-After": $0] } ?? [:]
            return (429, headers, Data("{\"detail\":\"slow down\"}".utf8))
        }
        let reply = answer(components)
        return (reply.status, [:], reply.body)
    }
}

private func falQueryValues(_ name: String, in components: URLComponents) -> [String] {
    (components.queryItems ?? []).filter { $0.name == name }.compactMap(\.value)
}

private func falListedItem(
    _ id: String,
    category: String = "text-to-video",
    updatedAt: String = "2026-11-01T00:00:00Z",
    retiresAt: String? = nil
) -> String {
    let retirement = retiresAt.map { ",\"retires_at\":\"\($0)\"" } ?? ""
    return """
    {"endpoint_id":"\(id)"\(retirement),"metadata":{"display_name":"\(id)","category":"\(category)",\
    "status":"active","updated_at":"\(updatedAt)"}}
    """
}

private func falNotFound() -> (status: Int, body: Data) {
    (404, Data("{\"detail\":\"not found\"}".utf8))
}

private func falListingPage(_ items: [String], hasMore: Bool = false, cursor: String? = nil) -> Data {
    let next = cursor.map { "\"\($0)\"" } ?? "null"
    return Data("{\"models\":[\(items.joined(separator: ","))],\"has_more\":\(hasMore),\"next_cursor\":\(next)}".utf8)
}
