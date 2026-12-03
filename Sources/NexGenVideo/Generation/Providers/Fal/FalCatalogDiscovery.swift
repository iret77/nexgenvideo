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

    mutating func markPartial(_ issue: String) {
        isPartial = true
        issues.append(issue)
    }
}
