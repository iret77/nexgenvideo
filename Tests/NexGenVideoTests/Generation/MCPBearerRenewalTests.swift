import Foundation
import MCP
import Testing

@testable import NexGenVideo

/// An OAuth access token the provider's MCP server rejects with HTTP 401 is renewed once for the
/// rejected request, and a renewed token that is rejected too ends the request instead of looping.
@Suite("MCP bearer renewal after HTTP 401", .serialized)
struct MCPBearerRenewalTests {
    /// A modern-protocol MCP server that accepts only `Bearer renewed` and answers anything else
    /// with HTTP 401. A test can revoke that token by accepting another one.
    private final class RejectingURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var authorizations: [String] = []
        nonisolated(unsafe) private static var accepted = "renewed"

        static func reset() { lock.withLock { authorizations = []; accepted = "renewed" } }
        static func accept(_ token: String) { lock.withLock { accepted = token } }
        static func sentAuthorizations() -> [String] { lock.withLock { authorizations } }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? "<none>"
            let accepted = Self.lock.withLock {
                Self.authorizations.append(authorization)
                return Self.accepted
            }
            guard authorization == "Bearer \(accepted)" else {
                respond(status: 401, body: Data(), headers: ["WWW-Authenticate": #"Bearer error="invalid_token""#])
                return
            }
            guard let body = Self.body(of: request),
                  let envelope = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let method = envelope["method"] as? String,
                  let id = envelope["id"] else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                return
            }
            let result: [String: Any]
            switch method {
            case "server/discover":
                result = [
                    "resultType": "complete",
                    "supportedVersions": [MCP20260728.version],
                    "capabilities": ["tools": [:]],
                    "ttlMs": 60_000,
                    "cacheScope": "private",
                ]
            case "tools/list":
                result = [
                    "resultType": "complete",
                    "tools": [[
                        "name": "generate",
                        "description": "Generate media",
                        "inputSchema": ["type": "object", "properties": ["prompt": ["type": "string"]]],
                    ]],
                    "ttlMs": 60_000,
                    "cacheScope": "private",
                ]
            case "tools/call":
                result = [
                    "resultType": "complete",
                    "content": [["type": "text", "text": "generation-42"]],
                    "structuredContent": ["status": "complete"],
                ]
            default:
                result = ["resultType": "complete"]
            }
            let responseObject: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
            let responseBody = try! JSONSerialization.data(withJSONObject: responseObject, options: [.sortedKeys])
            respond(status: 200, body: responseBody, headers: [:])
        }

        override func stopLoading() {}

        private func respond(status: Int, body: Data, headers: [String: String]) {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers.merging(["Content-Type": "application/json"]) { current, _ in current }
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }

        private static func body(of request: URLRequest) -> Data? {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { return nil }
                if count == 0 { return data }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
    }

    private actor RenewalRecorder {
        private(set) var rejected: [String] = []
        func record(_ token: String) { rejected.append(token) }
    }

    private func makeClient(
        session: URLSession,
        renew: @escaping @Sendable (String) async -> String?
    ) -> MCPProviderClient {
        MCPProviderClient(
            config: .init(endpoint: URL(string: "https://provider.example/mcp")!, bearerToken: "expired"),
            urlSession: session,
            // Keeps any compatibility fallback inside the stub instead of the network.
            legacyTransportFactory: { endpoint, _ in
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [RejectingURLProtocol.self]
                return HTTPClientTransport(endpoint: endpoint, configuration: configuration, streaming: false)
            },
            renewBearer: renew
        )
    }

    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RejectingURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("a rejected access token is refreshed once and the rejected request is sent again with the new one")
    func rejectedTokenRenewedOnce() async throws {
        RejectingURLProtocol.reset()
        let session = stubSession()
        defer { session.invalidateAndCancel() }
        let recorder = RenewalRecorder()
        let client = makeClient(session: session) { rejected in
            await recorder.record(rejected)
            return "renewed"
        }

        let tools = try await client.discoverTools()
        #expect(tools.map(\.name) == ["generate"])
        let payloads = try await client.callTool(name: "generate", arguments: ["prompt": .string("A harbor")])
        #expect(payloads.contains("generation-42"))

        #expect(await recorder.rejected == ["expired"])
        #expect(RejectingURLProtocol.sentAuthorizations()
            == ["Bearer expired", "Bearer renewed", "Bearer renewed", "Bearer renewed"])
        await client.disconnect()
    }

    @Test("two independent requests that are each rejected are each renewed")
    func laterRequestRenewsAgain() async throws {
        RejectingURLProtocol.reset()
        let session = stubSession()
        defer { session.invalidateAndCancel() }
        let recorder = RenewalRecorder()
        let client = makeClient(session: session) { rejected in
            await recorder.record(rejected)
            return rejected == "expired" ? "renewed" : "renewed-again"
        }

        _ = try await client.discoverTools()
        RejectingURLProtocol.accept("renewed-again")
        let payloads = try await client.callTool(name: "generate", arguments: ["prompt": .string("A harbor")])
        #expect(payloads.contains("generation-42"))
        #expect(await recorder.rejected == ["expired", "renewed"])
        await client.disconnect()
    }

    @Test("a renewed token the server rejects again ends the request without a second refresh")
    func renewedTokenRejectedAgainStops() async throws {
        RejectingURLProtocol.reset()
        let session = stubSession()
        defer { session.invalidateAndCancel() }
        let recorder = RenewalRecorder()
        let client = makeClient(session: session) { rejected in
            await recorder.record(rejected)
            return "also-rejected"
        }

        await #expect(throws: (any Error).self) { _ = try await client.discoverTools() }
        #expect(await recorder.rejected == ["expired"])
        #expect(RejectingURLProtocol.sentAuthorizations() == ["Bearer expired", "Bearer also-rejected"])
        await client.disconnect()
    }

    @Test("the legacy transport's authorizer renews only after a 401 and only once")
    func legacyAuthorizerRenewsOnce() async throws {
        let endpoint = URL(string: "https://provider.example/mcp")!
        let recorder = RenewalRecorder()
        let credential = MCPBearerCredential(token: "expired") { rejected in
            await recorder.record(rejected)
            return "renewed"
        }
        #expect(credential.authorizationHeader(for: endpoint) == "Bearer expired")
        // The SDK transport retries while `attempts < maxAuthorizationAttempts`, so 2 allows one retry.
        #expect(credential.maxAuthorizationAttempts == 2)

        let forbidden = try await credential.handleChallenge(
            statusCode: 403, headers: [:], endpoint: endpoint, operationKey: "tools/call", session: .shared)
        #expect(!forbidden)
        #expect(await recorder.rejected.isEmpty)

        let first = try await credential.handleChallenge(
            statusCode: 401, headers: [:], endpoint: endpoint, operationKey: "tools/call", session: .shared)
        #expect(first)
        #expect(credential.authorizationHeader(for: endpoint) == "Bearer renewed")

        let second = try await credential.handleChallenge(
            statusCode: 401, headers: [:], endpoint: endpoint, operationKey: "tools/call", session: .shared)
        #expect(!second)
        #expect(await recorder.rejected == ["expired"])

        try await credential.prepareAuthorization(for: endpoint, session: .shared)
        _ = try await credential.handleChallenge(
            statusCode: 401, headers: [:], endpoint: endpoint, operationKey: "tools/call", session: .shared)
        #expect(await recorder.rejected == ["expired", "renewed"])

        let unavailable = MCPBearerCredential(token: "expired") { _ in nil }
        let handled = try await unavailable.handleChallenge(
            statusCode: 401, headers: [:], endpoint: endpoint, operationKey: nil, session: .shared)
        #expect(!handled)
        #expect(unavailable.authorizationHeader(for: endpoint) == "Bearer expired")
    }

    /// One transport request: its steps run in order on one task, interleaved with other requests by the test.
    private struct LegacyRequest: Sendable {
        private let steps: AsyncStream<@Sendable () async -> Void>.Continuation
        private let credential: MCPBearerCredential
        private let endpoint = URL(string: "https://provider.example/mcp")!

        init(_ credential: MCPBearerCredential) {
            self.credential = credential
            let (stream, continuation) = AsyncStream.makeStream(of: (@Sendable () async -> Void).self)
            steps = continuation
            Task { for await step in stream { await step() } }
        }

        private func run<Result: Sendable>(_ body: @escaping @Sendable () async -> Result) async -> Result {
            await withCheckedContinuation { continuation in
                steps.yield { continuation.resume(returning: await body()) }
            }
        }

        func prepare() async {
            await run { [credential, endpoint] in _ = try? await credential.prepareAuthorization(for: endpoint, session: .shared) }
        }

        func header() async -> String? {
            await run { [credential, endpoint] in credential.authorizationHeader(for: endpoint) }
        }

        func rejected() async -> Bool {
            await run { [credential, endpoint] in
                let handled = try? await credential.handleChallenge(
                    statusCode: 401, headers: [:], endpoint: endpoint, operationKey: "tools/call", session: .shared)
                return handled == true
            }
        }

        func finish() { steps.finish() }
    }

    @Test("requests under way at the same time each have their own renewal")
    func concurrentLegacyRequestsRenewIndependently() async throws {
        let recorder = RenewalRecorder()
        let credential = MCPBearerCredential(token: "expired") { rejected in
            await recorder.record(rejected)
            return rejected == "expired" ? "renewed" : "renewed-again"
        }
        let first = LegacyRequest(credential), second = LegacyRequest(credential), third = LegacyRequest(credential)
        defer { first.finish(); second.finish(); third.finish() }
        for request in [first, second] {
            await request.prepare()
            #expect(await request.header() == "Bearer expired")
        }

        #expect(await first.rejected())
        #expect(await first.header() == "Bearer renewed")
        // Sent with the old token: it retries with the new one instead of failing or renewing that too.
        #expect(await second.rejected())
        #expect(await second.header() == "Bearer renewed")
        #expect(await recorder.rejected == ["expired"])

        // A request that starts now does not give the retry under way another renewal.
        await third.prepare()
        #expect(await third.header() == "Bearer renewed")
        #expect(await !first.rejected())
        #expect(await recorder.rejected == ["expired"])
        #expect(await third.rejected())
        #expect(await recorder.rejected == ["expired", "renewed"])
    }

    @Test("a stored token the server rejected is refreshed although it has not expired")
    func rejectedTokenRequiresRefresh() {
        let now = Date(timeIntervalSince1970: 1_000)
        let tokens = OAuthCore.StoredTokens(
            accessToken: "current", refreshToken: "refresh", expiresAt: now.addingTimeInterval(3_600),
            clientID: "client", tokenEndpoint: URL(string: "https://auth.example.com/token")!)
        #expect(!tokens.requiresRefresh(now: now, rejectedAccessToken: nil))
        #expect(tokens.requiresRefresh(now: now, rejectedAccessToken: "current"))
        // Another request already replaced the rejected token: hand out the stored one.
        #expect(!tokens.requiresRefresh(now: now, rejectedAccessToken: "older"))
        var expiring = tokens
        expiring.expiresAt = now.addingTimeInterval(30)
        #expect(expiring.requiresRefresh(now: now, rejectedAccessToken: nil))
    }
}
