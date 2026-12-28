import Foundation
import Testing

@testable import NexGenVideo

@Suite("ElevenLabs direct catalog", .serialized)
struct ElevenLabsDirectCatalogTests {
    final class ModelsURLProtocol: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var reply: (status: Int, body: Data) = (200, Data())
        nonisolated(unsafe) private static var paths: [String] = []

        static func install(status: Int, body: Data) {
            lock.withLock {
                reply = (status, body)
                paths = []
            }
        }

        static func requestedPaths() -> [String] {
            lock.withLock { paths }
        }

        static func session() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ModelsURLProtocol.self]
            return URLSession(configuration: configuration)
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let reply = Self.lock.withLock { () -> (status: Int, body: Data) in
                Self.paths.append(url.path)
                return Self.reply
            }
            let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private static let listing = Data("""
    [
      {"model_id": "eleven_v3", "name": "Eleven v3", "can_do_text_to_speech": true, "requires_alpha_access": false},
      {"model_id": "eleven_multilingual_v2", "name": "Eleven Multilingual v2", "can_do_text_to_speech": true},
      {"model_id": "eleven_multilingual_sts_v2", "name": "Eleven Multilingual v2 STS", "can_do_text_to_speech": false},
      {"model_id": "eleven_private_alpha", "name": "Alpha", "can_do_text_to_speech": true, "requires_alpha_access": true},
      {"name": "missing id", "can_do_text_to_speech": true}
    ]
    """.utf8)

    @Test("Only fal-hosted ElevenLabs endpoints the direct client implements get a direct offer")
    func dualOfferIsRestrictedToImplementedEndpoints() {
        #expect(ProviderManifest.defaultOffers(forModelId: "fal-ai/elevenlabs/music").map(\.provider) == [.elevenlabs, .fal])
        #expect(ProviderManifest.defaultOffers(forModelId: "fal-ai/elevenlabs/tts/eleven-v3").map(\.provider) == [.fal])
        let direct = FalModelRegistry.entries.filter { $0.offers?.contains { $0.provider == .elevenlabs } == true }
        #expect(!direct.isEmpty)
        #expect(direct.allSatisfy { ElevenLabsClient.directFalEndpointIDs.contains($0.id) })
    }

    @Test("The model list keeps text-to-speech models that need no alpha access and skips the curated duplicate")
    func modelListOffersOnlyRunnableTextToSpeech() throws {
        let parsed = try #require(ElevenLabsClient.parseModels(Self.listing))
        #expect(parsed.map(\.id) == [
            "eleven_v3", "eleven_multilingual_v2", "eleven_multilingual_sts_v2", "eleven_private_alpha",
        ])
        let wrapped = Data("{\"models\":[{\"model_id\":\"eleven_flash_v2_5\",\"can_do_text_to_speech\":true}]}".utf8)
        #expect(ElevenLabsClient.parseModels(wrapped)?.map(\.id) == ["eleven_flash_v2_5"])
        #expect(ElevenLabsClient.parseModels(Data("{}".utf8)) == nil)

        let offered = ElevenLabsDirectCatalog.offeredModels(parsed)
        #expect(offered.map(\.id) == ["eleven_v3"])
        let entry = ElevenLabsDirectCatalog.entry(for: try #require(offered.first))
        #expect(entry.id == "elevenlabs-api/eleven_v3")
        #expect(entry.kind == .audio)
        let offer = try #require(entry.offers?.first)
        #expect(offer.provider == .elevenlabs)
        #expect(offer.providerRef == "eleven_v3")
    }

    @Test("A listed model becomes dispatchable only once published, and a rejected key fails as an authentication problem")
    func refreshPublishesAndClassifiesFailures() async throws {
        ElevenLabsDirectCatalog.reset()
        defer { ElevenLabsDirectCatalog.reset() }
        ModelsURLProtocol.install(status: 200, body: Self.listing)
        let client = ElevenLabsClient(apiKey: "test-key", session: ModelsURLProtocol.session())

        let success = await ElevenLabsDirectCatalog.refresh(using: client)
        #expect(success.entries?.map(\.id) == ["elevenlabs-api/eleven_v3"])
        #expect(success.state.phase == .completed)
        #expect(!ElevenLabsDirectCatalog.isTextToSpeechModel("eleven_v3"))
        ElevenLabsDirectCatalog.publish(try #require(success.entries), discovery: success.state)
        #expect(ElevenLabsDirectCatalog.isTextToSpeechModel("eleven_v3"))
        #expect(!ElevenLabsDirectCatalog.isTextToSpeechModel("eleven_private_alpha"))
        #expect(ModelsURLProtocol.requestedPaths() == ["/v1/models"])

        ModelsURLProtocol.install(status: 401, body: Data("{\"detail\":\"invalid_api_key\"}".utf8))
        let rejected = await ElevenLabsDirectCatalog.refresh(using: client)
        #expect(rejected.entries == nil)
        guard case .authentication? = rejected.failure else {
            Issue.record("expected an authentication failure, got \(String(describing: rejected.failure))")
            return
        }
        #expect(rejected.state.phase == .failed)
        #expect(ElevenLabsDirectCatalog.isTextToSpeechModel("eleven_v3"))
    }

    @MainActor
    @Test("A key change removes the direct ElevenLabs models and drops a late result for the old key or account")
    func keyChangeRemovesDirectModels() {
        let catalog = ModelCatalog()
        let model = ElevenLabsClient.Model(
            id: "eleven_v3", name: "Eleven v3", canDoTextToSpeech: true, requiresAlphaAccess: false
        )
        catalog.applyDiscovered([ElevenLabsDirectCatalog.entry(for: model)], for: .elevenlabs)
        #expect(catalog.discoveredModelCount(for: .elevenlabs) == 1)
        let passGeneration = CatalogDiscovery.directCredentialGeneration

        CatalogDiscovery.invalidateCredentialBoundDiscovery(catalog: catalog)

        #expect(catalog.discoveredModelCount(for: .elevenlabs) == 0)
        #expect(!CatalogDiscovery.acceptsResult(for: .elevenlabs, passGeneration: passGeneration))
        #expect(!CatalogDiscovery.acceptsResult(for: .higgsfield, passGeneration: passGeneration))
        #expect(CatalogDiscovery.acceptsResult(for: .ace, passGeneration: passGeneration), "a local app has no key or account")
    }
}
