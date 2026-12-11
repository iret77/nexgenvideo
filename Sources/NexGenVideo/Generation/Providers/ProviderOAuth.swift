import AuthenticationServices
import Foundation
import Security

/// OAuth error surface shared by the store and the flow.
enum OAuthError: LocalizedError {
    case notOAuth
    case discoveryFailed(String)
    case registrationFailed(String)
    case userCancelled
    case tokenExchangeFailed(String)

    var errorDescription: String? {
        switch self {
        case .notOAuth: return "This provider doesn't use OAuth."
        case .discoveryFailed(let m): return "Couldn't reach the provider's sign-in service: \(m)"
        case .registrationFailed(let m): return "Sign-in setup failed: \(m)"
        case .userCancelled: return "Sign-in was cancelled."
        case .tokenExchangeFailed(let m): return "Sign-in didn't complete: \(m)"
        }
    }
}

/// Token persistence + refresh + the network steps of the MCP OAuth flow (RFC 9728 discovery, client
/// identification by Client ID Metadata Document or RFC 7591 registration, RFC 6749 token exchange).
/// Nonisolated so sync activation (`ProviderMCP`) and the async MCP client can consult it off the main
/// actor. The browser step lives in `ProviderOAuth`.
extension Notification.Name {
    static let providerOAuthStateChanged = Notification.Name("providerOAuthStateChanged")
}

enum ProviderOAuthStore {
    // Token and rejection state always holds the same lock.
    private final class Persistence: @unchecked Sendable {
        let lock = NSLock()
        var rejected: [GenerationProvider: OAuthCore.StoredTokens] = [:]
    }
    private static let persistence = Persistence()
    private static let refreshCoordinator = RefreshCoordinator()

    private actor RefreshCoordinator {
        private var active: [GenerationProvider: (UUID, Task<String?, Never>)] = [:]

        func token(_ provider: GenerationProvider, now: Date, rejected: String? = nil) async -> String? {
            if let current = active[provider] {
                let shared = await current.1.value
                // A check that began before the rejection can hand back the rejected token itself;
                // then this caller refreshes, unless another refresh started meanwhile.
                guard let rejected, shared == rejected else { return shared }
                if let next = active[provider], next.0 != current.0 { return await next.1.value }
            }
            let id = UUID()
            let task = Task { await ProviderOAuthStore.refreshAccessToken(provider, now: now, rejected: rejected) }
            active[provider] = (id, task)
            let result = await task.value
            if active[provider]?.0 == id { active[provider] = nil }
            return result
        }
    }
    static func account(_ p: GenerationProvider) -> String { "provider.\(p.rawValue).oauth" }

    static func isConnected(_ provider: GenerationProvider, now: Date = Date()) -> Bool {
        guard let tokens = loadUsable(provider) else { return false }
        return tokens.sessionState(now: now) != .reauthenticationRequired
    }

    @discardableResult
    static func disconnect(_ provider: GenerationProvider) -> Bool {
        guard persistence.lock.withLock({
            guard KeychainStore.delete(account: account(provider)) else { return false }
            persistence.rejected[provider] = nil
            return true
        }) else { return false }
        NotificationCenter.default.post(name: .providerKeysChanged, object: nil)
        return true
    }

    /// A currently-valid access token, refreshing transparently when expired. Nil when not signed in
    /// or a refresh failed (→ the UI prompts a fresh sign-in).
    static func validAccessToken(_ provider: GenerationProvider, now: Date = Date()) async -> String? {
        await refreshCoordinator.token(provider, now: now)
    }

    /// A new access token after the provider's MCP server rejected `rejected` with HTTP 401: the
    /// sign-in is refreshed even though the token looked fresh, unless it already holds a different
    /// one. A refresh the server rejects for good (`invalid_client`, `invalid_grant`, …) removes the
    /// sign-in, so the user is asked to sign in again; nil then and on any other failure.
    static func accessToken(
        afterRejecting rejected: String, for provider: GenerationProvider, now: Date = Date()
    ) async -> String? {
        Log.generation.notice("OAuth access token for \(provider.rawValue) was rejected; refreshing the sign-in once")
        let token = await refreshCoordinator.token(provider, now: now, rejected: rejected)
        return token == rejected ? nil : token
    }

    private static func refreshAccessToken(_ provider: GenerationProvider, now: Date, rejected: String?) async -> String? {
        guard let original = loadUsable(provider) else { return nil }
        if !original.requiresRefresh(now: now, rejectedAccessToken: rejected) { return original.accessToken }
        guard let refresh = original.refreshToken, !refresh.isEmpty else { return nil }
        do {
            let tokens = try await refreshed(original, refreshToken: refresh, now: now) { url, body in
                try await postToken(url, body: body)
            }
            guard replace(original, with: tokens, for: provider) else {
                return freshToken(provider, now: now)
            }
            return tokens.accessToken
        } catch let error as TokenRequestError where error.requiresReauthentication {
            if replace(original, with: nil, for: provider) {
                NotificationCenter.default.post(name: .providerKeysChanged, object: nil)
                Log.generation.notice("OAuth refresh rejected for \(provider.rawValue); a new sign-in is required")
            } else if load(provider) == original {
                NotificationCenter.default.post(name: .providerOAuthStateChanged, object: nil)
                Log.generation.error("Rejected OAuth sign-in for \(provider.rawValue) could not be removed from Keychain")
            }
            return freshToken(provider, now: now)
        } catch {
            Log.generation.notice(
                "OAuth refresh failed for \(provider.rawValue): \(error.localizedDescription)"
            )
            return nil
        }
    }

    /// One refresh of a stored sign-in at the token endpoint and with the client ID it was issued with.
    /// A session from dynamic client registration therefore keeps working until the server rejects it
    /// (`TokenRequestError.requiresReauthentication`); only a new sign-in chooses the client
    /// identification anew.
    static func refreshed(
        _ tokens: OAuthCore.StoredTokens, refreshToken: String, now: Date,
        post: (URL, String) async throws -> OAuthCore.TokenResponse
    ) async throws -> OAuthCore.StoredTokens {
        let resp = try await post(tokens.tokenEndpoint, OAuthCore.refreshBody(refreshToken: refreshToken, clientID: tokens.clientID))
        var next = tokens
        next.accessToken = resp.accessToken
        if let r = resp.refreshToken { next.refreshToken = r }
        next.expiresAt = resp.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) }
        return next
    }

    static func load(_ provider: GenerationProvider) -> OAuthCore.StoredTokens? {
        persistence.lock.withLock { loadUnlocked(provider) }
    }

    private static func loadUsable(_ provider: GenerationProvider) -> OAuthCore.StoredTokens? {
        persistence.lock.withLock {
            guard let tokens = loadUnlocked(provider), persistence.rejected[provider] != tokens else { return nil }
            return tokens
        }
    }

    static func failureMessage(_ provider: GenerationProvider) -> String? {
        persistence.lock.withLock {
            guard let tokens = loadUnlocked(provider), persistence.rejected[provider] == tokens else { return nil }
            return "Sign in again. Keychain could not remove the rejected sign-in."
        }
    }

    private static func loadUnlocked(_ provider: GenerationProvider) -> OAuthCore.StoredTokens? {
        guard let raw = KeychainStore.load(account: account(provider)),
              let data = raw.data(using: .utf8),
              let tokens = try? JSONDecoder().decode(OAuthCore.StoredTokens.self, from: data) else { return nil }
        return tokens
    }

    @discardableResult
    static func store(_ tokens: OAuthCore.StoredTokens, for provider: GenerationProvider) -> Bool {
        persistence.lock.withLock { storeUnlocked(tokens, for: provider) }
    }

    private static func replace(_ expected: OAuthCore.StoredTokens, with replacement: OAuthCore.StoredTokens?, for provider: GenerationProvider) -> Bool {
        persistence.lock.withLock {
            guard loadUnlocked(provider) == expected else { return false }
            if let replacement { return storeUnlocked(replacement, for: provider) }
            persistence.rejected[provider] = expected
            return KeychainStore.delete(account: account(provider))
        }
    }

    private static func freshToken(_ provider: GenerationProvider, now: Date) -> String? {
        guard let tokens = loadUsable(provider), tokens.isFresh(now: now) else { return nil }
        return tokens.accessToken
    }

    private static func storeUnlocked(_ tokens: OAuthCore.StoredTokens, for provider: GenerationProvider) -> Bool {
        guard let data = try? JSONEncoder().encode(tokens), let raw = String(data: data, encoding: .utf8) else { return false }
        guard KeychainStore.save(raw, account: account(provider)) else { return false }
        persistence.rejected[provider] = nil
        return true
    }

    // MARK: - Network steps

    static func discover(
        endpoint: URL
    ) async throws -> (resource: OAuthCore.ProtectedResourceMetadata?, server: OAuthCore.ServerMetadata) {
        var authServer = endpoint
        var resource: OAuthCore.ProtectedResourceMetadata?
        if let prURL = OAuthCore.wellKnown("oauth-protected-resource", for: endpoint),
           let pr: OAuthCore.ProtectedResourceMetadata = try? await getJSON(prURL) {
            resource = pr
            if let first = pr.authorizationServers.first { authServer = first }
        }
        for suffix in ["oauth-authorization-server", "openid-configuration"] {
            if let url = OAuthCore.wellKnown(suffix, for: authServer),
               let meta: OAuthCore.ServerMetadata = try? await getJSON(url) {
                return (resource, meta)
            }
        }
        throw OAuthError.discoveryFailed(authServer.host ?? endpoint.absoluteString)
    }

    /// The client ID for a new sign-in: the Client ID Metadata Document URL when the server advertises
    /// CIMD, otherwise one from dynamic client registration.
    static func clientID(for server: OAuthCore.ServerMetadata, scope: String?) async throws -> String {
        switch OAuthCore.clientIdentification(for: server) {
        case .metadataDocument(let clientID):
            return clientID
        case .dynamicRegistration(let endpoint):
            return try await register(at: endpoint, scope: scope)
        case .unsupported:
            throw OAuthError.registrationFailed(
                "the provider supports neither client metadata documents nor dynamic client registration"
            )
        }
    }

    private static func register(at regURL: URL, scope: String?) async throws -> String {
        var req = URLRequest(url: regURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: OAuthCore.registrationBody(scope: scope))
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientID = obj["client_id"] as? String else {
            throw OAuthError.registrationFailed("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return clientID
    }

    static func exchangeAndStore(
        server: OAuthCore.ServerMetadata, code: String, clientID: String, verifier: String,
        for provider: GenerationProvider, now: Date = Date()
    ) async throws {
        let resp = try await postToken(server.tokenEndpoint, body: OAuthCore.tokenExchangeBody(code: code, clientID: clientID, verifier: verifier))
        guard store(OAuthCore.StoredTokens(
            accessToken: resp.accessToken, refreshToken: resp.refreshToken,
            expiresAt: resp.expiresIn.map { now.addingTimeInterval(TimeInterval($0)) },
            clientID: clientID, tokenEndpoint: server.tokenEndpoint), for: provider) else {
            throw OAuthError.tokenExchangeFailed("Keychain could not save this sign-in. Try again.")
        }
    }

    struct TokenRequestError: LocalizedError {
        let status: Int
        let oauthCode: String?
        let detail: String?

        /// The stored sign-in can never succeed again, so it is removed and the user signs in anew.
        /// `invalid_client` is how a server rejects a client ID it no longer accepts, e.g. one from
        /// dynamic client registration after the server switched registration off (CIMD §6.1 uses it
        /// for terminal client failures and HTTP 503 for transient ones, which keep the session).
        var requiresReauthentication: Bool {
            status == 401
                || ["invalid_client", "invalid_grant", "invalid_token", "unauthorized_client"]
                    .contains(oauthCode ?? "")
        }

        var errorDescription: String? {
            let suffix = detail.map { ": \($0)" } ?? ""
            return "Token request failed with HTTP \(status)\(suffix)"
        }
    }

    static func postToken(_ url: URL, body: String) async throws -> OAuthCore.TokenResponse {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw TokenRequestError(
                status: (resp as? HTTPURLResponse)?.statusCode ?? 0,
                oauthCode: payload?["error"] as? String,
                detail: payload?["error_description"] as? String
            )
        }
        let token = try JSONDecoder().decode(OAuthCore.TokenResponse.self, from: data)
        guard !token.accessToken.isEmpty else {
            throw OAuthError.tokenExchangeFailed("the provider returned an empty access token")
        }
        return token
    }

    static func getJSON<T: Decodable>(_ url: URL) async throws -> T {
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw OAuthError.discoveryFailed("HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// Drives provider OAuth around a browser callback supplied by SwiftUI's `webAuthenticationSession`.
@MainActor
enum ProviderOAuth {
    static func signIn(
        _ provider: GenerationProvider,
        authenticate: (URL) async throws -> URL
    ) async throws {
        guard let cap = provider.mcpCapability, cap.auth == .oauth else { throw OAuthError.notOAuth }
        let endpoint = ProviderMCP.resolvedEndpoint(provider) ?? cap.defaultURL

        let (resource, server) = try await ProviderOAuthStore.discover(endpoint: endpoint)
        let scope = OAuthCore.requestedScope(resource: resource, server: server)
        let clientID = try await ProviderOAuthStore.clientID(for: server, scope: scope)
        let pkce = OAuthCore.PKCE(verifier: Self.randomToken(64))
        let state = Self.randomToken(32)
        guard let authURL = OAuthCore.authorizationURL(
            authorizationEndpoint: server.authorizationEndpoint, clientID: clientID,
            scope: scope, state: state, pkce: pkce, resource: endpoint)
        else { throw OAuthError.discoveryFailed("bad authorization endpoint") }

        let callback = try await browserCallback(authURL, authenticate: authenticate)
        guard let code = OAuthCore.authorizationCode(from: callback, expectedState: state) else {
            throw OAuthError.tokenExchangeFailed("no authorization code returned")
        }
        try await ProviderOAuthStore.exchangeAndStore(server: server, code: code, clientID: clientID, verifier: pkce.verifier, for: provider)
        NotificationCenter.default.post(name: .providerKeysChanged, object: nil)
    }

    static func browserCallback(
        _ authorizationURL: URL,
        authenticate: (URL) async throws -> URL
    ) async throws -> URL {
        do {
            return try await authenticate(authorizationURL)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as OAuthError {
            throw error
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                throw OAuthError.userCancelled
            }
            throw OAuthError.tokenExchangeFailed(error.localizedDescription)
        }
    }

    private static func randomToken(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return OAuthCore.base64URL(data)
    }
}
