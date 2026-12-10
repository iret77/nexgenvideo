import Foundation

enum ModelEndpointStatus: String, Codable, Sendable {
    case active
    case deprecated
}

/// What an endpoint's schema accepts; an empty list or `nil` range means the schema declares no limit.
struct ModelCapabilityCoverage: Sendable, Equatable {
    var supportsStartFrame: Bool
    var supportsEndFrame: Bool
    var maxReferenceImages: Int
    var maxReferenceVideos: Int
    var maxReferenceAudios: Int
    var maxTotalReferences: Int?
    var durationValues: [Double]
    var durationRange: ClosedRange<Double>?
    var aspectRatios: [String]
    var resolutions: [String]
    var supportsNativeAudio: Bool

    init(
        supportsStartFrame: Bool = false,
        supportsEndFrame: Bool = false,
        maxReferenceImages: Int = 0,
        maxReferenceVideos: Int = 0,
        maxReferenceAudios: Int = 0,
        maxTotalReferences: Int? = nil,
        durationValues: [Double] = [],
        durationRange: ClosedRange<Double>? = nil,
        aspectRatios: [String] = [],
        resolutions: [String] = [],
        supportsNativeAudio: Bool = false
    ) {
        self.supportsStartFrame = supportsStartFrame
        self.supportsEndFrame = supportsEndFrame
        self.maxReferenceImages = maxReferenceImages
        self.maxReferenceVideos = maxReferenceVideos
        self.maxReferenceAudios = maxReferenceAudios
        self.maxTotalReferences = maxTotalReferences
        self.durationValues = durationValues
        self.durationRange = durationRange
        self.aspectRatios = aspectRatios
        self.resolutions = resolutions
        self.supportsNativeAudio = supportsNativeAudio
    }
}

struct ModelRequirements: Sendable, Equatable {
    var startFrame: Bool
    var endFrame: Bool
    var referenceImages: Int
    var referenceVideos: Int
    var referenceAudios: Int
    var durationSeconds: Double?
    var aspectRatio: String?
    var resolution: String?
    var nativeAudio: Bool
    /// `ModelKnowledgeTag` values the shot asks for beyond its hard inputs.
    var tags: Set<String>

    init(
        startFrame: Bool = false,
        endFrame: Bool = false,
        referenceImages: Int = 0,
        referenceVideos: Int = 0,
        referenceAudios: Int = 0,
        durationSeconds: Double? = nil,
        aspectRatio: String? = nil,
        resolution: String? = nil,
        nativeAudio: Bool = false,
        tags: Set<String> = []
    ) {
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.referenceImages = referenceImages
        self.referenceVideos = referenceVideos
        self.referenceAudios = referenceAudios
        self.durationSeconds = durationSeconds
        self.aspectRatio = aspectRatio
        self.resolution = resolution
        self.nativeAudio = nativeAudio
        self.tags = tags
    }

    var totalReferences: Int { referenceImages + referenceVideos + referenceAudios }

    var effectiveTags: Set<String> {
        var result = tags
        if nativeAudio { result.insert(ModelKnowledgeTag.nativeAudio) }
        if totalReferences > 0 { result.insert(ModelKnowledgeTag.references) }
        if endFrame { result.insert(ModelKnowledgeTag.firstLastFrame) }
        return result
    }
}

struct ModelShortlistCandidate: Sendable, Equatable {
    let id: String
    let identity: ModelIdentity
    let task: GenerationTask
    let status: ModelEndpointStatus
    let isEnabled: Bool
    let coverage: ModelCapabilityCoverage
    let card: ModelFamilyCard?
    let releaseDate: Date?
    /// Comparable unit price for this task; `nil` when unknown.
    let price: Double?

    init(
        id: String,
        identity: ModelIdentity,
        task: GenerationTask,
        status: ModelEndpointStatus = .active,
        isEnabled: Bool = true,
        coverage: ModelCapabilityCoverage = ModelCapabilityCoverage(),
        card: ModelFamilyCard? = nil,
        releaseDate: Date? = nil,
        price: Double? = nil
    ) {
        self.id = id
        self.identity = identity
        self.task = task
        self.status = status
        self.isEnabled = isEnabled
        self.coverage = coverage
        self.card = card
        self.releaseDate = releaseDate
        self.price = price
    }

    var knowledgeConfidence: ModelKnowledgeConfidence { card?.confidence ?? .unrated }
}

enum ModelShortlistReason: String, Codable, Sendable {
    case tierMatch = "tier_match"
    case tierNear = "tier_near"
    case tierFar = "tier_far"
    case tierUnspecified = "tier_unspecified"
    case cardFit = "card_fit"
    case noCardFit = "no_card_fit"
    case newestGeneration = "newest_generation"
    case olderGeneration = "older_generation"
    case verifiedKnowledge = "verified_knowledge"
    case researchedKnowledge = "researched_knowledge"
    case unratedKnowledge = "unrated_knowledge"
    case priceKnown = "price_known"
    case priceUnknown = "price_unknown"
}

enum ModelShortlistExclusion: String, Codable, Sendable {
    case disabled
    case deprecated
    case startFrameUnsupported = "start_frame_unsupported"
    case endFrameUnsupported = "end_frame_unsupported"
    case tooManyReferenceImages = "too_many_reference_images"
    case tooManyReferenceVideos = "too_many_reference_videos"
    case tooManyReferenceAudios = "too_many_reference_audios"
    case tooManyReferences = "too_many_references"
    case durationUnsupported = "duration_unsupported"
    case aspectRatioUnsupported = "aspect_ratio_unsupported"
    case resolutionUnsupported = "resolution_unsupported"
    case nativeAudioUnsupported = "native_audio_unsupported"
}

/// How eligible candidates are ordered after the hard filters; price and endpoint id only break ties.
enum ModelShortlistOrder: Sendable {
    /// A request: tier fit, card fit, newest generation, evidenced knowledge.
    case requestFit
    /// A setup without a request: tier fit, evidenced knowledge, card fit, newest generation.
    case evidenceFirst
}

/// Order: hard filters, then `ModelShortlistOrder`, price, endpoint id.
struct ModelShortlist: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let candidate: ModelShortlistCandidate
        let reasons: [ModelShortlistReason]
        let matchedTags: [String]
        let isNewestGeneration: Bool
    }

    struct Excluded: Sendable, Equatable {
        let candidateID: String
        let reasons: [ModelShortlistExclusion]
    }

    let task: GenerationTask
    let entries: [Entry]
    let excluded: [Excluded]

    var rankedIDs: [String] { entries.map { $0.candidate.id } }

    private static let durationTolerance = 0.001

    private struct Scored {
        let candidate: ModelShortlistCandidate
        let tierDistance: Int
        let matchedTags: [String]
        let isNewest: Bool
        let knowledgeRank: Int
        let price: Double?
    }

    private struct FamilyTask: Hashable {
        let familyKey: String
        let task: GenerationTask
    }

    static func rank(
        task: GenerationTask,
        requirements: ModelRequirements,
        candidates: [ModelShortlistCandidate],
        profileTier: ModelTier?,
        order: ModelShortlistOrder = .requestFit
    ) -> ModelShortlist {
        var eligible: [ModelShortlistCandidate] = []
        var excluded: [Excluded] = []
        for candidate in candidates where candidate.task == task {
            let reasons = exclusions(of: candidate, for: requirements)
            if reasons.isEmpty {
                eligible.append(candidate)
            } else {
                excluded.append(Excluded(candidateID: candidate.id, reasons: reasons))
            }
        }

        let newest = newestGenerationIDs(in: eligible)
        let wanted = requirements.effectiveTags
        let scored = eligible.map { candidate in
            Scored(
                candidate: candidate,
                tierDistance: profileTier.map { abs($0.rank - candidate.identity.tier.rank) } ?? 0,
                matchedTags: (candidate.card?.tags ?? []).filter { wanted.contains($0) },
                isNewest: newest.contains(candidate.id),
                knowledgeRank: knowledgeRank(candidate.knowledgeConfidence),
                price: candidate.price.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            )
        }
        let entries = scored.sorted { precedes($0, $1, order: order) }.map { item in
            Entry(
                candidate: item.candidate,
                reasons: reasons(for: item, profileTier: profileTier),
                matchedTags: item.matchedTags,
                isNewestGeneration: item.isNewest
            )
        }
        return ModelShortlist(
            task: task,
            entries: entries,
            excluded: excluded.sorted { $0.candidateID < $1.candidateID }
        )
    }

    /// Active ids of the newest generation per family and task; unversioned ids count when released no earlier.
    static func newestGenerationIDs(in candidates: [ModelShortlistCandidate]) -> Set<String> {
        var groups: [FamilyTask: [ModelShortlistCandidate]] = [:]
        for candidate in candidates where candidate.status == .active {
            groups[FamilyTask(familyKey: candidate.identity.familyKey, task: candidate.task), default: []]
                .append(candidate)
        }
        var result = Set<String>()
        for members in groups.values {
            guard let newestKey = members.compactMap({ $0.identity.generationKey }).max() else {
                result.formUnion(members.map { $0.id })
                continue
            }
            let newestMembers = members.filter { $0.identity.generationKey == newestKey }
            result.formUnion(newestMembers.map { $0.id })
            guard let earliestNewest = newestMembers.compactMap({ $0.releaseDate }).min() else { continue }
            for member in members where member.identity.generationKey == nil {
                if let released = member.releaseDate, released >= earliestNewest { result.insert(member.id) }
            }
        }
        return result
    }

    private static func exclusions(
        of candidate: ModelShortlistCandidate,
        for requirements: ModelRequirements
    ) -> [ModelShortlistExclusion] {
        let coverage = candidate.coverage
        var reasons: [ModelShortlistExclusion] = []
        if !candidate.isEnabled { reasons.append(.disabled) }
        if candidate.status != .active { reasons.append(.deprecated) }
        if requirements.startFrame, !coverage.supportsStartFrame { reasons.append(.startFrameUnsupported) }
        if requirements.endFrame, !coverage.supportsEndFrame { reasons.append(.endFrameUnsupported) }
        if requirements.referenceImages > coverage.maxReferenceImages { reasons.append(.tooManyReferenceImages) }
        if requirements.referenceVideos > coverage.maxReferenceVideos { reasons.append(.tooManyReferenceVideos) }
        if requirements.referenceAudios > coverage.maxReferenceAudios { reasons.append(.tooManyReferenceAudios) }
        if let limit = coverage.maxTotalReferences, requirements.totalReferences > limit {
            reasons.append(.tooManyReferences)
        }
        if let duration = requirements.durationSeconds, !covers(duration: duration, coverage) {
            reasons.append(.durationUnsupported)
        }
        if let aspectRatio = requirements.aspectRatio, !coverage.aspectRatios.isEmpty,
           !coverage.aspectRatios.contains(aspectRatio) {
            reasons.append(.aspectRatioUnsupported)
        }
        if let resolution = requirements.resolution, !coverage.resolutions.isEmpty,
           !coverage.resolutions.contains(resolution) {
            reasons.append(.resolutionUnsupported)
        }
        if requirements.nativeAudio, !coverage.supportsNativeAudio { reasons.append(.nativeAudioUnsupported) }
        return reasons
    }

    private static func covers(duration: Double, _ coverage: ModelCapabilityCoverage) -> Bool {
        if coverage.durationValues.isEmpty, coverage.durationRange == nil { return true }
        if coverage.durationValues.contains(where: { abs($0 - duration) <= durationTolerance }) { return true }
        guard let range = coverage.durationRange else { return false }
        return duration >= range.lowerBound - durationTolerance && duration <= range.upperBound + durationTolerance
    }

    private static func knowledgeRank(_ confidence: ModelKnowledgeConfidence) -> Int {
        switch confidence {
        case .verified: 0
        case .researched: 1
        case .unrated: 2
        }
    }

    private static func precedes(_ lhs: Scored, _ rhs: Scored, order: ModelShortlistOrder) -> Bool {
        if lhs.tierDistance != rhs.tierDistance { return lhs.tierDistance < rhs.tierDistance }
        if order == .evidenceFirst, lhs.knowledgeRank != rhs.knowledgeRank { return lhs.knowledgeRank < rhs.knowledgeRank }
        if lhs.matchedTags.count != rhs.matchedTags.count { return lhs.matchedTags.count > rhs.matchedTags.count }
        if lhs.isNewest != rhs.isNewest { return lhs.isNewest }
        if lhs.knowledgeRank != rhs.knowledgeRank { return lhs.knowledgeRank < rhs.knowledgeRank }
        switch (lhs.price, rhs.price) {
        case let (left?, right?) where left != right: return left < right
        case (.some, .none): return true
        case (.none, .some): return false
        default: break
        }
        return lhs.candidate.id < rhs.candidate.id
    }

    private static func reasons(for item: Scored, profileTier: ModelTier?) -> [ModelShortlistReason] {
        let tier: ModelShortlistReason
        if profileTier == nil {
            tier = .tierUnspecified
        } else {
            switch item.tierDistance {
            case 0: tier = .tierMatch
            case 1: tier = .tierNear
            default: tier = .tierFar
            }
        }
        let knowledge: ModelShortlistReason
        switch item.candidate.knowledgeConfidence {
        case .verified: knowledge = .verifiedKnowledge
        case .researched: knowledge = .researchedKnowledge
        case .unrated: knowledge = .unratedKnowledge
        }
        return [
            tier,
            item.matchedTags.isEmpty ? .noCardFit : .cardFit,
            item.isNewest ? .newestGeneration : .olderGeneration,
            knowledge,
            item.price == nil ? .priceUnknown : .priceKnown,
        ]
    }
}
