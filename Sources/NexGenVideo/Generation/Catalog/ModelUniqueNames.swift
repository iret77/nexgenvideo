import Foundation

/// Names for one catalog in which no two models of a task read the same.
enum ModelUniqueNames {
    static func build(_ listings: [ModelListing], tags: [String: ModelTags]) -> [String: String] {
        var names: [String: String] = [:]
        for group in Dictionary(grouping: listings, by: { key($0.displayName) }).values {
            guard group.count > 1 else {
                for listing in group { names[listing.id] = listing.displayName }
                continue
            }
            let ordered = group.sorted { $0.id < $1.id }
            let details = Dictionary(ordered.map { ($0.id, Self.details(of: $0, in: ordered, tags: tags)) },
                                     uniquingKeysWith: { first, _ in first })
            var proposed: [String: String] = [:]
            for listing in ordered {
                let peers = ordered.filter { isOffered($0, beside: listing) }
                guard !peers.isEmpty else {
                    proposed[listing.id] = listing.displayName
                    continue
                }
                let own = details[listing.id] ?? []
                let detail = own.indices.first { kind in
                    !own[kind].isEmpty && !peers.contains { key(details[$0.id]?[kind] ?? "") == key(own[kind]) }
                }.map { own[$0] } ?? own.last { !$0.isEmpty }
                proposed[listing.id] = detail.map { "\(listing.displayName) · \($0)" } ?? listing.displayName
            }
            // Only names that still read the same are counted through, in a fixed order.
            for same in Dictionary(grouping: ordered, by: { key(proposed[$0.id] ?? $0.displayName) }).values {
                for (position, listing) in same.enumerated() {
                    let name = proposed[listing.id] ?? listing.displayName
                    let collides = same.contains { isOffered($0, beside: listing) }
                    names[listing.id] = collides ? "\(name) (\(position + 1))" : name
                }
            }
        }
        return names
    }

    private static func key(_ text: String) -> String { text.folding(options: .caseInsensitive, locale: .current) }

    private static func isOffered(_ other: ModelListing, beside listing: ModelListing) -> Bool {
        guard other.id != listing.id else { return false }
        return other.tasks.isEmpty && listing.tasks.isEmpty || other.tasks.contains { listing.tasks.contains($0) }
    }

    /// From the smallest detail to the largest: variant, provider, both, then what is different in the route.
    private static func details(of listing: ModelListing, in group: [ModelListing], tags: [String: ModelTags]) -> [String] {
        let variant = listing.identity.variantLabel ?? ""
        let providers = tags[listing.id]?.providers.map(\.displayName).sorted().joined(separator: ", ") ?? ""
        let route = parts(listing.id)
        let shared = group.dropFirst().reduce(Set(parts(group[0].id))) { $0.intersection(parts($1.id)) }
        return [variant, providers, joined([variant, providers]), joined(route.filter { !shared.contains($0) }), joined(route)]
    }

    private static func parts(_ id: String) -> [String] {
        ModelCatalog.deriveLogicalId(id).split(separator: "/").map { $0.replacingOccurrences(of: "-", with: " ") }
    }

    private static func joined(_ values: [String]) -> String { values.filter { !$0.isEmpty }.joined(separator: " · ") }
}
