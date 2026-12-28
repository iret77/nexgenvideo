import Foundation

/// A versioned GPT Image endpoint on fal, read from its id so new versions need no app update.
struct GPTImageEndpoint: Sendable, Equatable {
    let version: [Int]
    let tier: String?
    let isEdit: Bool

    init?(_ id: String) {
        let parts = id.lowercased().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (2...4).contains(parts.count), parts[0] == "openai" || parts[0] == "fal-ai",
              parts[1].hasPrefix("gpt-image-") else { return nil }
        let operation = parts.count == 2 ? "text-to-image" : parts[parts.count - 1]
        guard operation == "edit" || operation == "text-to-image" else { return nil }
        let numbers = parts[1].dropFirst("gpt-image-".count)
            .split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        let version = numbers.compactMap { $0 }
        guard version.count == numbers.count, !version.lexicographicallyPrecedes([2, 5]) else { return nil }
        self.version = version
        tier = parts.count == 4 ? parts[2] : nil
        isEdit = operation == "edit"
    }

    /// The fixed price table covers exactly this version; every other one is priced by fal.
    var hasVerifiedPrices: Bool { version == [2, 5] }

    /// The curated Flare route has a verified price; once fal drops it, the newest standard route takes over.
    static func defaultModelID(edit: Bool, available: [String]) -> String? {
        let curated = "fal-ai/gpt-image-2.5/flare/" + (edit ? "edit" : "text-to-image")
        if available.contains(curated) { return curated }
        return available
            .compactMap { id in GPTImageEndpoint(id).map { (id: id, endpoint: $0) } }
            .filter { [nil, "flare"].contains($0.endpoint.tier) && $0.endpoint.isEdit == edit }
            .max { $0.endpoint.version.lexicographicallyPrecedes($1.endpoint.version) }?.id
    }

    static let customSize = ImageCustomSizeCaps(
        dimensionMultiple: 16,
        maxEdge: 3_840,
        minPixels: 655_360,
        maxPixels: 8_294_400,
        minAspectRatio: 1.0 / 3.0,
        maxAspectRatio: 3.0
    )
    static let aspectRatios = ["1:1", "16:9", "9:16", "4:3", "3:4", "3:2", "2:3", "auto"]
    // fal's schema requires multiples of 16, hence 1088 instead of 1080.
    static let resolutions = [
        "auto", "1024x768", "768x1024", "1024x1024", "1024x1536", "1536x1024",
        "1920x1088", "1088x1920", "2560x1440", "1440x2560", "3840x2160", "2160x3840",
    ]
}
