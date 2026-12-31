import Foundation
import MCP

/// The bearer token an OAuth-backed provider MCP client sends, renewed when the provider's MCP server
/// rejects it with HTTP 401: an access token can be revoked before its expiry, e.g. when the server
/// stops accepting the client it was issued to. The modern protocol path asks it directly; the SDK
/// transport of the legacy path consults it as its authorizer.
///
/// Every rejected request renews at most once: when the server rejects the renewed token too, that
/// request fails instead of looping, and the next request may renew again. The renewal itself (`ProviderOAuthStore.accessToken(afterRejecting:for:)`) refreshes the stored sign-in, and a
/// refresh the server rejects for good removes it so the user signs in again.
final class MCPBearerCredential: HTTPClientAuthorizer, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String
    /// Legacy path only. The transport sends a request, its rejection and its retry on one task, and names the request nowhere.
    private var requests: [Int: LegacyRequest] = [:]
    private let renew: @Sendable (_ rejected: String) async -> String?

    private struct LegacyRequest {
        var sentToken: String
        var renewed = false
    }

    init(token: String, renew: @escaping @Sendable (_ rejected: String) async -> String?) {
        self.token = token
        self.renew = renew
    }

    var currentToken: String { lock.withLock { token } }

    /// After the server rejected `rejected` with HTTP 401: true when a different token is ready for
    /// one retry of that request, false when the request has to fail. The caller asks once per request.
    func renewAfterRejection(of rejected: String) async -> Bool {
        if currentToken != rejected { return true }   // a concurrent request already renewed it
        guard let fresh = await renew(rejected), !fresh.isEmpty, fresh != rejected else { return false }
        lock.withLock { token = fresh }
        return true
    }

    // MARK: - HTTPClientAuthorizer (legacy SDK transport)

    /// The transport asks again after a retry that was rejected too; that second answer is a refusal.
    var maxAuthorizationAttempts: Int { 2 }

    /// The transport calls this once before the first attempt of every request.
    func prepareAuthorization(for endpoint: URL, session: URLSession) async throws {
        guard let request = Self.currentRequest else { return }
        lock.withLock { requests[request] = nil }
    }

    /// Synchronous, so the closure stays the synchronous overload.
    private static var currentRequest: Int? { withUnsafeCurrentTask { $0?.hashValue } }

    func validateEndpointSecurity(for endpoint: URL) throws {}

    func authorizationHeader(for endpoint: URL) -> String? {
        let request = Self.currentRequest
        let token = lock.withLock {
            if let request { requests[request, default: LegacyRequest(sentToken: self.token)].sentToken = self.token }
            return self.token
        }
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
        let request = Self.currentRequest
        let rejected: String? = lock.withLock {
            guard let request else { return token }
            let state = requests[request] ?? LegacyRequest(sentToken: token)
            // Refused for good: the transport asks no more.
            if state.renewed { requests[request] = nil; return nil }
            requests[request] = LegacyRequest(sentToken: state.sentToken, renewed: true)
            return state.sentToken
        }
        guard let rejected else { return false }
        guard await renewAfterRejection(of: rejected) else { return false }
        // The renewal took time in which the paid request may have lost its approval.
        try await PaidSend.SDKCall.current?.requireApproval()
        return true
    }
}
