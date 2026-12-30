import Foundation

/// NGV's fixed, provider-neutral classification of one catalog entry. Provider tags feed `searchText` only.
struct ModelTags: Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable {
        case model
        case tool
    }

    enum Status: String, Sendable, CaseIterable {
        case newest
        case older
        case deprecated
    }

    enum Capability: String, Sendable, CaseIterable {
        case nativeAudio = "native_audio"
        case startFrame = "start_frame"
        case endFrame = "end_frame"
        case references
        case mask
        case transparency
    }

    enum Resolution: String, Sendable, CaseIterable, Comparable {
        case hd = "720p"
        case fullHD = "1080p"
        case uhd = "4k"

        static func < (lhs: Resolution, rhs: Resolution) -> Bool {
            (allCases.firstIndex(of: lhs) ?? 0) < (allCases.firstIndex(of: rhs) ?? 0)
        }

        /// Reads "720p", "2K" or "1920x1080"; anything below 720 lines has no class.
        init?(token: String) {
            let text = token.lowercased().trimmingCharacters(in: .whitespaces)
            let lines: Int
            if text.hasSuffix("k"), let value = Double(text.dropLast()) {
                lines = value >= 4 ? 2160 : value >= 2 ? 1080 : value >= 1 ? 720 : 0
            } else if text.hasSuffix("p"), let value = Int(text.dropLast()) {
                lines = value
            } else {
                let sides = text.split(separator: "x").compactMap { Int($0) }
                guard sides.count == 2, let shorter = sides.min() else { return nil }
                lines = shorter
            }
            if lines >= 2160 {
                self = .uhd
            } else if lines >= 1080 {
                self = .fullHD
            } else if lines >= 720 {
                self = .hd
            } else {
                return nil
            }
        }
    }

    let useCases: [GenerationTask]
    let providers: [GenerationProvider]
    let tier: ModelTier
    let capabilities: Set<Capability>
    let maxDurationSeconds: Double?
    let maxResolution: Resolution?
    let status: Status
    let kind: Kind
    let knowledge: ModelKnowledgeConfidence
    /// Lowercased name, family, endpoint id, providers and provider tags.
    let searchText: String
}

/// Facets combine with AND; values inside a facet with OR, except capabilities, which must all be present.
struct ModelTagFilter: Sendable, Equatable {
    var providers: Set<GenerationProvider> = []
    var tiers: Set<ModelTier> = []
    var capabilities: Set<ModelTags.Capability> = []
    var minDurationSeconds: Double?
    var minResolution: ModelTags.Resolution?
    var statuses: Set<ModelTags.Status> = []
    var kinds: Set<ModelTags.Kind> = []
    var knowledge: Set<ModelKnowledgeConfidence> = []
    var text = ""

    var isEmpty: Bool { self == ModelTagFilter() }

    func matches(_ tags: ModelTags) -> Bool {
        if !providers.isEmpty, providers.isDisjoint(with: tags.providers) { return false }
        if !tiers.isEmpty, !tiers.contains(tags.tier) { return false }
        if !capabilities.isSubset(of: tags.capabilities) { return false }
        if let minDurationSeconds, (tags.maxDurationSeconds ?? 0) < minDurationSeconds { return false }
        if let minResolution {
            guard let resolution = tags.maxResolution, resolution >= minResolution else { return false }
        }
        if !statuses.isEmpty, !statuses.contains(tags.status) { return false }
        if !kinds.isEmpty, !kinds.contains(tags.kind) { return false }
        if !knowledge.isEmpty, !knowledge.contains(tags.knowledge) { return false }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { tags.searchText.contains($0) }
    }
}

enum ModelTagDeriver {
    /// Use cases that transform existing media; their endpoints need no prompt to count as models.
    static let transformTasks: Set<GenerationTask> = [
        .imageUpscale, .videoUpscale, .videoLipSync, .voiceChange, .stemSeparation,
    ]
    private static let utilityWords: Set<String> = [
        "rembg", "birefnet", "matting", "segment", "segmentation", "sam", "sam2", "depth", "colorize",
        "colorization", "interpolate", "interpolation", "rife", "faceswap", "deblur", "denoise", "restore",
        "restoration",
    ]
    private static let utilityPhrases = ["background-removal", "remove-background", "face-swap", "bg-remove"]

    /// A tool serves a generative use case without a prompt, or is an unknown family named like a utility.
    static func kind(of listing: ModelListing) -> ModelTags.Kind {
        guard listing.tasks.contains(where: { !transformTasks.contains($0) }) else { return .model }
        if listing.promptInput == false { return .tool }
        if !listing.isRecognizedFamily, isUtility(id: listing.id, category: listing.metadata.category) { return .tool }
        return .model
    }

    static func isRetired(_ metadata: ModelEndpointMetadata, now: Date) -> Bool {
        metadata.status == .deprecated || (metadata.retiresAt.map { $0 <= now } ?? false)
    }

    static func capabilities(entry: CatalogEntry, coverage: ModelCapabilityCoverage) -> Set<ModelTags.Capability> {
        var result = Set<ModelTags.Capability>()
        if coverage.supportsNativeAudio { result.insert(.nativeAudio) }
        if coverage.supportsStartFrame { result.insert(.startFrame) }
        if coverage.supportsEndFrame { result.insert(.endFrame) }
        if coverage.maxReferenceImages + coverage.maxReferenceVideos + coverage.maxReferenceAudios > 0 {
            result.insert(.references)
        }
        if case .image(let caps) = entry.uiCapabilities {
            if caps.supportsMask { result.insert(.mask) }
            if caps.backgrounds?.contains("transparent") == true { result.insert(.transparency) }
        }
        return result
    }

    static func maxDurationSeconds(coverage: ModelCapabilityCoverage) -> Double? {
        (coverage.durationValues + [coverage.durationRange?.upperBound].compactMap { $0 }).max()
    }

    static func unitPrice(entry: CatalogEntry) -> Double? {
        let values: [Double]
        switch entry.kind {
        case .video: values = Array((entry.creditsPerSecond ?? [:]).values)
        case .image: values = Array((entry.creditsPerImage ?? [:]).values)
        case .upscale: values = entry.creditsPerSecondUpscale.map { [$0] } ?? []
        case .audio: values = []
        }
        return values.filter { $0.isFinite && $0 >= 0 }.min()
    }

    static func tags(
        for listing: ModelListing,
        providers: [GenerationProvider],
        isNewest: Bool,
        now: Date
    ) -> ModelTags {
        let status: ModelTags.Status = isRetired(listing.metadata, now: now) ? .deprecated
            : isNewest ? .newest : .older
        let searchable = [listing.displayName, listing.identity.familyName, listing.identity.familyKey, listing.id]
            + providers.map(\.displayName) + listing.metadata.providerTags
        return ModelTags(
            useCases: listing.tasks,
            providers: providers,
            tier: listing.identity.tier,
            capabilities: listing.capabilities,
            maxDurationSeconds: listing.maxDurationSeconds,
            maxResolution: listing.maxResolution,
            status: status,
            kind: kind(of: listing),
            knowledge: listing.card?.confidence ?? .unrated,
            searchText: searchable.joined(separator: " ").lowercased()
        )
    }

    private static func isUtility(id: String, category: String?) -> Bool {
        let text = (id + " " + (category ?? "")).lowercased()
        if utilityPhrases.contains(where: { text.contains($0) }) { return true }
        let words = text.split(whereSeparator: { " /-_.".contains($0) }).map(String.init)
        return words.contains { utilityWords.contains($0) }
    }
}

/// Listings, tags and runnability for one catalog revision; built once and shared by Settings and the agent.
struct ModelCatalogIndex: Sendable {
    let overview: ModelOverview
    let runnableIDs: Set<String>
    let tags: [String: ModelTags]
    /// The next moment a listed model retires and the index stops being true.
    let nextRetirement: Date?
    private let byID: [String: ModelListing]
    private let uniqueNames: [String: String]

    static let empty = ModelCatalogIndex(overview: .empty, runnableIDs: [], providers: [:], now: Date())

    init(overview: ModelOverview, runnableIDs: Set<String>, providers: [String: [GenerationProvider]], now: Date) {
        self.overview = overview
        self.runnableIDs = runnableIDs
        nextRetirement = overview.listings.compactMap(\.metadata.retiresAt).filter { $0 > now }.min()
        let newest = ModelShortlist.newestGenerationIDs(in: overview.listings.flatMap { listing in
            listing.tasks.map { listing.candidate(for: $0) }
        })
        var tags: [String: ModelTags] = [:]
        var byID: [String: ModelListing] = [:]
        for listing in overview.listings {
            byID[listing.id] = listing
            tags[listing.id] = ModelTagDeriver.tags(
                for: listing,
                providers: providers[listing.id] ?? [],
                isNewest: newest.contains(listing.id) || listing.isWorldModel,
                now: now
            )
        }
        self.tags = tags
        self.byID = byID
        uniqueNames = ModelUniqueNames.build(overview.listings, tags: tags)
    }

    func isOutdated(at date: Date) -> Bool { nextRetirement.map { $0 <= date } ?? false }

    func listing(_ id: String) -> ModelListing? { byID[id] }

    /// The model's name with the detail that tells it apart from the models it is offered beside.
    func uniqueName(_ id: String) -> String? { uniqueNames[id] }

    func listings(serving task: GenerationTask) -> [ModelListing] {
        overview.listings.filter { $0.tasks.contains(task) }
    }

    func isRunnable(_ id: String) -> Bool { runnableIDs.contains(id) }
}
