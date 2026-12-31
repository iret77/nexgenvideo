import Foundation
import Testing

@testable import NexGenVideo

private func replacing(
    _ seed: ModelKnowledgeSeed,
    identity: ModelIdentityAliasTable? = nil,
    cards: [ModelFamilyCard]? = nil,
    unlistedEndpointIDs: [String]? = nil
) -> ModelKnowledgeSeed {
    ModelKnowledgeSeed(
        schema: seed.schema,
        observedAt: seed.observedAt,
        identity: identity ?? seed.identity,
        tagVocabulary: seed.tagVocabulary,
        cards: cards ?? seed.cards,
        unlistedEndpointIDs: unlistedEndpointIDs ?? seed.unlistedEndpointIDs
    )
}

private func replacingFamilies(_ seed: ModelKnowledgeSeed, _ families: [ModelFamilyAlias]) -> ModelKnowledgeSeed {
    let table = seed.identity
    return replacing(seed, identity: ModelIdentityAliasTable(
        hostingSegments: table.hostingSegments,
        vendorSegments: table.vendorSegments,
        tierMarkers: table.tierMarkers,
        variantTokens: table.variantTokens,
        labels: table.labels,
        families: families
    ))
}

@Suite("Model knowledge seed")
struct ModelKnowledgeSeedTests {
    @Test("the bundled seed loads and validates")
    func bundledSeed() throws {
        let seed = try BundledModelKnowledge.load()
        #expect(seed.schema == "model-knowledge/v1")
        #expect(seed.observedAt == "2026-12-21")
        #expect(seed.identity.families.count == 41)
        #expect(seed.cards.filter { $0.confidence == .verified }.count == 3)
        #expect(seed.cards.filter { $0.confidence == .researched }.count == 28)
    }

    @Test("unlisted endpoints are exactly the active ids the fal listing omits")
    func unlistedEndpoints() throws {
        let seed = try BundledModelKnowledge.load()
        #expect(seed.unlistedEndpointIDs.count == 7)
        #expect(Set(seed.unlistedEndpointIDs) == [
            "bytedance/seedance-2.0/text-to-video",
            "bytedance/seedance-2.0/image-to-video",
            "bytedance/seedance-2.0/reference-to-video",
            "bytedance/seedance-2.5/text-to-video",
            "bytedance/seedance-2.5/image-to-video",
            "bytedance/seedance-2.5/reference-to-video",
            "fal-ai/topaz/upscale/video",
        ])
    }

    @Test("every alias family has exactly one family-wide card")
    func familyWideCards() throws {
        let seed = try BundledModelKnowledge.load()
        for family in seed.identity.families {
            let wide = seed.cards.filter {
                $0.familyKey == family.key && $0.generation == nil && $0.allVariants && $0.modality == nil
            }
            #expect(wide.count == 1, "\(family.key)")
        }
    }

    @Test("the tag vocabulary is exactly the tags the shortlist derives and cards use")
    func tagVocabulary() throws {
        let seed = try BundledModelKnowledge.load()
        #expect(seed.tagVocabulary == ModelKnowledgeTag.all)
        let used = Set(seed.cards.flatMap(\.tags))
        #expect(used.isSubset(of: Set(seed.tagVocabulary)))
    }

    @Test("evidenced cards match only their own generation and variant")
    func cardScopes() throws {
        let knowledge = try ModelKnowledge.bundled()
        func card(_ endpointID: String) -> ModelFamilyCard? {
            let identity = knowledge.identity(endpointID: endpointID)
            return knowledge.card(for: identity, media: endpointID.contains("video") ? [.video] : [.image])
        }

        let sunburst = card("openai/gpt-image-2.5/sunburst/edit")
        #expect(sunburst?.variant == "Sunburst")
        #expect(sunburst?.confidence == .verified)
        #expect(sunburst?.tags.contains(ModelKnowledgeTag.precision) == true)
        #expect(card("openai/gpt-image-2.5/sunburst/text-to-image")?.variant == "Sunburst")
        #expect(card("openai/gpt-image-2.5/flare/edit")?.variant == "Flare")
        #expect(card("openai/gpt-image-2.5/flare/text-to-image")?.tags.contains(ModelKnowledgeTag.fastIteration) == true)

        let newerSunburst = card("openai/gpt-image-2.6/sunburst/edit")
        #expect(newerSunburst?.familyKey == "gpt-image" && newerSunburst?.variant == "Sunburst")
        #expect(newerSunburst?.confidence == .verified && newerSunburst?.inheritedFromGeneration == "2.5",
                "vendor research of 2.6 does not displace the owner-verified 2.5 rating")

        let seedance = card("bytedance/seedance-2.5/text-to-video")
        #expect(seedance?.confidence == .verified)
        #expect(seedance?.tags.contains(ModelKnowledgeTag.nativeAudio) == true)
        #expect(card("bytedance/seedance-2.5/reference-to-video")?.confidence == .verified)
        #expect(card("bytedance/seedance-2.5/flash/text-to-video")?.confidence == .unrated)
        #expect(card("bytedance/seedance-2.6/flash/text-to-video")?.confidence == .researched)
        #expect(card("bytedance/seedance-2.6/flash/text-to-video")?.tags.contains(ModelKnowledgeTag.fastIteration) == true)
        #expect(card("bytedance/seedance-2.5/us/text-to-video")?.confidence == .unrated)
        #expect(card("bytedance/seedance-2.0/fast/text-to-video")?.confidence == .unrated)
        #expect(card("fal-ai/veo3.1")?.confidence == .unrated)
        #expect(card("vendor/unknown-model/v1") == nil)
    }

    @Test("generation matching keeps release names and series letters apart")
    func generationMatching() {
        #expect(ModelFamilyCard.sameGeneration("2.0", "2"))
        #expect(ModelFamilyCard.sameGeneration("2.5", "2.5"))
        #expect(!ModelFamilyCard.sameGeneration("2.5", "2.5 Turbo"))
        #expect(!ModelFamilyCard.sameGeneration("3", "O3"))
        #expect(!ModelFamilyCard.sameGeneration("2.5", "2.6"))
    }

    @Test("validation rejects claims without evidence and malformed scopes")
    func validationRejectsInvalidSeeds() throws {
        let seed = try BundledModelKnowledge.load()
        try seed.validate()

        let unratedWithClaims = ModelFamilyCard(
            familyKey: "veo", generation: "3.1", strengths: ["Cinematic camera moves"], confidence: .unrated
        )
        #expect(throws: ModelKnowledgeError.invalid("unrated_claims")) {
            try replacing(seed, cards: seed.cards + [unratedWithClaims]).validate()
        }

        let unknownFamily = ModelFamilyCard(familyKey: "not-a-family", generation: "1")
        #expect(throws: ModelKnowledgeError.invalid("card_family")) {
            try replacing(seed, cards: seed.cards + [unknownFamily]).validate()
        }

        let insecureSource = ModelFamilyCard(
            familyKey: "veo", generation: "3.1", strengths: ["Claim"], source: "http://example.com/veo",
            confidence: .researched
        )
        #expect(throws: ModelKnowledgeError.invalid("card_source")) {
            try replacing(seed, cards: seed.cards + [insecureSource]).validate()
        }

        let unknownTag = ModelFamilyCard(
            familyKey: "veo", generation: "3.1", strengths: ["Claim"], tags: ["cinematic"], source: "owner",
            confidence: .verified
        )
        #expect(throws: ModelKnowledgeError.invalid("card_tags")) {
            try replacing(seed, cards: seed.cards + [unknownTag]).validate()
        }

        let duplicateScope = try #require(seed.cards.first { $0.familyKey == "seedance" && $0.generation == "2.5" })
        #expect(throws: ModelKnowledgeError.invalid("duplicate_card")) {
            try replacing(seed, cards: seed.cards + [duplicateScope]).validate()
        }

        let variantOnWideCard = ModelFamilyCard(familyKey: "veo", generation: "3.1", variant: "Fast", allVariants: true)
        #expect(throws: ModelKnowledgeError.invalid("card_scope")) {
            try replacing(seed, cards: seed.cards + [variantOnWideCard]).validate()
        }

        #expect(throws: ModelKnowledgeError.invalid("unlisted_endpoints")) {
            try replacing(seed, unlistedEndpointIDs: seed.unlistedEndpointIDs + ["fal-ai/topaz/upscale/video"]).validate()
        }

        let veo = try #require(seed.identity.families.first { $0.key == "veo" })
        let doubleVersion = ModelFamilyAlias(key: "veo-x", name: "Veo X", patterns: ["fal-ai/veo{version}-{version}"])
        #expect(throws: ModelKnowledgeError.invalid("family_pattern")) {
            try replacingFamilies(seed, seed.identity.families + [doubleVersion]).validate()
        }
        #expect(throws: ModelKnowledgeError.invalid("family_key")) {
            try replacingFamilies(seed, seed.identity.families + [veo]).validate()
        }
    }
}
