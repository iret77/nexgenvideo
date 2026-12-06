import Foundation

struct FalListedEndpoint: Codable, Sendable, Equatable {
    let endpointID: String
    let category: String?
    let status: FalEndpointStatus
    let updatedAt: String?
    let retiresAt: String?
    let kind: String?

    init(
        endpointID: String,
        category: String? = nil,
        status: FalEndpointStatus = .active,
        updatedAt: String? = nil,
        retiresAt: String? = nil,
        kind: String? = nil
    ) {
        self.endpointID = endpointID
        self.category = category
        self.status = status
        self.updatedAt = updatedAt
        self.retiresAt = retiresAt
        self.kind = kind
    }

    /// Nil for an item without a usable endpoint id.
    init?(modelObject item: FalJSONValue, fallbackCategory: String? = nil) {
        guard let object = item.objectValue,
              let endpointID = object["endpoint_id"]?.stringValue,
              !endpointID.isEmpty,
              (try? FalClient.route(endpoint: endpointID)) != nil else { return nil }
        let metadata = object["metadata"]?.objectValue ?? [:]
        self.init(
            endpointID: endpointID,
            category: metadata["category"]?.stringValue ?? fallbackCategory,
            status: FalEndpointStatus(rawValue: metadata["status"]?.stringValue ?? "") ?? .unknown,
            updatedAt: metadata["updated_at"]?.stringValue,
            retiresAt: object["retires_at"]?.stringValue,
            kind: metadata["kind"]?.stringValue
        )
    }

    var isTraining: Bool { kind == "training" || category == "training" }

    func isRetired(at date: Date) -> Bool {
        guard let retiresAt, let retirement = Self.date(retiresAt) else { return false }
        return retirement <= date
    }

    static func date(_ value: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: value) ?? fractional.date(from: value)
    }
}

struct FalUnusableSchema: Codable, Sendable, Equatable {
    let updatedAt: String?
    let reason: String
}

/// One discovery pass; when `isPartial`, absence from `liveEndpoints` proves nothing.
struct FalCatalogDiscovery: Sendable {
    var liveEndpoints: [String: FalListedEndpoint] = [:]
    var contracts: [String: FalEndpointContract] = [:]
    var unusableSchemas: [String: FalUnusableSchema] = [:]
    var missingEndpointIDs: Set<String> = []
    var isPartial = false
    var issues: [String] = []
    /// Categories listed to the end; a resumed pass does not list them again.
    var listedCategories: Set<String> = []
    /// The next page of a category whose listing stopped part way.
    var listingCursors: [String: String] = [:]
    /// Unlisted ids fal answered a lookup for.
    var lookedUpEndpointIDs: Set<String> = []

    mutating func markPartial(_ issue: String) {
        isPartial = true
        issues.append(issue)
    }

    /// Leads the issues, so the summary says why the pass stopped.
    mutating func markStopped(_ issue: String) {
        isPartial = true
        issues.insert(issue, at: 0)
    }

    mutating func finishListing(_ category: String) {
        listedCategories.insert(category)
        listingCursors[category] = nil
    }

    /// Finished work carries over; unfinished work and its issues are redone.
    func resumed() -> FalCatalogDiscovery {
        var next = self
        next.isPartial = false
        next.issues = []
        return next
    }
}

/// Waits out fal.ai rate limits: Retry-After, else doubling backoff, within one budget per pass.
struct FalDiscoveryPacing: Sendable {
    var budget: TimeInterval = 15 * 60
    var initialBackoff: TimeInterval = 2
    var maxBackoff: TimeInterval = 60
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    /// Nil when the wait would overrun the budget left after `waited`.
    func delay(retryAfter: TimeInterval?, consecutive: Int, waited: TimeInterval) -> TimeInterval? {
        let backoff = min(maxBackoff, initialBackoff * Double(1 << min(max(0, consecutive), 16)))
        let delay = max(initialBackoff, retryAfter ?? backoff)
        return waited + delay <= budget ? delay : nil
    }
}
