import Foundation

/// Progress of one provider's runtime model-catalog discovery, for Settings and diagnostics.
struct RuntimeCatalogDiscoveryState: Sendable, Equatable {
    enum Phase: String, Sendable, Equatable {
        case idle, refreshing, completed, partial, failed
    }

    var phase: Phase
    /// When the published catalog last changed from a provider answer.
    var lastUpdated: Date?
    var message: String?

    init(phase: Phase, lastUpdated: Date? = nil, message: String? = nil) {
        self.phase = phase
        self.lastUpdated = lastUpdated
        self.message = message
    }

    static let idle = RuntimeCatalogDiscoveryState(phase: .idle)
}

enum RuntimeCatalogRefreshFailure: Sendable, Equatable {
    case authentication(String)
    case unavailable(String)
    case transient(String)

    var message: String {
        switch self {
        case .authentication(let message), .unavailable(let message), .transient(let message): message
        }
    }

    /// Same split as `DirectImageDiscovery`, usable off the main actor.
    static func classify(_ error: Error, provider: String) -> RuntimeCatalogRefreshFailure {
        if let backendError = error as? GenerationBackendError,
           case .api(let status, _, _) = backendError {
            if status == 401 || status == 403 {
                return .authentication("The saved key was rejected. Replace it to refresh this provider's models.")
            }
            if !(status == 408 || status == 425 || status == 429 || status >= 500) {
                return .unavailable("\(provider) model catalog refresh was rejected: \(error.localizedDescription)")
            }
        }
        return .transient(
            "\(provider) model catalog refresh failed: \(error.localizedDescription). Check your connection, then choose Refresh models in Providers or Models."
        )
    }
}
