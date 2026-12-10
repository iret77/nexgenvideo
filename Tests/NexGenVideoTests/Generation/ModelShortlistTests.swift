import Foundation
import Testing

@testable import NexGenVideo

private func identity(
    _ family: String,
    _ generation: String?,
    _ tier: ModelTier = .production,
    variant: String? = nil
) -> ModelIdentity {
    ModelIdentity(familyKey: family, familyName: family, generation: generation, tier: tier, variantLabel: variant)
}

private func released(_ timestamp: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: timestamp))
}

private let referenceCoverage = ModelCapabilityCoverage(
    supportsStartFrame: true,
    supportsEndFrame: true,
    maxReferenceImages: 9,
    maxReferenceVideos: 3,
    maxReferenceAudios: 3,
    maxTotalReferences: 12,
    durationRange: 4...15,
    aspectRatios: ["16:9", "21:9", "9:16"],
    resolutions: ["480p", "720p", "1080p"],
    supportsNativeAudio: true
)

@Suite("Model shortlist")
struct ModelShortlistTests {
    @Test("hard filters exclude with machine-readable reasons and ignore other tasks")
    func hardFilters() {
        let requirements = ModelRequirements(
            startFrame: true,
            endFrame: true,
            referenceImages: 3,
            durationSeconds: 12,
            aspectRatio: "21:9",
            resolution: "1080p",
            nativeAudio: true
        )
        let seedance = identity("seedance", "2.5")
        func candidate(_ id: String, _ change: (inout ModelCapabilityCoverage) -> Void = { _ in }) -> ModelShortlistCandidate {
            var coverage = referenceCoverage
            change(&coverage)
            return ModelShortlistCandidate(id: id, identity: seedance, task: .videoFromReferences, coverage: coverage)
        }
        let candidates: [ModelShortlistCandidate] = [
            candidate("bytedance/seedance-2.5/reference-to-video"),
            candidate("bytedance/seedance-2.5/flash/reference-to-video") { $0.durationRange = nil; $0.durationValues = [5, 12.0004] },
            candidate("bytedance/seedance-2.5/us/reference-to-video") {
                $0.durationRange = nil
                $0.aspectRatios = []
                $0.resolutions = []
            },
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.0/fast/reference-to-video", identity: identity("seedance", "2.0", .draft),
                task: .videoFromReferences, isEnabled: false, coverage: referenceCoverage
            ),
            ModelShortlistCandidate(
                id: "a/deprecated", identity: identity("seedance", "1", .premium),
                task: .videoFromReferences, status: .deprecated, coverage: referenceCoverage
            ),
            candidate("a/no-end-frame") { $0.supportsEndFrame = false },
            candidate("a/no-start-frame") { $0.supportsStartFrame = false },
            candidate("a/two-images") { $0.maxReferenceImages = 2 },
            candidate("a/total-two") { $0.maxTotalReferences = 2 },
            candidate("a/short-clips") { $0.durationRange = 4...10 },
            candidate("a/discrete-clips") { $0.durationRange = nil; $0.durationValues = [5, 10] },
            candidate("a/no-cinemascope") { $0.aspectRatios = ["16:9"] },
            candidate("a/silent-720p") {
                $0.resolutions = ["720p"]
                $0.supportsNativeAudio = false
            },
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/text-to-video", identity: seedance, task: .videoFromText,
                coverage: referenceCoverage
            ),
        ]

        let shortlist = ModelShortlist.rank(
            task: .videoFromReferences, requirements: requirements, candidates: candidates, profileTier: nil
        )

        #expect(shortlist.task == .videoFromReferences)
        #expect(Set(shortlist.rankedIDs) == [
            "bytedance/seedance-2.5/reference-to-video",
            "bytedance/seedance-2.5/flash/reference-to-video",
            "bytedance/seedance-2.5/us/reference-to-video",
        ])
        let excluded = Dictionary(uniqueKeysWithValues: shortlist.excluded.map { ($0.candidateID, $0.reasons) })
        #expect(excluded == [
            "bytedance/seedance-2.0/fast/reference-to-video": [.disabled],
            "a/deprecated": [.deprecated],
            "a/no-end-frame": [.endFrameUnsupported],
            "a/no-start-frame": [.startFrameUnsupported],
            "a/two-images": [.tooManyReferenceImages],
            "a/total-two": [.tooManyReferences],
            "a/short-clips": [.durationUnsupported],
            "a/discrete-clips": [.durationUnsupported],
            "a/no-cinemascope": [.aspectRatioUnsupported],
            "a/silent-720p": [.resolutionUnsupported, .nativeAudioUnsupported],
        ])
        #expect(shortlist.excluded.map(\.candidateID) == shortlist.excluded.map(\.candidateID).sorted())
        #expect(ModelShortlistExclusion.tooManyReferenceImages.rawValue == "too_many_reference_images")
    }

    @Test("reference videos and audios are limited separately")
    func referenceMediaLimits() {
        let requirements = ModelRequirements(referenceVideos: 2, referenceAudios: 1)
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.0/fast/reference-to-video", identity: identity("seedance", "2.0", .draft),
                task: .videoFromReferences, coverage: ModelCapabilityCoverage(maxReferenceVideos: 1, maxReferenceAudios: 0)
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/reference-to-video", identity: identity("seedance", "2.5"),
                task: .videoFromReferences, coverage: ModelCapabilityCoverage(maxReferenceVideos: 3, maxReferenceAudios: 3)
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .videoFromReferences, requirements: requirements, candidates: candidates, profileTier: nil
        )
        #expect(shortlist.rankedIDs == ["bytedance/seedance-2.5/reference-to-video"])
        #expect(shortlist.excluded.first?.reasons == [.tooManyReferenceVideos, .tooManyReferenceAudios])
    }

    @Test("the profile tier ranks first and reports its distance")
    func tierFit() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/v3/standard/text-to-video", identity: identity("kling", "3", variant: "Standard"),
                task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/v3/turbo/standard/text-to-video",
                identity: identity("kling", "3", .draft, variant: "Turbo Standard"), task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/v3/pro/text-to-video", identity: identity("kling", "3", .premium, variant: "Pro"),
                task: .videoFromText
            ),
        ]
        let draft = ModelShortlist.rank(
            task: .videoFromText, requirements: ModelRequirements(), candidates: candidates, profileTier: .draft
        )
        #expect(draft.rankedIDs == [
            "fal-ai/kling-video/v3/turbo/standard/text-to-video",
            "fal-ai/kling-video/v3/standard/text-to-video",
            "fal-ai/kling-video/v3/pro/text-to-video",
        ])
        #expect(draft.entries.map { $0.reasons.first } == [.tierMatch, .tierNear, .tierFar])

        let premium = ModelShortlist.rank(
            task: .videoFromText, requirements: ModelRequirements(), candidates: candidates, profileTier: .premium
        )
        #expect(premium.rankedIDs.first == "fal-ai/kling-video/v3/pro/text-to-video")

        let unspecified = ModelShortlist.rank(
            task: .videoFromText, requirements: ModelRequirements(), candidates: candidates, profileTier: nil
        )
        #expect(unspecified.entries.allSatisfy { $0.reasons.first == .tierUnspecified })
        #expect(unspecified.rankedIDs == candidates.map(\.id).sorted())
    }

    @Test("a card that fits the requested tags outranks a newer generation")
    func cardFitBeatsNewestGeneration() {
        let sunburstCard = ModelFamilyCard(
            familyKey: "gpt-image", generation: "2.5", variant: "Sunburst", allVariants: false,
            strengths: ["Precise instruction following"], tags: ["precision", "identity", "high-resolution"],
            source: "owner", confidence: .verified
        )
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "openai/gpt-image-2.6/sunburst/edit",
                identity: identity("gpt-image", "2.6", .premium, variant: "Sunburst"), task: .imageEdit
            ),
            ModelShortlistCandidate(
                id: "openai/gpt-image-2.5/sunburst/edit",
                identity: identity("gpt-image", "2.5", .premium, variant: "Sunburst"), task: .imageEdit,
                card: sunburstCard
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .imageEdit,
            requirements: ModelRequirements(tags: [ModelKnowledgeTag.identity, ModelKnowledgeTag.precision]),
            candidates: candidates,
            profileTier: .premium
        )
        #expect(shortlist.rankedIDs == ["openai/gpt-image-2.5/sunburst/edit", "openai/gpt-image-2.6/sunburst/edit"])
        let first = shortlist.entries[0]
        #expect(first.matchedTags == ["precision", "identity"])
        #expect(first.reasons == [.tierMatch, .cardFit, .olderGeneration, .verifiedKnowledge, .priceUnknown])
        #expect(shortlist.entries[1].reasons.contains(.noCardFit))
        #expect(shortlist.entries[1].isNewestGeneration)
    }

    @Test("derived requirement tags count as card fit")
    func derivedTags() {
        let audioCard = ModelFamilyCard(
            familyKey: "seedance", generation: "2.5", allVariants: false, strengths: ["Native audio"],
            tags: ["native-audio", "references"], source: "owner", confidence: .verified
        )
        let requirements = ModelRequirements(referenceImages: 1, nativeAudio: true)
        #expect(requirements.effectiveTags == [ModelKnowledgeTag.nativeAudio, ModelKnowledgeTag.references])
        #expect(ModelRequirements(startFrame: true, endFrame: true).effectiveTags == [ModelKnowledgeTag.firstLastFrame])

        let coverage = ModelCapabilityCoverage(maxReferenceImages: 9, supportsNativeAudio: true)
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "a/unrated-reference-model", identity: identity("veo", "3.1"), task: .videoFromReferences,
                coverage: coverage
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/reference-to-video", identity: identity("seedance", "2.5"),
                task: .videoFromReferences, coverage: coverage, card: audioCard
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .videoFromReferences, requirements: requirements, candidates: candidates, profileTier: nil
        )
        #expect(shortlist.rankedIDs.first == "bytedance/seedance-2.5/reference-to-video")
        #expect(shortlist.entries.first?.matchedTags == ["native-audio", "references"])
    }

    @Test("the newest generation in a family outranks older ones")
    func newestGenerationFirst() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/text-to-video", identity: identity("seedance", "2.5"), task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.0/us/text-to-video", identity: identity("seedance", "2.0", variant: "US"),
                task: .videoFromText
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .videoFromText, requirements: ModelRequirements(), candidates: candidates, profileTier: .production
        )
        #expect(shortlist.rankedIDs == ["bytedance/seedance-2.5/text-to-video", "bytedance/seedance-2.0/us/text-to-video"])
        #expect(shortlist.entries.map(\.isNewestGeneration) == [true, false])
        #expect(shortlist.entries[1].reasons.contains(.olderGeneration))
    }

    @Test("an excluded newer generation leaves the older eligible one newest")
    func newestAmongEligible() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "kling/v4/text-to-video", identity: identity("kling", "4"), task: .videoFromFirstLastFrame,
                coverage: ModelCapabilityCoverage(supportsStartFrame: true)
            ),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/v3/standard/image-to-video", identity: identity("kling", "3", variant: "Standard"),
                task: .videoFromFirstLastFrame, coverage: ModelCapabilityCoverage(supportsStartFrame: true, supportsEndFrame: true)
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .videoFromFirstLastFrame,
            requirements: ModelRequirements(startFrame: true, endFrame: true),
            candidates: candidates,
            profileTier: nil
        )
        #expect(shortlist.rankedIDs == ["fal-ai/kling-video/v3/standard/image-to-video"])
        #expect(shortlist.entries.first?.isNewestGeneration == true)
    }

    @Test("evidenced knowledge ranks before unrated knowledge")
    func knowledgeConfidenceOrder() {
        func card(_ family: String, _ confidence: ModelKnowledgeConfidence) -> ModelFamilyCard {
            confidence == .unrated
                ? ModelFamilyCard(familyKey: family)
                : ModelFamilyCard(familyKey: family, strengths: ["Claim"], source: "owner", confidence: confidence)
        }
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "a/unrated", identity: identity("pixverse", "6"), task: .videoFromText, card: card("pixverse", .unrated)
            ),
            ModelShortlistCandidate(id: "b/no-card", identity: identity("ltx", "2.5"), task: .videoFromText),
            ModelShortlistCandidate(
                id: "c/researched", identity: identity("wan", "3.0"), task: .videoFromText, card: card("wan", .researched)
            ),
            ModelShortlistCandidate(
                id: "d/verified", identity: identity("seedance", "2.5"), task: .videoFromText, card: card("seedance", .verified)
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .videoFromText, requirements: ModelRequirements(), candidates: candidates, profileTier: nil
        )
        #expect(shortlist.rankedIDs == ["d/verified", "c/researched", "a/unrated", "b/no-card"])
        #expect(shortlist.entries.map { $0.reasons[3] }
            == [.verifiedKnowledge, .researchedKnowledge, .unratedKnowledge, .unratedKnowledge])
    }

    @Test("without a request, evidenced knowledge ranks before card fit; with one, card fit ranks first")
    func evidenceFirstOrder() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "a/researched-fit", identity: identity("wan", "3.0"), task: .videoFromText,
                card: ModelFamilyCard(familyKey: "wan", strengths: ["Claim"], tags: [ModelKnowledgeTag.nativeAudio],
                                      source: "https://example.com", confidence: .researched),
                price: 0.01
            ),
            ModelShortlistCandidate(
                id: "b/verified", identity: identity("seedance", "2.5"), task: .videoFromText,
                card: ModelFamilyCard(familyKey: "seedance", strengths: ["Claim"], source: "owner", confidence: .verified),
                price: 9
            ),
        ]
        let requirements = ModelRequirements(tags: [ModelKnowledgeTag.nativeAudio])
        func ranked(_ order: ModelShortlistOrder) -> [String] {
            ModelShortlist.rank(
                task: .videoFromText, requirements: requirements, candidates: candidates, profileTier: nil, order: order
            ).rankedIDs
        }
        #expect(ranked(.evidenceFirst) == ["b/verified", "a/researched-fit"])
        #expect(ranked(.requestFit) == ["a/researched-fit", "b/verified"])
    }

    @Test("price only breaks ties, and an unknown or invalid price sorts last")
    func priceIsOnlyATieBreak() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "a/older-and-cheap", identity: identity("veo", "3"), task: .videoFromText, price: 0.01
            ),
            ModelShortlistCandidate(
                id: "b/unknown-price", identity: identity("veo", "3.1"), task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "c/invalid-price", identity: identity("pixverse", "6"), task: .videoFromText, price: .nan
            ),
            ModelShortlistCandidate(
                id: "d/expensive", identity: identity("wan", "3.0"), task: .videoFromText, price: 0.5
            ),
            ModelShortlistCandidate(
                id: "e/cheap", identity: identity("ltx", "2.5"), task: .videoFromText, price: 0.2
            ),
            ModelShortlistCandidate(
                id: "f/negative-price", identity: identity("luma-ray", "3.2"), task: .videoFromText, price: -1
            ),
        ]
        let shortlist = ModelShortlist.rank(
            task: .videoFromText, requirements: ModelRequirements(), candidates: candidates, profileTier: nil
        )
        #expect(shortlist.rankedIDs == [
            "e/cheap", "d/expensive", "b/unknown-price", "c/invalid-price", "f/negative-price", "a/older-and-cheap",
        ])
        #expect(shortlist.entries.map { $0.reasons[4] }
            == [.priceKnown, .priceKnown, .priceUnknown, .priceUnknown, .priceUnknown, .priceKnown])
    }

    @Test("the ranking does not depend on input order")
    func deterministicOrder() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(id: "kling/v4/text-to-video", identity: identity("kling", "4"), task: .videoFromText),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/v3/standard/text-to-video", identity: identity("kling", "3", variant: "Standard"),
                task: .videoFromText, price: 0.1
            ),
            ModelShortlistCandidate(id: "fal-ai/veo3.1", identity: identity("veo", "3.1"), task: .videoFromText),
            ModelShortlistCandidate(id: "fal-ai/veo3", identity: identity("veo", "3"), task: .videoFromText),
            ModelShortlistCandidate(
                id: "fal-ai/veo3.1/fast", identity: identity("veo", "3.1", .draft, variant: "Fast"), task: .videoFromText,
                isEnabled: false
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/text-to-video", identity: identity("seedance", "2.5"), task: .videoFromText,
                coverage: ModelCapabilityCoverage(durationValues: [5])
            ),
        ]
        let requirements = ModelRequirements(durationSeconds: 8)
        let forward = ModelShortlist.rank(
            task: .videoFromText, requirements: requirements, candidates: candidates, profileTier: .production
        )
        let backward = ModelShortlist.rank(
            task: .videoFromText, requirements: requirements, candidates: Array(candidates.reversed()),
            profileTier: .production
        )
        #expect(forward == backward)
        #expect(forward.rankedIDs == ["fal-ai/veo3.1", "kling/v4/text-to-video", "fal-ai/kling-video/v3/standard/text-to-video", "fal-ai/veo3"])
        #expect(forward.excluded.map(\.candidateID) == ["bytedance/seedance-2.5/text-to-video", "fal-ai/veo3.1/fast"])
    }

    @Test("newest generation ids are per family and task and skip deprecated endpoints")
    func newestGenerationIDsPerFamilyAndTask() {
        let candidates: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/text-to-video", identity: identity("seedance", "2.5"), task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.5/flash/text-to-video", identity: identity("seedance", "2.5", .draft, variant: "Flash"),
                task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.0/fast/text-to-video", identity: identity("seedance", "2.0", .draft, variant: "Fast"),
                task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "bytedance/seedance-2.0/fast/reference-to-video",
                identity: identity("seedance", "2.0", .draft, variant: "Fast"), task: .videoFromReferences
            ),
            ModelShortlistCandidate(
                id: "kling/v4/text-to-video", identity: identity("kling", "4"), task: .videoFromText, status: .deprecated
            ),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/v3/standard/text-to-video", identity: identity("kling", "3", variant: "Standard"),
                task: .videoFromText
            ),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/o3/standard/reference-to-video",
                identity: identity("kling-o", "O3", variant: "Standard"), task: .videoFromReferences
            ),
            ModelShortlistCandidate(
                id: "fal-ai/kling-video/o1/reference-to-video", identity: identity("kling-o", "O1", .premium, variant: "Pro"),
                task: .videoFromReferences
            ),
        ]
        #expect(ModelShortlist.newestGenerationIDs(in: candidates) == [
            "bytedance/seedance-2.5/text-to-video",
            "bytedance/seedance-2.5/flash/text-to-video",
            "bytedance/seedance-2.0/fast/reference-to-video",
            "fal-ai/kling-video/v3/standard/text-to-video",
            "fal-ai/kling-video/o3/standard/reference-to-video",
        ])
    }

    @Test("an unversioned endpoint is newest only when released no earlier than the newest generation")
    func unversionedReleaseDateRule() throws {
        let nanoBananaReleased = try released("2025-08-19T22:11:04Z")
        let nanoBananaProReleased = try released("2025-11-20T14:24:45Z")
        let nanoBanana2Released = try released("2026-02-26T16:08:01Z")
        let kontextReleased = try released("2025-05-28T18:30:52Z")
        let kontextLoraReleased = try released("2025-06-25T21:13:19Z")
        let nanoBanana: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "fal-ai/nano-banana", identity: identity("nano-banana", nil), task: .imageConcept,
                releaseDate: nanoBananaReleased
            ),
            ModelShortlistCandidate(
                id: "fal-ai/nano-banana-pro", identity: identity("nano-banana", nil, .premium, variant: "Pro"),
                task: .imageConcept, releaseDate: nanoBananaProReleased
            ),
            ModelShortlistCandidate(
                id: "fal-ai/nano-banana-2", identity: identity("nano-banana", "2"), task: .imageConcept,
                releaseDate: nanoBanana2Released
            ),
        ]
        #expect(ModelShortlist.newestGenerationIDs(in: nanoBanana) == ["fal-ai/nano-banana-2"])
        #expect(ModelShortlist.newestGenerationIDs(in: Array(nanoBanana.prefix(2)))
            == ["fal-ai/nano-banana", "fal-ai/nano-banana-pro"])

        let kontext: [ModelShortlistCandidate] = [
            ModelShortlistCandidate(
                id: "fal-ai/flux-pro/kontext", identity: identity("flux-kontext", "1", .premium, variant: "Pro"),
                task: .imageEdit, releaseDate: kontextReleased
            ),
            ModelShortlistCandidate(
                id: "fal-ai/flux-kontext-lora", identity: identity("flux-kontext", nil), task: .imageEdit,
                releaseDate: kontextLoraReleased
            ),
            ModelShortlistCandidate(
                id: "a/undated-unversioned", identity: identity("flux-kontext", nil), task: .imageEdit
            ),
        ]
        #expect(ModelShortlist.newestGenerationIDs(in: kontext) == ["fal-ai/flux-pro/kontext", "fal-ai/flux-kontext-lora"])
    }

    @Test("task raw values are a stable tool-schema contract with section titles")
    func taskContract() {
        #expect(GenerationTask.allCases.map(\.rawValue) == [
            "image_concept", "image_edit", "image_inpaint", "image_upscale",
            "video_from_text", "video_from_start_frame", "video_from_first_last_frame", "video_from_references",
            "video_extend", "video_lip_sync", "video_edit", "video_camera_control", "video_upscale",
            "speech", "dialogue", "music", "sound_effect", "voice_change", "stem_separation",
        ])
        #expect(Set(GenerationTask.allCases.map(\.sectionTitle)).count == GenerationTask.allCases.count)
        #expect(GenerationTask.videoFromFirstLastFrame.sectionTitle == "First and Last Frame to Video")
        #expect(GenerationTask.soundEffect.sectionTitle == "Sound Effects")
        #expect(GenerationTask.allCases.filter { $0.medium == .image }.count == 4)
        #expect(GenerationTask.allCases.filter { $0.medium == .video }.count == 9)
        #expect(GenerationTask.allCases.filter { $0.medium == .audio }.count == 6)
        #expect(GenerationTask(rawValue: "video_lip_sync") == .videoLipSync)
    }
}
