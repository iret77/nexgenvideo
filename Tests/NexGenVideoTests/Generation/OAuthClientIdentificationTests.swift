import Foundation
import Testing
@testable import NexGenVideo

/// Client identification for provider sign-in: the Client ID Metadata Document (CIMD) whenever the
/// authorization server advertises it, Dynamic Client Registration otherwise, the scope a new sign-in
/// requests, and stored sessions that keep their client ID until the server rejects it.
@Suite("OAuth client identification")
struct OAuthClientIdentificationTests {
    private static let pagesBase = "https://iret77.github.io/nexgenvideo/"

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func metadata(_ json: String) throws -> OAuthCore.ServerMetadata {
        try JSONDecoder().decode(OAuthCore.ServerMetadata.self, from: Data(json.utf8))
    }

    private func formValue(_ name: String, in body: String) -> String? {
        var components = URLComponents()
        components.percentEncodedQuery = body
        return components.queryItems?.first { $0.name == name }?.value
    }

    // MARK: - Selection

    @Test("a server advertising CIMD gets the metadata document URL even when it also offers registration")
    func cimdPreferredOverRegistration() throws {
        // Shape of the authorization server metadata Higgsfield's sign-in publishes.
        let server = try metadata(#"""
        {"issuer":"https://higgsfield.ai/_clerk",
         "authorization_endpoint":"https://higgsfield.ai/_clerk/oauth/authorize",
         "token_endpoint":"https://higgsfield.ai/_clerk/oauth/token",
         "registration_endpoint":"https://higgsfield.ai/_clerk/oauth/register",
         "scopes_supported":["openid","email","offline_access"],
         "code_challenge_methods_supported":["S256"],
         "client_id_metadata_document_supported":true}
        """#)
        #expect(OAuthCore.clientIdentification(for: server)
            == .metadataDocument(clientID: "https://iret77.github.io/nexgenvideo/oauth/client-metadata.json"))
    }

    @Test("servers without CIMD fall back to registration, and a malformed flag never breaks discovery")
    func registrationFallback() throws {
        let register = URL(string: "https://auth.example.com/register")!
        let absent = try metadata(#"""
        {"authorization_endpoint":"https://auth.example.com/authorize","token_endpoint":"https://auth.example.com/token",
         "registration_endpoint":"https://auth.example.com/register","scopes_supported":["full_access"]}
        """#)
        #expect(OAuthCore.clientIdentification(for: absent) == .dynamicRegistration(endpoint: register))

        let disabled = try metadata(#"""
        {"authorization_endpoint":"https://auth.example.com/authorize","token_endpoint":"https://auth.example.com/token",
         "registration_endpoint":"https://auth.example.com/register","client_id_metadata_document_supported":false}
        """#)
        #expect(OAuthCore.clientIdentification(for: disabled) == .dynamicRegistration(endpoint: register))

        let malformed = try metadata(#"""
        {"authorization_endpoint":"https://auth.example.com/authorize","token_endpoint":"https://auth.example.com/token",
         "registration_endpoint":"https://auth.example.com/register","client_id_metadata_document_supported":"true"}
        """#)
        #expect(OAuthCore.clientIdentification(for: malformed) == .dynamicRegistration(endpoint: register))

        let neither = try metadata(#"""
        {"authorization_endpoint":"https://auth.example.com/authorize","token_endpoint":"https://auth.example.com/token"}
        """#)
        #expect(OAuthCore.clientIdentification(for: neither) == .unsupported)
    }

    @Test("a new sign-in requests the protected resource's scopes, else the authorization server's")
    func scopeSelection() throws {
        let server = try metadata(#"""
        {"authorization_endpoint":"https://higgsfield.ai/_clerk/oauth/authorize",
         "token_endpoint":"https://higgsfield.ai/_clerk/oauth/token",
         "scopes_supported":["openid","profile","email","public_metadata","private_metadata","offline_access","user:org:read"],
         "client_id_metadata_document_supported":true}
        """#)
        // Shape of the protected-resource metadata Higgsfield's MCP endpoint publishes.
        let resource = try JSONDecoder().decode(OAuthCore.ProtectedResourceMetadata.self, from: Data(#"""
        {"resource":"https://mcp.higgsfield.ai/mcp","authorization_servers":["https://higgsfield.ai/_clerk"],
         "scopes_supported":["openid","email","offline_access"],"bearer_methods_supported":["header"]}
        """#.utf8))
        #expect(OAuthCore.requestedScope(resource: resource, server: server) == "openid email offline_access")

        let withoutScopes = try JSONDecoder().decode(OAuthCore.ProtectedResourceMetadata.self, from: Data(#"""
        {"authorization_servers":["https://higgsfield.ai/_clerk"],"scopes_supported":[]}
        """#.utf8))
        let serverScopes = "openid profile email public_metadata private_metadata offline_access user:org:read"
        #expect(OAuthCore.requestedScope(resource: withoutScopes, server: server) == serverScopes)
        #expect(OAuthCore.requestedScope(resource: nil, server: server) == serverScopes)
        let bare = try metadata(#"""
        {"authorization_endpoint":"https://a.example/authorize","token_endpoint":"https://a.example/token"}
        """#)
        #expect(OAuthCore.requestedScope(resource: nil, server: bare) == nil)
    }

    // MARK: - Checked-in metadata document

    @Test("the published metadata document describes exactly the client the app signs in as")
    func metadataDocumentMatchesApp() throws {
        let clientID = OAuthCore.clientMetadataDocumentURL
        // CIMD §3: https, a path other than "/", no userinfo, query, fragment or dot segments.
        let url = try #require(URLComponents(string: clientID))
        #expect(url.scheme == "https")
        #expect(url.user == nil && url.password == nil && url.query == nil && url.fragment == nil)
        #expect(url.path.count > 1)
        let segments = url.path.split(separator: "/").map(String.init)
        #expect(!segments.contains(".") && !segments.contains(".."))

        // GitHub Pages publishes `pages/` at the project URL, so the URL names the checked-in file.
        #expect(clientID.hasPrefix(Self.pagesBase))
        let file = repositoryRoot.appendingPathComponent("pages")
            .appendingPathComponent(String(clientID.dropFirst(Self.pagesBase.count)))
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let document = try #require(object as? [String: Any])

        #expect(document["client_id"] as? String == clientID)
        #expect(document["client_name"] as? String == OAuthCore.clientName)

        // The redirect URI, grant types and response type the app actually sends must all be declared.
        let pkce = OAuthCore.PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let authorization = try #require(OAuthCore.authorizationURL(
            authorizationEndpoint: URL(string: "https://auth.example.com/authorize")!,
            clientID: clientID, scope: nil, state: "s", pkce: pkce,
            resource: URL(string: "https://mcp.example.com/mcp")!))
        let query = URLComponents(url: authorization, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func sent(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let sentRedirect = try #require(sent("redirect_uri"))
        let sentResponseType = try #require(sent("response_type"))
        #expect(sent("client_id") == clientID)
        #expect(document["redirect_uris"] as? [String] == [sentRedirect])
        #expect(formValue("redirect_uri", in: OAuthCore.tokenExchangeBody(code: "c", clientID: clientID, verifier: "v"))
            == sentRedirect)
        #expect(document["response_types"] as? [String] == [sentResponseType])
        let sentGrants = Set([
            OAuthCore.tokenExchangeBody(code: "c", clientID: clientID, verifier: "v"),
            OAuthCore.refreshBody(refreshToken: "r", clientID: clientID),
        ].compactMap { formValue("grant_type", in: $0) })
        #expect(sentGrants.count == 2)
        #expect(Set(document["grant_types"] as? [String] ?? []) == sentGrants)

        // A public client: no secret, and both auth-method fields say "none" (§4.1, §5).
        #expect(!document.keys.contains("client_secret"))
        #expect(document["token_endpoint_auth_method"] as? String == "none")
        #expect(document["token_endpoint_auth_methods_supported"] as? [String] == ["none"])

        // The fallback registration describes the same client.
        let registration = OAuthCore.registrationBody(scope: nil)
        #expect(registration["client_name"] as? String == document["client_name"] as? String)
        #expect(registration["redirect_uris"] as? [String] == document["redirect_uris"] as? [String])
    }

    // MARK: - Stored sessions from dynamic client registration

    @Test("a stored registration session from an earlier build refreshes with its own client ID")
    func storedRegistrationSessionKeepsItsClient() async throws {
        // Keychain JSON as Build 171 wrote it: an opaque client ID from dynamic client registration.
        let stored = try JSONDecoder().decode(OAuthCore.StoredTokens.self, from: Data(#"""
        {"accessToken":"old-access","refreshToken":"old-refresh","expiresAt":787000000,
         "clientID":"dcr-client-build-171","tokenEndpoint":"https:\/\/higgsfield.ai\/_clerk\/oauth\/token"}
        """#.utf8))
        #expect(stored.clientID == "dcr-client-build-171")

        let now = Date(timeIntervalSinceReferenceDate: 787_000_100)
        let refreshed = try await ProviderOAuthStore.refreshed(stored, refreshToken: "old-refresh", now: now) { url, body in
            #expect(url == URL(string: "https://higgsfield.ai/_clerk/oauth/token")!)
            #expect(formValue("grant_type", in: body) == "refresh_token")
            #expect(formValue("refresh_token", in: body) == "old-refresh")
            #expect(formValue("client_id", in: body) == "dcr-client-build-171")
            return OAuthCore.TokenResponse(accessToken: "new-access", refreshToken: "new-refresh", expiresIn: 86_400)
        }
        #expect(refreshed.accessToken == "new-access")
        #expect(refreshed.refreshToken == "new-refresh")
        #expect(refreshed.expiresAt == now.addingTimeInterval(86_400))
        #expect(refreshed.clientID == "dcr-client-build-171")
        #expect(refreshed.tokenEndpoint == stored.tokenEndpoint)
    }

    @Test("a refresh rejected for an invalid client asks for a new sign-in; a transient failure keeps the session")
    func rejectedClientRequiresSignIn() {
        typealias Failure = ProviderOAuthStore.TokenRequestError
        #expect(Failure(status: 400, oauthCode: "invalid_client", detail: nil).requiresReauthentication)
        #expect(Failure(status: 401, oauthCode: "invalid_client", detail: nil).requiresReauthentication)
        #expect(Failure(status: 400, oauthCode: "invalid_grant", detail: nil).requiresReauthentication)
        #expect(!Failure(status: 503, oauthCode: nil, detail: nil).requiresReauthentication)
        #expect(!Failure(status: 500, oauthCode: "server_error", detail: nil).requiresReauthentication)
        #expect(!Failure(status: 429, oauthCode: nil, detail: nil).requiresReauthentication)
    }
}
