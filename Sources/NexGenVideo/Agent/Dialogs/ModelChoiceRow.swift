import Foundation

struct ModelChoiceRow: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    let family: String
    let reason: String?
    let strength: String?
    let price: String
    let recommended: Bool

    var subtitle: String {
        [recommended ? String(localized: "Recommended") : nil, reason, strength, price]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func matches(_ search: String) -> Bool {
        let terms = search.split(whereSeparator: \.isWhitespace)
        let text = [title, family, strength ?? ""].joined(separator: " ")
        return terms.allSatisfy { text.localizedStandardContains(String($0)) }
    }

    static func price(_ listing: ModelListing?) -> String {
        guard let listing, let price = listing.unitPrice, price.isFinite, price >= 0 else {
            return String(localized: "Price unknown")
        }
        let amount = price.formatted(.number.precision(.significantDigits(1...6)))
        switch listing.kind {
        case .image: return String(localized: "from \(amount) credits per image")
        case .video, .upscale: return String(localized: "from \(amount) credits per second")
        case .audio: return String(localized: "Price unknown")
        }
    }
}
