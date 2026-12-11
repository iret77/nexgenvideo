import Foundation

enum ModelKnowledgeConfidence: String, Codable, Sendable, CaseIterable {
    case verified
    case researched
    case unrated

    /// Higher is stronger evidence: the owner's verified rating outranks vendor research, which outranks none.
    var strength: Int {
        switch self {
        case .verified: 2
        case .researched: 1
        case .unrated: 0
        }
    }
}

enum ModelKnowledgeTag {
    static let nativeAudio = "native-audio"
    static let references = "references"
    static let firstLastFrame = "first-last-frame"
    static let longDuration = "long-duration"
    static let highResolution = "high-resolution"
    static let transparency = "transparency"
    static let maskEdit = "mask-edit"
    static let identity = "identity"
    static let precision = "precision"
    static let fastIteration = "fast-iteration"
    static let textRendering = "text-rendering"
    static let photoreal = "photoreal"
    static let stylized = "stylized"
    static let styleReference = "style-reference"
    static let layoutControl = "layout-control"
    static let multiTurnEdit = "multi-turn-edit"

    /// The fixed vocabulary in schema order; the bundled seed must declare exactly these.
    static let all = [
        nativeAudio, references, firstLastFrame, longDuration, highResolution, transparency, maskEdit, identity,
        precision, fastIteration, textRendering, photoreal, stylized, styleReference, layoutControl, multiTurnEdit,
    ]
}

struct ModelFamilyCard: Codable, Sendable, Equatable {
    let familyKey: String
    /// `nil` covers every generation of the family.
    let generation: String?
    /// Exact `ModelIdentity.variantLabel` (`nil` = base model) when `allVariants` is false.
    let variant: String?
    let allVariants: Bool
    /// `nil` covers every medium; otherwise only listings serving a task of that medium.
    let modality: GenerationTask.Medium?
    let strengths: [String]
    let weaknesses: [String]
    let bestFor: String?
    let tags: [String]
    /// `"owner"` or an official vendor `https://` page.
    let source: String?
    let confidence: ModelKnowledgeConfidence
    /// The older generation whose card this is, when the model has no card of its own; never read from a seed.
    var inheritedFromGeneration: String? = nil

    private enum CodingKeys: String, CodingKey {
        case familyKey, generation, variant, allVariants, modality, strengths, weaknesses, bestFor, tags, source
        case confidence
    }

    init(
        familyKey: String,
        generation: String? = nil,
        variant: String? = nil,
        allVariants: Bool = true,
        modality: GenerationTask.Medium? = nil,
        strengths: [String] = [],
        weaknesses: [String] = [],
        bestFor: String? = nil,
        tags: [String] = [],
        source: String? = nil,
        confidence: ModelKnowledgeConfidence = .unrated
    ) {
        self.familyKey = familyKey
        self.generation = generation
        self.variant = variant
        self.allVariants = allVariants
        self.modality = modality
        self.strengths = strengths
        self.weaknesses = weaknesses
        self.bestFor = bestFor
        self.tags = tags
        self.source = source
        self.confidence = confidence
    }

    var hasClaims: Bool {
        !strengths.isEmpty || !weaknesses.isEmpty || bestFor != nil || !tags.isEmpty
    }

    var specificity: Int { (generation == nil ? 0 : 4) + (allVariants ? 0 : 2) + (modality == nil ? 0 : 1) }

    var isInherited: Bool { inheritedFromGeneration != nil }

    /// `media` are the media of the tasks the listing serves.
    func matches(_ identity: ModelIdentity, media: Set<GenerationTask.Medium>) -> Bool {
        guard identity.familyKey == familyKey, modality.map(media.contains) ?? true else { return false }
        if let generation {
            guard let identityGeneration = identity.generation,
                  Self.sameGeneration(generation, identityGeneration) else { return false }
        }
        return allVariants || variant == identity.variantLabel
    }

    /// An evidenced card of an older generation in the same family line and variant scope.
    func isInheritable(by identity: ModelIdentity, media: Set<GenerationTask.Medium>) -> Bool {
        guard hasClaims, identity.familyKey == familyKey, modality.map(media.contains) ?? true, let generation,
              let identityGeneration = identity.generation,
              let own = ModelGenerationKey(generation), let newer = ModelGenerationKey(identityGeneration),
              own < newer, Self.sameLine(generation, identityGeneration) else { return false }
        return allVariants || variant == identity.variantLabel
    }

    /// "2.0" equals "2", but "2.5 Turbo" and "O3" stay distinct from "2.5" and "3".
    static func sameGeneration(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = ModelGenerationKey(lhs), let right = ModelGenerationKey(rhs), left == right else {
            return false
        }
        return sameLine(lhs, rhs)
    }

    /// "2.5 Turbo" and "2.6 Turbo" are one release line; "2.6" and "O3" are not.
    static func sameLine(_ lhs: String, _ rhs: String) -> Bool {
        lhs.lowercased().filter(\.isLetter) == rhs.lowercased().filter(\.isLetter)
    }
}

enum ModelKnowledgeError: Error, Equatable {
    case resourceNotFound
    case invalid(String)
}

struct ModelKnowledgeSeed: Codable, Sendable, Equatable {
    static let schemaVersion = "model-knowledge/v1"

    let schema: String
    let observedAt: String
    let identity: ModelIdentityAliasTable
    let tagVocabulary: [String]
    let cards: [ModelFamilyCard]
    /// Active endpoints the provider's listing omits; discovery must look them up directly.
    let unlistedEndpointIDs: [String]

    static func decode(_ data: Data) throws -> ModelKnowledgeSeed {
        let seed = try JSONDecoder().decode(ModelKnowledgeSeed.self, from: data)
        try seed.validate()
        return seed
    }

    func validate() throws {
        guard schema == Self.schemaVersion else { throw ModelKnowledgeError.invalid("schema") }
        guard Self.isISODate(observedAt) else { throw ModelKnowledgeError.invalid("observed_at") }

        try Self.requireTokens(identity.hostingSegments, "hosting_segments")
        try Self.requireTokens(identity.vendorSegments, "vendor_segments")
        try Self.requireTokens(identity.tierMarkers.map(\.token), "tier_markers")
        try Self.requireTokens(identity.variantTokens, "variant_tokens")
        try Self.requireTokens(identity.labels.map(\.token), "labels")
        guard identity.labels.allSatisfy({ !$0.label.isEmpty }) else { throw ModelKnowledgeError.invalid("labels") }

        var familyKeys = Set<String>()
        var patterns = Set<String>()
        for family in identity.families {
            guard !family.key.isEmpty, !family.name.isEmpty, familyKeys.insert(family.key).inserted else {
                throw ModelKnowledgeError.invalid("family_key")
            }
            guard !family.patterns.isEmpty else { throw ModelKnowledgeError.invalid("family_patterns") }
            for pattern in family.patterns {
                guard Self.isValidPattern(pattern), patterns.insert(pattern).inserted else {
                    throw ModelKnowledgeError.invalid("family_pattern")
                }
            }
            try Self.requireTokens((family.tierMarkers ?? []).map(\.token), "family_tier_markers")
            try Self.requireTokens(family.variantTokens ?? [], "family_variant_tokens")
            try Self.requireTokens(family.generationSuffixes ?? [], "generation_suffixes")
        }
        let aliases = identity.endpointAliases ?? []
        try Self.requireTokens(aliases.map(\.endpoint), "endpoint_aliases")
        guard aliases.allSatisfy({ alias in
            alias.endpoint.contains("/") && familyKeys.contains(alias.family)
                && (alias.generation.map { ModelGenerationKey($0) != nil } ?? true)
        }) else { throw ModelKnowledgeError.invalid("endpoint_aliases") }

        try Self.requireTokens(tagVocabulary, "tag_vocabulary")
        let vocabulary = Set(tagVocabulary)
        var scopes = Set<String>()
        for card in cards {
            guard familyKeys.contains(card.familyKey) else { throw ModelKnowledgeError.invalid("card_family") }
            guard !(card.allVariants && card.variant != nil),
                  card.generation.map({ ModelGenerationKey($0) != nil }) ?? true else {
                throw ModelKnowledgeError.invalid("card_scope")
            }
            let scope = [
                card.familyKey, card.generation ?? "*", card.allVariants ? "*" : card.variant ?? "",
                card.modality?.rawValue ?? "*",
            ].joined(separator: "|")
            guard scopes.insert(scope).inserted else { throw ModelKnowledgeError.invalid("duplicate_card") }
            guard Set(card.tags).count == card.tags.count, card.tags.allSatisfy({ vocabulary.contains($0) }) else {
                throw ModelKnowledgeError.invalid("card_tags")
            }
            switch card.confidence {
            case .unrated:
                guard !card.hasClaims, card.source == nil else { throw ModelKnowledgeError.invalid("unrated_claims") }
            case .verified, .researched:
                guard card.hasClaims, let source = card.source, source == "owner" || source.hasPrefix("https://") else {
                    throw ModelKnowledgeError.invalid("card_source")
                }
            }
        }

        guard Set(unlistedEndpointIDs).count == unlistedEndpointIDs.count,
              unlistedEndpointIDs.allSatisfy({ id in
                  id == id.lowercased() && id.contains("/") && !id.contains(where: { $0.isWhitespace })
              }) else { throw ModelKnowledgeError.invalid("unlisted_endpoints") }
    }

    private static func requireTokens(_ tokens: [String], _ field: String) throws {
        guard Set(tokens).count == tokens.count,
              tokens.allSatisfy({ !$0.isEmpty && $0 == $0.lowercased() }) else {
            throw ModelKnowledgeError.invalid(field)
        }
    }

    private static func isValidPattern(_ pattern: String) -> Bool {
        guard !pattern.isEmpty, pattern == pattern.lowercased() else { return false }
        let parts = pattern.components(separatedBy: ModelIdentityParser.versionPlaceholder)
        guard parts.count <= 2 else { return false }
        let literal = parts.joined()
        return !literal.contains("{") && !literal.contains("}")
    }

    private static func isISODate(_ value: String) -> Bool {
        let components = value.split(separator: "-", omittingEmptySubsequences: false)
        guard components.count == 3,
              components[0].count == 4,
              components[1].count == 2,
              components[2].count == 2,
              let year = Int(components[0]),
              let month = Int(components[1]),
              let day = Int(components[2]) else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        if let utc = TimeZone(secondsFromGMT: 0) { calendar.timeZone = utc }
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return false
        }
        let resolved = calendar.dateComponents([.year, .month, .day], from: date)
        return resolved.year == year && resolved.month == month && resolved.day == day
    }
}

enum BundledModelKnowledge {
    static func load() throws -> ModelKnowledgeSeed {
        guard let url = AppResourceLocator.url(
            forResource: "model-knowledge-v1",
            withExtension: "json",
            subdirectory: "ModelKnowledge"
        ) else { throw ModelKnowledgeError.resourceNotFound }
        return try ModelKnowledgeSeed.decode(Data(contentsOf: url))
    }
}

struct ModelKnowledge: Sendable {
    let seed: ModelKnowledgeSeed
    let parser: ModelIdentityParser

    init(seed: ModelKnowledgeSeed) {
        self.seed = seed
        parser = ModelIdentityParser(table: seed.identity)
    }

    static func bundled() throws -> ModelKnowledge {
        try ModelKnowledge(seed: BundledModelKnowledge.load())
    }

    func identity(endpointID: String, displayName: String? = nil, groupKey: String? = nil) -> ModelIdentity {
        parser.identity(endpointID: endpointID, displayName: displayName, groupKey: groupKey)
    }

    /// Most specific card of the model's own generation, else the newest evidenced card of an older generation of
    /// the same variant, marked inherited, else the family-wide card; seed order breaks ties. A generation counts as
    /// rated itself only with evidence at least as strong as its line's: an owner-verified card of an older generation
    /// outranks vendor research of the newer one and is returned marked inherited. `media` are the media of the tasks
    /// the listing serves, so an image card never describes a video endpoint of the same family.
    func card(for identity: ModelIdentity, media: Set<GenerationTask.Medium>) -> ModelFamilyCard? {
        var best: ModelFamilyCard?
        for card in seed.cards where card.matches(identity, media: media) {
            if let current = best, card.specificity <= current.specificity { continue }
            best = card
        }
        let inherited = inheritedCard(for: identity, media: media)
        guard let own = best, own.generation != nil else { return inherited ?? best }
        if let inherited, inherited.confidence.strength > own.confidence.strength { return inherited }
        return own
    }

    private func inheritedCard(for identity: ModelIdentity, media: Set<GenerationTask.Medium>) -> ModelFamilyCard? {
        var best: (card: ModelFamilyCard, key: ModelGenerationKey)?
        for card in seed.cards where card.isInheritable(by: identity, media: media) {
            guard let generation = card.generation, let key = ModelGenerationKey(generation) else { continue }
            if let current = best,
               key < current.key || (key == current.key && card.specificity <= current.card.specificity) { continue }
            best = (card, key)
        }
        guard var inherited = best?.card else { return nil }
        inherited.inheritedFromGeneration = inherited.generation
        return inherited
    }
}
