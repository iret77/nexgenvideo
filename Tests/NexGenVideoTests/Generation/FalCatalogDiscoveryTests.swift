import Foundation
import Testing

@testable import NexGenVideo

@Suite("fal runtime catalog discovery", .serialized)
struct FalCatalogDiscoveryTests {
    final class DiscoveryURLProtocol: URLProtocol, @unchecked Sendable {
        typealias Handler = @Sendable (URLComponents) -> (status: Int, body: Data)

        private static let lock = NSLock()
        nonisolated(unsafe) private static var handler: Handler?
        nonisolated(unsafe) private static var headers: [String: String] = [:]
        nonisolated(unsafe) private static var log: [URLComponents] = []

        static func install(headers: [String: String] = [:], _ handler: @escaping Handler) {
            lock.withLock {
                self.handler = handler
                self.headers = headers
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
                  let handler = Self.lock.withLock({ () -> Handler? in
                      Self.log.append(components)
                      return Self.handler
                  }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let reply = handler(components)
            let headers = Self.lock.withLock { Self.headers }
            let response = HTTPURLResponse(
                url: url,
                statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: headers.merging(["Content-Type": "application/json"]) { _, fixed in fixed }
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

    @Test("A rate limit that outlasts the bounded retries ends the pass as partial and sends nothing more")
    func rateLimitReturnsPartialResult() async throws {
        DiscoveryURLProtocol.install { _ in (429, Data("{\"detail\":\"slow down\"}".utf8)) }

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: ["fal-ai/known"],
            categories: ["text-to-image", "text-to-video"]
        )

        #expect(discovery.isPartial)
        #expect(discovery.liveEndpoints.isEmpty)
        let requests = DiscoveryURLProtocol.requests()
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { falQueryValues("category", in: $0) == ["text-to-image"] })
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

    @Test("A Retry-After beyond the request deadline ends the pass as rate-limited at once")
    func longRetryAfterEndsThePassAtOnce() async throws {
        DiscoveryURLProtocol.install(headers: ["Retry-After": "120"]) { _ in
            (429, Data("{\"detail\":\"slow down\"}".utf8))
        }
        let started = Date()

        let discovery = try await discoveryClient().discoverCatalog(
            knownEndpointIDs: ["fal-ai/known"],
            categories: ["text-to-image", "text-to-video"]
        )

        #expect(Date().timeIntervalSince(started) < 10)
        #expect(discovery.isPartial)
        #expect(discovery.issues == ["fal.ai rate-limited the text-to-image listing."])
        #expect(DiscoveryURLProtocol.requests().count == 1)
    }

    @Test("A request that outlasts its deadline ends the pass with a readable reason")
    func exhaustedDeadlineEndsThePass() async throws {
        DiscoveryURLProtocol.install { _ in (429, Data("{\"detail\":\"slow down\"}".utf8)) }
        let client = FalClient(
            apiKey: "test-key",
            session: DiscoveryURLProtocol.session(),
            retryBaseDelayNanoseconds: 5_000_000_000,
            discoveryRequestSeconds: 0.2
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
}

private func discoveryClient() -> FalClient {
    FalClient(
        apiKey: "test-key",
        session: FalCatalogDiscoveryTests.DiscoveryURLProtocol.session(),
        retryBaseDelayNanoseconds: 0
    )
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
