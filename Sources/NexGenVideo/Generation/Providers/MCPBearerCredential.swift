import Foundation
import MCP

/// The bearer token an OAuth-backed provider MCP client sends, renewed when the provider's MCP server
/// rejects it with HTTP 401: an access token can be revoked before its expiry, e.g. when the server
/// stops accepting the client it was issued to. The modern protocol path asks it directly; the SDK
/// transport of the legacy path consults it as its authorizer.
///
/// Every rejected request renews at most once, and a token obtained by renewal is never renewed
/// again: when the server rejects that one too, the request fails instead of looping. The renewal
/// itself (`ProviderOAuthStore.accessToken(afterRejecting:for:)`) refreshes the stored sign-in, and a
/// refresh the server rejects for good removes it so the user signs in again.
final class MCPBearerCredential: HTTPClientAuthorizer, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String
    private var tokenFromRenewal = false
    private let renew: @Sendable (_ rejected: String) async -> String?

    init(token: String, renew: @escaping @Sendable (_ rejected: String) async -> String?) {
        self.token = token
        self.renew = renew
    }

    var currentToken: String { lock.withLock { token } }

    /// After the server rejected `rejected` with HTTP 401: true when a different token is ready for
    /// one retry of that request, false when the request has to fail.
    func renewAfterRejection(of rejected: String) async -> Bool {
        enum Step { case retry, renew, stop }
        let step: Step = lock.withLock {
            if token != rejected { return .retry }   // a concurrent request already renewed it
            if tokenFromRenewal { return .stop }     // the renewed token was rejected as well
            return .renew
        }
        switch step {
        case .retry:
            return true
        case .stop:
            return false
        case .renew:
            guard let fresh = await renew(rejected), !fresh.isEmpty, fresh != rejected else { return false }
            lock.withLock {
                token = fresh
                tokenFromRenewal = true
            }
            return true
        }
    }

    // MARK: - HTTPClientAuthorizer (legacy SDK transport)

    /// The transport asks again after a retry that was rejected too; that second answer is a refusal,
    /// because the token it would renew came from a renewal.
    var maxAuthorizationAttempts: Int { 2 }

    func validateEndpointSecurity(for endpoint: URL) throws {}

    func authorizationHeader(for endpoint: URL) -> String? {
        let token = currentToken
        return token.isEmpty ? nil : "Bearer \(token)"
    }

    func handleChallenge(
        statusCode: Int,
        headers: [String: String],
        endpoint: URL,
        operationKey: String?,
        session: URLSession
    ) async throws -> Bool {
        // 403 means missing permission, which a refreshed token of the same grant cannot fix.
        guard statusCode == 401 else { return false }
        return await renewAfterRejection(of: currentToken)
    }
}
