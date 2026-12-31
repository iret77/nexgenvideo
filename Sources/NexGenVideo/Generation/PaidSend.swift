import Foundation

/// The last check before a paid request leaves this Mac. Every provider client asks right before each send, a repeated one included.
enum PaidSend {
    /// Set by the run that owns the request.
    @TaskLocal static var approval: (@MainActor @Sendable () throws -> Void)?

    /// The request was not sent, or its earlier attempt was turned away before it ran.
    struct Withheld: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    static func requireApproval() async throws {
        guard let approval else { return }
        do { try await approval() } catch { throw Withheld(message: error.localizedDescription) }
    }

    /// Marks a paid call inside the MCP SDK's transport, which repeats a request by itself and replaces the error.
    final class SDKCall: @unchecked Sendable {
        @TaskLocal static var current: SDKCall?
        private let lock = NSLock()
        private var stored: Withheld?

        var withheld: Withheld? { lock.withLock { stored } }

        func requireApproval() async throws {
            do { try await PaidSend.requireApproval() } catch let error as Withheld {
                lock.withLock { stored = error }
                throw error
            }
        }
    }
}
