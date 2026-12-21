import Foundation
import Testing
@testable import NexGenEngine

@Suite("Production requirement routing")
struct ProductionRequirementRoutingTests {
    @Test("Provider preference breaks quality ties without invalidating routes with legacy estimated_cost")
    func providerPreferenceAndLegacyCost() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement()
        func candidate(_ id: String, quality: Double, preference: Double) -> ProductionRouteCandidateV1 {
            ProductionRouteCandidateV1(capabilities: makeCapabilities(offeringID: id),
                providerActivated: true, liveAvailable: true, qualityScore: quality, preferenceScore: preference)
        }
        let hosted = candidate("a-hosted", quality: 0, preference: -1.5)
        let direct = candidate("b-direct", quality: 0, preference: -1)
        let best = candidate("c-best", quality: 1, preference: -1.5)
        let matches = try ProductionRequirementResolverV1.matchingRoutes(
            requirement: requirement, demandSet: fixture.demandSet, assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot, candidates: [hosted, direct, best]
        )
        #expect(matches.map(\.candidate) == [best, direct, hosted])
        let current = try #require(matches.last?.route)
        let data = try JSONEncoder().encode(current)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["preference_score"] = 0
        legacy["estimated_cost"] = 1.5
        let stored = try JSONDecoder().decode(ProductionRouteV1.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(try ProductionRequirementResolverV1.revalidate(stored, requirement: requirement,
            demandSet: fixture.demandSet, assetGraph: fixture.graph, dataRoot: fixture.dataRoot, candidate: hosted))
    }

    @Test("a capable route wins when a higher-scored route cannot preserve the requirement")
    func capableRouteWins() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement(visibleEntityCount: 3)
        let restrictive = makeCandidate(
            offeringID: "restrictive",
            qualityScore: 100,
            visibleEntityCount: 2
        )
        let capable = makeCandidate(
            offeringID: "capable",
            qualityScore: 10,
            visibleEntityCount: 3
        )

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [restrictive, capable]
        )

        guard case .matched(let route, let candidate) = resolution else {
            Issue.record("expected the capable route to match")
            return
        }
        #expect(route.offering.offeringID == "capable")
        #expect(candidate == capable)
    }

    @Test("a malformed candidate cannot suppress another valid route")
    func malformedCandidateIsIsolated() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement()
        let malformedCapabilities = makeCapabilities(
            offeringID: "malformed",
            visibleEntityCount: 10
        )
        let duplicateSlot = ProductionInputSlotCapabilityV1(
            id: "reference.image",
            modality: .image,
            modeIDs: ["text-to-video"],
            requestOrder: 0,
            countsTowardModalityBudget: true,
            countsTowardTotalBudget: true,
            countsTowardCombinedDuration: false
        )
        let malformed = ProductionRouteCandidateV1(
            capabilities: malformedCapabilities,
            providerActivated: true,
            liveAvailable: true,
            qualityScore: 100,
            inputSlots: [duplicateSlot, duplicateSlot]
        )
        let valid = makeCandidate(offeringID: "valid", qualityScore: 1)

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [malformed, valid]
        )
        guard case .matched(let route, _) = resolution else {
            Issue.record("expected the valid candidate to survive")
            return
        }
        #expect(route.offering.offeringID == "valid")

        let matches = try ProductionRequirementResolverV1.matchingRoutes(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [malformed, valid]
        )
        #expect(matches.map(\.candidate) == [valid])
    }

    @Test("only malformed candidates produce a deterministic no-match")
    func onlyMalformedCandidatesDoNotThrow() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let slot = ProductionInputSlotCapabilityV1(
            id: "reference.image",
            modality: .image,
            modeIDs: ["text-to-video"],
            requestOrder: 0,
            countsTowardModalityBudget: true,
            countsTowardTotalBudget: true,
            countsTowardCombinedDuration: false
        )
        let malformed = ProductionRouteCandidateV1(
            capabilities: makeCapabilities(
                offeringID: "malformed-only",
                visibleEntityCount: 10
            ),
            providerActivated: true,
            liveAvailable: true,
            inputSlots: [slot, slot]
        )

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: makeRequirement(),
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [malformed]
        )
        guard case .noMatch(let noMatch) = resolution else {
            Issue.record("expected an isolated no-match")
            return
        }
        #expect(noMatch.evaluations.isEmpty)
        #expect(noMatch.recoveryActions == [
            .activateProviderOrModel,
            .researchCapabilities,
            .editRequirements,
        ])
    }

    @Test("inactive and unavailable offerings expose exact activation deficits")
    func activationDeficits() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement()
        let inactive = makeCandidate(
            offeringID: "inactive",
            providerActivated: false
        )
        let unavailable = makeCandidate(
            offeringID: "unavailable",
            liveAvailable: false
        )

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [inactive, unavailable]
        )

        guard case .noMatch(let noMatch) = resolution else {
            Issue.record("expected activation deficits")
            return
        }
        #expect(noMatch.evaluations.map { $0.deficits.map(\.code) } == [
            [.providerNotActivated],
            [.offerUnavailable],
        ])
        #expect(noMatch.recoveryActions == [
            .activateProviderOrModel,
            .editRequirements,
        ])
    }

    @Test("undeclared quality and profile support fail with explicit deficits")
    func undeclaredProductionSupportFailsClosed() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement(
            productionProfileRequirementIDs: ["profile.requirement.v1"],
            qualityTarget: "master"
        )

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [makeCandidate(offeringID: "undeclared-support")]
        )

        guard case .noMatch(let noMatch) = resolution else {
            Issue.record("expected undeclared support to fail closed")
            return
        }
        #expect(noMatch.evaluations.first?.deficits.map(\.code) == [
            .qualityUnsupported,
            .productionProfileRequirementUnsupported,
        ])
    }

    @Test("generic reference IDs exclude dedicated core demands")
    func genericReferencesExcludeCoreDemands() throws {
        let fixture = try makeFixture([
            Input(id: "look-reference", modality: .image, isRequired: true),
            Input(
                id: "first-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.firstFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame
            ),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(
            referenceDemandIDs: ["look-reference"],
            requiresFirstFrame: true
        )

        try ProductionRequirementResolverV1.validateBindings(
            requirement,
            demandSet: fixture.demandSet
        )

        #expect(throws: ProductionRequirementResolverErrorV1.invalidRequirement("structure")) {
            try ProductionRequirementResolverV1.validateBindings(
                makeRequirement(
                    referenceDemandIDs: ["look-reference", "first-frame"],
                    requiresFirstFrame: true
                ),
                demandSet: fixture.demandSet
            )
        }
    }

    @Test("every dedicated core demand is validated outside generic references")
    func dedicatedCoreDemandsDoNotRequireGenericIDs() throws {
        let firstFrame = try makeFixture([
            Input(
                id: "first-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.firstFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame
            ),
        ])
        defer { firstFrame.remove() }
        try ProductionRequirementResolverV1.validateBindings(
            makeRequirement(requiresFirstFrame: true),
            demandSet: firstFrame.demandSet
        )

        let lastFrame = try makeFixture([
            Input(
                id: "last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.lastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.lastFrame
            ),
        ])
        defer { lastFrame.remove() }
        try ProductionRequirementResolverV1.validateBindings(
            makeRequirement(requiresLastFrame: true),
            demandSet: lastFrame.demandSet
        )

        let predecessor = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
        ])
        defer { predecessor.remove() }
        try ProductionRequirementResolverV1.validateBindings(
            makeRequirement(requiresFirstFrame: true),
            demandSet: predecessor.demandSet
        )

        let sourceVideo = try makeFixture([
            Input(
                id: "source-video",
                modality: .video,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.sourceVideo,
                inputSlotID: CoreReferenceInputSlotIDV1.sourceVideo
            ),
        ])
        defer { sourceVideo.remove() }
        let sourceVideoAssetID = try #require(
            sourceVideo.graph.assets.first?.id
        )
        try ProductionRequirementResolverV1.validateBindings(
            makeRequirement(sourceVideoAssetID: sourceVideoAssetID),
            demandSet: sourceVideo.demandSet
        )

        let audioTiming = try makeFixture([
            Input(
                id: "audio-timing",
                modality: .audio,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.audioTiming,
                inputSlotID: CoreReferenceInputSlotIDV1.audioTiming
            ),
        ])
        defer { audioTiming.remove() }
        try ProductionRequirementResolverV1.validateBindings(
            makeRequirement(),
            demandSet: audioTiming.demandSet
        )
    }

    @Test("planner retains chained predecessor and audio timing outside generic IDs")
    func plannerRetainsDedicatedChainedInputs() throws {
        let fixture = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
            Input(
                id: "audio-timing",
                modality: .audio,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.audioTiming,
                inputSlotID: CoreReferenceInputSlotIDV1.audioTiming
            ),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(requiresFirstFrame: true)
        let candidate = ProductionRouteCandidateV1(
            capabilities: makeCapabilities(
                offeringID: "chained-audio",
                imageCount: 1,
                audioCount: 1,
                totalCount: 2,
                firstFrame: true
            ),
            providerActivated: true,
            liveAvailable: true,
            inputSlots: [
                ProductionInputSlotCapabilityV1(
                    id: CoreReferenceInputSlotIDV1.firstFrame,
                    modality: .image,
                    modeIDs: ["text-to-video"],
                    requestOrder: 0,
                    countsTowardModalityBudget: true,
                    countsTowardTotalBudget: true,
                    countsTowardCombinedDuration: false
                ),
                ProductionInputSlotCapabilityV1(
                    id: CoreReferenceInputSlotIDV1.audioTiming,
                    modality: .audio,
                    modeIDs: ["text-to-video"],
                    requestOrder: 1,
                    countsTowardModalityBudget: true,
                    countsTowardTotalBudget: true,
                    countsTowardCombinedDuration: false
                ),
            ]
        )

        let plan = try planned(
            id: "plan-chained-audio",
            fixture: fixture,
            route: makeRoute(requirement: requirement, candidate: candidate),
            requirement: requirement,
            candidate: candidate
        )

        #expect(requirement.referenceDemandIDs.isEmpty)
        #expect(plan.bindings.map(\.demandID) == [
            "predecessor-last-frame",
            "audio-timing",
        ])
    }

    @Test("a stored retired anchor slot routes and plans as the reference-image slot")
    func retiredAnchorSlotRoutesForRender() throws {
        let fixture = try makeFixture([
            Input(
                id: "anchor",
                modality: .image,
                isRequired: true,
                inputSlotID: "reference.image.anchor"
            ),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let slot = ProductionInputSlotCapabilityV1(
            id: CoreReferenceInputSlotIDV1.referenceImage,
            modality: .image,
            modeIDs: ["text-to-video"],
            requestOrder: 2,
            countsTowardModalityBudget: true,
            countsTowardTotalBudget: true,
            countsTowardCombinedDuration: false
        )
        let candidate = ProductionRouteCandidateV1(
            capabilities: makeCapabilities(offeringID: "anchored", imageCount: 1, totalCount: 1),
            providerActivated: true,
            liveAvailable: true,
            inputSlots: [slot]
        )

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [candidate]
        )
        guard case .matched(let route, _) = resolution else {
            Issue.record("expected the stored anchor to route through the reference-image slot")
            return
        }
        let plan = try planned(
            id: "plan-retired-anchor",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: candidate
        )
        #expect(plan.bindings.map(\.demandID) == ["anchor"])
        #expect(plan.bindings.map(\.inputSlotID) == ["reference.image.anchor"])
        #expect(plan.optionalDrops.isEmpty)
        try ReferencePlannerV2.validate(
            plan,
            dataRoot: fixture.dataRoot,
            route: route,
            requirement: requirement,
            demandSet: fixture.demandSet,
            graph: fixture.graph,
            candidate: candidate
        )

        let unknown = try makeFixture([
            Input(id: "anchor", modality: .image, isRequired: true, inputSlotID: "fixture.input.anchor"),
        ])
        defer { unknown.remove() }
        let unrouted = try ProductionRequirementResolverV1.resolve(
            requirement: makeRequirement(referenceDemandIDs: unknown.demandIDs),
            demandSet: unknown.demandSet,
            assetGraph: unknown.graph,
            dataRoot: unknown.dataRoot,
            candidates: [candidate]
        )
        guard case .noMatch(let noMatch) = unrouted else {
            Issue.record("an unknown slot must not be aliased")
            return
        }
        #expect(noMatch.evaluations[0].deficits.map(\.code) == [.inputSlotUnsupported])
    }

    @Test("no-match resolution does not rewrite or reduce the requirement")
    func noMatchPreservesRequirement() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement(
            visibleEntityCount: 7,
            duration: RequestedDurationV1(preferredSeconds: 18),
            resolution: "4k",
            aspectRatio: "2.39:1",
            requiresOutputAudio: true
        )
        let original = try ReferencePlanCanonicalCodecV2.encode(requirement)

        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [makeCandidate(offeringID: "restricted", visibleEntityCount: 1)]
        )

        guard case .noMatch(let noMatch) = resolution else {
            Issue.record("expected the requirement to remain unmatched")
            return
        }
        #expect(try ReferencePlanCanonicalCodecV2.encode(requirement) == original)
        #expect(noMatch.requirementSHA256 == FileDigest.sha256(of: original))
        #expect(noMatch.evaluations[0].deficits.map(\.code).contains(.visibleEntityCapacity))
    }

    @Test("a required reference over budget fails instead of being dropped")
    func requiredReferenceOverBudget() throws {
        let fixture = try makeFixture([
            Input(id: "required", modality: .image, isRequired: true),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "zero-reference",
            imageCount: 0,
            totalCount: 0
        )

        let result = try ReferencePlannerV2.plan(
            id: "plan-required-over-budget",
            dataRoot: fixture.dataRoot,
            route: makeRoute(requirement: requirement, candidate: candidate),
            requirement: requirement,
            demandSet: fixture.demandSet,
            graph: fixture.graph,
            candidate: candidate
        )

        guard case .requiredInputsUnsupported(let failure) = result else {
            Issue.record("expected the required reference to fail closed")
            return
        }
        #expect(failure.deficits.map(\.demandID) == ["required", "required"])
        #expect(failure.deficits.map(\.code) == [.modalityBudget, .totalBudget])
    }

    @Test("optional references are selected and dropped deterministically")
    func deterministicOptionalDrops() throws {
        let fixture = try makeFixture([
            Input(id: "required", modality: .image, isRequired: true, priority: 0),
            Input(id: "optional-low", modality: .image, priority: 1),
            Input(id: "optional-high", modality: .image, priority: 10),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "two-references",
            imageCount: 2,
            totalCount: 2
        )
        let route = makeRoute(requirement: requirement, candidate: candidate)

        let first = try planned(
            id: "plan-optional",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: candidate
        )
        let second = try planned(
            id: "plan-optional",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: candidate
        )

        #expect(first.bindings.map(\.demandID) == ["required", "optional-high"])
        #expect(first.optionalDrops == [
            ReferencePlanDropV2(
                demandID: "optional-low",
                reason: .modalityBudget,
                detail: "reference.image_count"
            ),
        ])
        #expect(first == second)
        #expect(
            try ReferencePlanCanonicalCodecV2.encode(first)
                == ReferencePlanCanonicalCodecV2.encode(second)
        )
    }

    @Test("an optional reference only another route offers never decides the route and is dropped")
    func optionalReferenceOnOtherRouteIsDropped() throws {
        let fixture = try makeFixture([
            Input(id: "anchor", modality: .image, isRequired: true),
            Input(id: "motion", modality: .video),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        func singleSlotCandidate(
            _ offeringID: String,
            _ modality: AssetPhysicalModalityV1
        ) -> ProductionRouteCandidateV1 {
            ProductionRouteCandidateV1(
                capabilities: makeCapabilities(
                    offeringID: offeringID,
                    imageCount: 1,
                    videoCount: 1,
                    totalCount: 2
                ),
                providerActivated: true,
                liveAvailable: true,
                inputSlots: [ProductionInputSlotCapabilityV1(
                    id: "reference.\(modality.rawValue)",
                    modality: modality,
                    modeIDs: ["text-to-video"],
                    requestOrder: 0,
                    countsTowardModalityBudget: true,
                    countsTowardTotalBudget: true,
                    countsTowardCombinedDuration: false
                )]
            )
        }
        let imageRoute = singleSlotCandidate("image-only", .image)
        let videoRoute = singleSlotCandidate("video-only", .video)

        let shared = ProductionRequirementResolverV1.requiredInputEvaluations(
            requirement: requirement,
            demands: fixture.demandSet.demands,
            candidates: [imageRoute, videoRoute]
        )
        #expect(shared.filter(\.deficits.isEmpty).map(\.candidate) == [imageRoute])
        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [imageRoute, videoRoute]
        )
        guard case .matched(let route, let selected) = resolution else {
            Issue.record("expected the required image to select the image route")
            return
        }
        #expect(selected == imageRoute)
        let plan = try planned(
            id: "plan-optional-elsewhere",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: selected
        )
        #expect(plan.bindings.map(\.demandID) == ["anchor"])
        #expect(plan.optionalDrops == [
            ReferencePlanDropV2(
                demandID: "motion",
                reason: .inputSlotUnsupported,
                detail: "reference.video"
            ),
        ])
    }

    @Test("an optional reference without capacity on the only offering route is dropped, not rejected")
    func optionalReferenceWithoutCapacityIsDropped() throws {
        let fixture = try makeFixture([
            Input(id: "anchor", modality: .image, isRequired: true),
            Input(id: "motion", modality: .video),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "no-video-room",
            imageCount: 1,
            videoCount: 0,
            totalCount: 2
        )
        let optional = try #require(fixture.demandSet.demands.first(where: { !$0.isRequired }))

        let offered = ProductionRequirementResolverV1.slotAndModeEvaluations(
            requirement: requirement,
            demands: [optional],
            candidates: [candidate]
        )
        #expect(offered.map(\.deficits) == [[]])
        let shared = ProductionRequirementResolverV1.requiredInputEvaluations(
            requirement: requirement,
            demands: fixture.demandSet.demands,
            candidates: [candidate]
        )
        #expect(shared.map(\.deficits) == [[]])
        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [candidate]
        )
        guard case .matched(let route, _) = resolution else {
            Issue.record("expected the required image to route")
            return
        }
        let plan = try planned(
            id: "plan-optional-no-room",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: candidate
        )
        #expect(plan.bindings.map(\.demandID) == ["anchor"])
        #expect(plan.optionalDrops == [
            ReferencePlanDropV2(
                demandID: "motion",
                reason: .modalityBudget,
                detail: "reference.video_count"
            ),
        ])
    }

    @Test("the shared pre-check rejects required references over capacity exactly like Render")
    func sharedPrecheckMatchesRenderCapacity() throws {
        let fixture = try makeFixture([
            Input(id: "first", modality: .image, isRequired: true),
            Input(id: "second", modality: .image, isRequired: true),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "one-image",
            imageCount: 1,
            totalCount: 2
        )

        let shared = ProductionRequirementResolverV1.requiredInputEvaluations(
            requirement: requirement,
            demands: fixture.demandSet.demands,
            candidates: [candidate]
        )
        let resolution = try ProductionRequirementResolverV1.resolve(
            requirement: requirement,
            demandSet: fixture.demandSet,
            assetGraph: fixture.graph,
            dataRoot: fixture.dataRoot,
            candidates: [candidate]
        )
        guard case .noMatch(let noMatch) = resolution else {
            Issue.record("expected two required images to exceed a one-image route")
            return
        }
        #expect(shared.first?.deficits.map(\.code) == [.referenceCapacity])
        #expect(shared.first?.deficits.first?.capabilityFieldID == CapabilityFieldIDV1.referenceImages)
        #expect(shared.map(\.deficits) == noMatch.evaluations.map(\.deficits))
    }

    @Test("one placement reports exclusions, modality, total, and duration deficits together")
    func simultaneousDeficits() throws {
        let fixture = try makeFixture([
            Input(id: "selected", modality: .image, isRequired: true),
            Input(
                id: "blocked",
                modality: .video,
                isRequired: true,
                exclusions: ["selected"],
                durationSeconds: 10
            ),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "simultaneous-deficits",
            imageCount: 1,
            videoCount: 0,
            totalCount: 1,
            combinedVideoSeconds: 5
        )

        let result = try ReferencePlannerV2.plan(
            id: "plan-simultaneous-deficits",
            dataRoot: fixture.dataRoot,
            route: makeRoute(requirement: requirement, candidate: candidate),
            requirement: requirement,
            demandSet: fixture.demandSet,
            graph: fixture.graph,
            candidate: candidate
        )

        guard case .requiredInputsUnsupported(let failure) = result else {
            Issue.record("expected all placement deficits")
            return
        }
        #expect(failure.deficits.map(\.demandID) == Array(repeating: "blocked", count: 4))
        #expect(failure.deficits.map(\.code) == [
            .mutuallyExclusive,
            .modalityBudget,
            .totalBudget,
            .combinedDuration,
        ])
    }

    @Test("a duration-limited route rejects references with unknown duration")
    func unknownDurationFailsClosed() throws {
        let fixture = try makeFixture([
            Input(id: "unknown-duration", modality: .video, isRequired: true),
        ])
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "duration-limited",
            videoCount: 1,
            totalCount: 1,
            combinedVideoSeconds: 5
        )

        let result = try ReferencePlannerV2.plan(
            id: "plan-unknown-duration",
            dataRoot: fixture.dataRoot,
            route: makeRoute(requirement: requirement, candidate: candidate),
            requirement: requirement,
            demandSet: fixture.demandSet,
            graph: fixture.graph,
            candidate: candidate
        )

        guard case .requiredInputsUnsupported(let failure) = result else {
            Issue.record("expected unknown duration to fail closed")
            return
        }
        #expect(failure.deficits.map(\.code) == [.unknownDuration])
        #expect(failure.deficits.map(\.scopeID) == ["reference.combined_video_seconds"])
    }

    @Test("fifty mixed inputs retain stable order and canonical bytes")
    func fiftyMixedInputsAreStable() throws {
        let modalities: [AssetPhysicalModalityV1] = [.image, .video, .audio]
        let inputs = (0..<50).map { index in
            Input(
                id: String(format: "demand-%02d", index),
                modality: modalities[index % modalities.count],
                priority: 50 - index,
                durationSeconds: index % modalities.count == 0 ? nil : 1
            )
        }
        let fixture = try makeFixture(inputs)
        defer { fixture.remove() }
        let requirement = makeRequirement(referenceDemandIDs: fixture.demandIDs)
        let candidate = makePlanningCandidate(
            offeringID: "fifty-inputs",
            imageCount: 17,
            videoCount: 17,
            audioCount: 16,
            totalCount: 50,
            combinedVideoSeconds: 17,
            combinedAudioSeconds: 16
        )
        let route = makeRoute(requirement: requirement, candidate: candidate)

        let first = try planned(
            id: "plan-fifty",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: candidate
        )
        let second = try planned(
            id: "plan-fifty",
            fixture: fixture,
            route: route,
            requirement: requirement,
            candidate: candidate
        )
        let firstBytes = try ReferencePlanCanonicalCodecV2.encode(first)
        let secondBytes = try ReferencePlanCanonicalCodecV2.encode(second)
        let expectedRequestOrder = modalities.flatMap { modality in
            inputs.filter { $0.modality == modality }.map(\.id)
        }

        #expect(first.bindings.map(\.demandID) == expectedRequestOrder)
        #expect(first.optionalDrops.isEmpty)
        #expect(firstBytes == secondBytes)
        #expect(
            try ReferencePlanCanonicalCodecV2.decode(
                firstBytes,
                dataRoot: fixture.dataRoot,
                route: route,
                requirement: requirement,
                demandSet: fixture.demandSet,
                graph: fixture.graph,
                candidate: candidate
            ) == first
        )
    }

    @Test("asset graph validation rejects hash drift and symbolic-link escapes")
    func fileDriftAndSymlinkEscape() throws {
        let driftFixture = try makeFixture([
            Input(id: "drift", modality: .image, isRequired: true),
        ])
        defer { driftFixture.remove() }
        let driftPath = driftFixture.dataRoot.appendingPathComponent("inputs/drift.bin")
        try Data("changed".utf8).write(to: driftPath)
        let expected = driftFixture.graph.assets[0].sha256
        let actual = try FileDigest.sha256(of: driftPath)
        #expect(
            throws: ProjectLocalFileError.hashMismatch(
                path: "inputs/drift.bin",
                expected: expected,
                actual: actual
            )
        ) {
            try AssetGraphValidatorV1.validateProjectFiles(
                driftFixture.graph,
                dataRoot: driftFixture.dataRoot
            )
        }

        let linkFixture = try makeFixture([
            Input(id: "linked", modality: .image, isRequired: true),
        ])
        defer { linkFixture.remove() }
        let linkedPath = linkFixture.dataRoot.appendingPathComponent("inputs/linked.bin")
        let escapedPath = linkFixture.projectRoot.appendingPathComponent("escaped.bin")
        try FileManager.default.removeItem(at: linkedPath)
        try Data("asset-linked".utf8).write(to: escapedPath)
        try FileManager.default.createSymbolicLink(
            at: linkedPath,
            withDestinationURL: escapedPath
        )
        #expect(throws: ProjectLocalFileError.symbolicLink("inputs/linked.bin")) {
            try AssetGraphValidatorV1.validateProjectFiles(
                linkFixture.graph,
                dataRoot: linkFixture.dataRoot
            )
        }
    }

    @Test("core first-frame input is a singleton image slot")
    func coreFirstFrameSlotIsSingletonImage() throws {
        let wrongModality = try makeFixture([
            Input(
                id: "first-frame-video",
                modality: .video,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.firstFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame
            ),
        ])
        defer { wrongModality.remove() }
        #expect(throws: AssetGraphValidationError.invalidCoreReference("first-frame-video")) {
            try AssetGraphValidatorV1.validate(
                wrongModality.demandSet,
                against: wrongModality.graph
            )
        }

        let duplicate = try makeFixture([
            Input(
                id: "first-frame-a",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.firstFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame
            ),
            Input(
                id: "first-frame-b",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.firstFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame
            ),
        ])
        defer { duplicate.remove() }
        #expect(throws: AssetGraphValidationError.invalidCoreReference(
            CoreReferenceSemanticJobIDV1.firstFrame
        )) {
            try AssetGraphValidatorV1.validate(duplicate.demandSet, against: duplicate.graph)
        }
    }

    @Test("a chained predecessor reference is the sole required image demand")
    func chainedPredecessorShape() throws {
        let valid = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
        ])
        defer { valid.remove() }
        try AssetGraphValidatorV1.validate(valid.demandSet, against: valid.graph)
        try AssetGraphValidatorV1.validateProjectFiles(
            valid.graph,
            dataRoot: valid.dataRoot
        )

        let withTiming = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
            Input(
                id: "audio-timing",
                modality: .audio,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.audioTiming,
                inputSlotID: CoreReferenceInputSlotIDV1.audioTiming
            ),
        ])
        defer { withTiming.remove() }
        try AssetGraphValidatorV1.validate(
            withTiming.demandSet,
            against: withTiming.graph
        )

        let invalid = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
            Input(id: "extra-reference", modality: .image),
        ])
        defer { invalid.remove() }
        #expect(throws: AssetGraphValidationError.invalidChainedReferencePlan) {
            try AssetGraphValidatorV1.validate(invalid.demandSet, against: invalid.graph)
        }
    }

    @Test("render-frame provenance rejects an opaque proof payload")
    func renderFrameRequiresTypedProof() throws {
        let fixture = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
        ])
        defer { fixture.remove() }
        let source = try #require(fixture.graph.assets.first)
        let proofPath = try #require(source.provenance.sourceProofPath)
        let opaque = Data(#"{"accepted":true}"#.utf8)
        try opaque.write(to: fixture.dataRoot.appendingPathComponent(proofPath))
        let asset = try AssetGraphContentAddressV1.reidentified(AssetGraphNodeV1(
            id: "pending",
            version: source.version,
            path: source.path,
            sha256: source.sha256,
            modality: source.modality,
            entityID: source.entityID,
            canonIDs: source.canonIDs,
            stateID: source.stateID,
            viewID: source.viewID,
            approval: source.approval,
            provenance: AssetProvenanceV1(
                kindID: source.provenance.kindID,
                sourceAssetID: source.provenance.sourceAssetID,
                modelID: source.provenance.modelID,
                promptSHA256: source.provenance.promptSHA256,
                sourceShotID: source.provenance.sourceShotID,
                sourceRoleID: source.provenance.sourceRoleID,
                sourceProofPath: proofPath,
                sourceProofSHA256: FileDigest.sha256(of: opaque),
                recordedAt: source.provenance.recordedAt
            ),
            allowedUseIDs: source.allowedUseIDs,
            durationSeconds: source.durationSeconds
        ))
        let graph = AssetGraphV1(
            id: try AssetGraphContentAddressV1.graphID(
                projectID: fixture.graph.projectID,
                assets: [asset]
            ),
            projectID: fixture.graph.projectID,
            assets: [asset]
        )

        #expect(throws: AssetGraphValidationError.invalidProvenance(asset.id)) {
            try AssetGraphValidatorV1.validateProjectFiles(
                graph,
                dataRoot: fixture.dataRoot
            )
        }
    }

    @Test("render-frame provenance binds the current output and exact last frame")
    func renderFrameBindsCurrentOutputAndLastFrame() throws {
        let fixture = try makeFixture([
            Input(
                id: "predecessor-last-frame",
                modality: .image,
                isRequired: true,
                semanticJobID: CoreReferenceSemanticJobIDV1.predecessorLastFrame,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame,
                expectedSourceShotID: "shot-000"
            ),
        ])
        defer { fixture.remove() }
        try AssetGraphValidatorV1.validateProjectFiles(
            fixture.graph,
            dataRoot: fixture.dataRoot
        )

        let asset = try #require(fixture.graph.assets.first)
        let proofPath = try #require(asset.provenance.sourceProofPath)
        let proofURL = fixture.dataRoot.appendingPathComponent(proofPath)
        let proof = try JSONDecoder().decode(
            RenderShotProvenanceProofV1.self,
            from: Data(contentsOf: proofURL)
        )
        let proofEntry = try #require(proof.renderProofEntry)
        let outputURL = fixture.dataRoot.appendingPathComponent(proofEntry.output)
        try Data("tampered-render".utf8).write(to: outputURL)
        #expect(throws: AssetGraphValidationError.invalidProvenance(
            asset.id
        )) {
            try AssetGraphValidatorV1.validateProjectFiles(
                fixture.graph,
                dataRoot: fixture.dataRoot
            )
        }
        try Data("render-predecessor-last-frame".utf8).write(to: outputURL)

        let lastFrame = try #require(proof.lastFrame)
        let divergentProof = RenderShotProvenanceProofV1(
            project: proof.project,
            phase: proof.phase,
            shotID: proof.shotID,
            renderEntry: proof.renderEntry,
            renderProofEntry: proof.renderProofEntry,
            routingProofEntry: proof.routingProofEntry,
            frames: nil,
            lastFrame: RenderLastFrameProofV1(
                shotID: lastFrame.shotID,
                phase: lastFrame.phase,
                path: "inputs/not-the-current-last-frame.png",
                sha256: lastFrame.sha256,
                sourceOutput: lastFrame.sourceOutput,
                sourceOutputSHA256: lastFrame.sourceOutputSHA256,
                extractedAt: lastFrame.extractedAt
            ),
            outputs: proof.outputs,
            dependencies: proof.dependencies
        )
        let divergentData = try JSONEncoder().encode(divergentProof)
        let divergentSHA256 = FileDigest.sha256(of: divergentData)
        let divergentPath = RenderShotProvenanceProofV1.artifactPath(
            phase: proof.phase,
            shotID: proof.shotID,
            sha256: divergentSHA256
        )
        let divergentURL = fixture.dataRoot.appendingPathComponent(divergentPath)
        try FileManager.default.createDirectory(
            at: divergentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try divergentData.write(to: divergentURL)
        let divergentAsset = try AssetGraphContentAddressV1.reidentified(
            AssetGraphNodeV1(
                id: "pending",
                version: asset.version,
                path: asset.path,
                sha256: asset.sha256,
                modality: asset.modality,
                entityID: asset.entityID,
                canonIDs: asset.canonIDs,
                stateID: asset.stateID,
                viewID: asset.viewID,
                approval: asset.approval,
                provenance: AssetProvenanceV1(
                    kindID: asset.provenance.kindID,
                    sourceAssetID: asset.provenance.sourceAssetID,
                    modelID: asset.provenance.modelID,
                    promptSHA256: asset.provenance.promptSHA256,
                    sourceShotID: asset.provenance.sourceShotID,
                    sourceRoleID: asset.provenance.sourceRoleID,
                    sourceProofPath: divergentPath,
                    sourceProofSHA256: divergentSHA256,
                    recordedAt: asset.provenance.recordedAt
                ),
                allowedUseIDs: asset.allowedUseIDs,
                durationSeconds: asset.durationSeconds
            )
        )
        let divergentGraph = AssetGraphV1(
            id: try AssetGraphContentAddressV1.graphID(
                projectID: fixture.graph.projectID,
                assets: [divergentAsset]
            ),
            projectID: fixture.graph.projectID,
            assets: [divergentAsset]
        )

        #expect(throws: AssetGraphValidationError.invalidProvenance(
            divergentAsset.id
        )) {
            try AssetGraphValidatorV1.validateProjectFiles(
                divergentGraph,
                dataRoot: fixture.dataRoot
            )
        }
    }

    private func planned(
        id: String,
        fixture: Fixture,
        route: ProductionRouteV1,
        requirement: ProductionRequirementV1,
        candidate: ProductionRouteCandidateV1
    ) throws -> ReferencePlanV2 {
        let result = try ReferencePlannerV2.plan(
            id: id,
            dataRoot: fixture.dataRoot,
            route: route,
            requirement: requirement,
            demandSet: fixture.demandSet,
            graph: fixture.graph,
            candidate: candidate
        )
        guard case .plan(let plan) = result else {
            Issue.record("expected a reference plan")
            throw FixtureError.expectedPlan
        }
        return plan
    }

    @Test("immutable input bundles retain strict legacy defaults")
    func immutableInputBundlePaths() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let graphPath = "execution/materialized/shot-001/bundle/asset-graph.v1.json"
        let demandPath = "execution/materialized/shot-001/bundle/demands.v1.json"
        let graphData = try AssetGraphCanonicalCodecV1.encode(fixture.graph)
        let demand = ReferenceDemandSetV1(id: fixture.demandSet.id, projectID: fixture.graph.projectID,
            shotID: fixture.demandSet.shotID,
            assetGraph: .init(id: fixture.graph.id, role: AssetGraphV1.artifactRole, path: graphPath, sha256: FileDigest.sha256(of: graphData)), demands: [])
        let requirement = makeRequirement()
        let candidate = makeCandidate(offeringID: "available")
        guard case .matched(let route, _) = try ProductionRequirementResolverV1.resolve(requirement: requirement,
            demandSet: demand, assetGraph: fixture.graph, dataRoot: fixture.dataRoot, candidates: [candidate], assetGraphPath: graphPath),
              case .plan(let plan) = try ReferencePlannerV2.plan(id: "plan", dataRoot: fixture.dataRoot, route: route,
                requirement: requirement, demandSet: demand, graph: fixture.graph, candidate: candidate,
                assetGraphPath: graphPath, demandSetPath: demandPath) else { Issue.record("expected an immutable input plan"); return }
        #expect(plan.demandSet.path == demandPath)
        try ReferencePlannerV2.validate(plan, dataRoot: fixture.dataRoot, route: route, requirement: requirement,
            demandSet: demand, graph: fixture.graph, candidate: candidate, assetGraphPath: graphPath, demandSetPath: demandPath)
        #expect(throws: AssetGraphValidationError.assetGraphMismatch) {
            try ProductionRequirementResolverV1.resolve(requirement: requirement, demandSet: demand,
                assetGraph: fixture.graph, dataRoot: fixture.dataRoot, candidates: [candidate])
        }
        #expect(throws: ReferencePlanValidationErrorV2.demandBindingMismatch) {
            try ReferencePlannerV2.validate(plan, dataRoot: fixture.dataRoot, route: route, requirement: requirement,
                demandSet: demand, graph: fixture.graph, candidate: candidate)
        }
    }

    @Test("planned first frames are capacity declarations, never fabricated graph assets")
    func plannedRouteNeedsNoFictitiousImage() throws {
        let fixture = try makeFixture([])
        defer { fixture.remove() }
        let requirement = makeRequirement(requiresFirstFrame: true)
        let demand = ReferenceDemandSetV1(id: fixture.demandSet.id, projectID: fixture.graph.projectID,
            shotID: fixture.demandSet.shotID, assetGraph: fixture.demandSet.assetGraph,
            demands: [.init(id: "future-first", assetID: "recipe.first-frame", modality: .image,
                semanticJobID: CoreReferenceSemanticJobIDV1.firstFrame, isRequired: true, priority: 0,
                inputSlotID: CoreReferenceInputSlotIDV1.firstFrame, modeID: "text-to-video")])
        let slot = ProductionInputSlotCapabilityV1(id: CoreReferenceInputSlotIDV1.firstFrame, modality: .image,
            modeIDs: ["text-to-video"], requestOrder: 0, countsTowardModalityBudget: false,
            countsTowardTotalBudget: false, countsTowardCombinedDuration: false)
        func candidate(_ supported: Bool) -> ProductionRouteCandidateV1 {
            .init(capabilities: makeCapabilities(offeringID: "available", firstFrame: supported),
                providerActivated: true, liveAvailable: true, inputSlots: [slot])
        }
        guard case .matched = try ProductionRequirementResolverV1.plannedRoute(requirement: requirement,
            demandSet: demand, assetGraph: fixture.graph, candidate: candidate(true)) else { Issue.record("expected planned capacity"); return }
        #expect(fixture.graph.assets.isEmpty)
        #expect(throws: AssetGraphValidationError.unknownAsset("recipe.first-frame")) {
            try AssetGraphValidatorV1.validate(demand, against: fixture.graph)
        }
        guard case .noMatch(let missing) = try ProductionRequirementResolverV1.plannedRoute(requirement: requirement,
            demandSet: demand, assetGraph: fixture.graph, candidate: candidate(false)) else { Issue.record("missing capacity must fail"); return }
        #expect(missing.evaluations.flatMap(\.deficits).contains { $0.code == .firstFrameUnsupported })
    }

    private func makeRequirement(
        visibleEntityCount: Int = 0,
        referenceDemandIDs: [String] = [],
        duration: RequestedDurationV1? = nil,
        resolution: String? = nil,
        aspectRatio: String? = nil,
        requiresOutputAudio: Bool = false,
        requiresFirstFrame: Bool = false,
        requiresLastFrame: Bool = false,
        sourceVideoAssetID: String? = nil,
        productionProfileRequirementIDs: [String] = [],
        qualityTarget: String? = nil
    ) -> ProductionRequirementV1 {
        ProductionRequirementV1(
            modalityID: "video",
            modeIDs: ["text-to-video"],
            visibleEntityCount: visibleEntityCount,
            referenceDemandIDs: referenceDemandIDs,
            requiresFirstFrame: requiresFirstFrame,
            requiresLastFrame: requiresLastFrame,
            sourceVideoAssetID: sourceVideoAssetID,
            duration: duration,
            resolution: resolution,
            aspectRatio: aspectRatio,
            requiresOutputAudio: requiresOutputAudio,
            productionProfileRequirementIDs: productionProfileRequirementIDs,
            qualityTarget: qualityTarget
        )
    }

    private func makeCandidate(
        offeringID: String,
        providerActivated: Bool = true,
        liveAvailable: Bool = true,
        qualityScore: Double = 0,
        visibleEntityCount: Int = 10
    ) -> ProductionRouteCandidateV1 {
        ProductionRouteCandidateV1(
            capabilities: makeCapabilities(
                offeringID: offeringID,
                visibleEntityCount: visibleEntityCount
            ),
            providerActivated: providerActivated,
            liveAvailable: liveAvailable,
            qualityScore: qualityScore
        )
    }

    private func makePlanningCandidate(
        offeringID: String,
        visibleEntityCount: Int = 10,
        imageCount: Int = 0,
        videoCount: Int = 0,
        audioCount: Int = 0,
        totalCount: Int = 0,
        combinedVideoSeconds: Double? = nil,
        combinedAudioSeconds: Double? = nil,
        firstFrame: Bool = false
    ) -> ProductionRouteCandidateV1 {
        ProductionRouteCandidateV1(
            capabilities: makeCapabilities(
                offeringID: offeringID,
                visibleEntityCount: visibleEntityCount,
                imageCount: imageCount,
                videoCount: videoCount,
                audioCount: audioCount,
                totalCount: totalCount,
                combinedVideoSeconds: combinedVideoSeconds,
                combinedAudioSeconds: combinedAudioSeconds,
                firstFrame: firstFrame
            ),
            providerActivated: true,
            liveAvailable: true,
            inputSlots: AssetPhysicalModalityV1.allCases.enumerated().map { index, modality in
                ProductionInputSlotCapabilityV1(
                    id: "reference.\(modality.rawValue)",
                    modality: modality,
                    modeIDs: ["text-to-video"],
                    requestOrder: index,
                    countsTowardModalityBudget: true,
                    countsTowardTotalBudget: true,
                    countsTowardCombinedDuration: true
                )
            }
        )
    }

    private func makeCapabilities(
        offeringID: String,
        visibleEntityCount: Int = 10,
        imageCount: Int = 0,
        videoCount: Int = 0,
        audioCount: Int = 0,
        totalCount: Int = 0,
        combinedVideoSeconds: Double? = nil,
        combinedAudioSeconds: Double? = nil,
        firstFrame: Bool = false
    ) -> ResolvedOfferingCapabilityProfileV1 {
        var integers: [String: ResolvedCapabilityValueV1<Int>] = [
            CapabilityFieldIDV1.visibleCharacters: value(visibleEntityCount),
            CapabilityFieldIDV1.referenceImages: value(imageCount),
            CapabilityFieldIDV1.referenceVideos: value(videoCount),
            CapabilityFieldIDV1.referenceAudios: value(audioCount),
            CapabilityFieldIDV1.totalReferences: value(totalCount),
        ]
        integers["video.reference_geometry"] = value(0)
        var decimals: [String: ResolvedCapabilityValueV1<Double>] = [
            CapabilityFieldIDV1.durationMinimum: value(1),
            CapabilityFieldIDV1.durationMaximum: value(30),
        ]
        if let combinedVideoSeconds {
            decimals[CapabilityFieldIDV1.combinedVideoReferenceSeconds] = value(
                combinedVideoSeconds
            )
        }
        if let combinedAudioSeconds {
            decimals[CapabilityFieldIDV1.combinedAudioReferenceSeconds] = value(
                combinedAudioSeconds
            )
        }
        let profile = ResolvedCapabilityProfileV1(
            requestedIdentity: nil,
            resolvedIdentity: nil,
            defensiveProfileID: nil,
            researchNeeded: false,
            fields: ResolvedCapabilityFieldsV1(
                integers: integers,
                decimals: decimals,
                booleans: [
                    CapabilityFieldIDV1.nativeAudio: value(true),
                    CapabilityFieldIDV1.firstFrame: value(firstFrame),
                ],
                strings: [
                    CapabilityFieldIDV1.modes: value(["text-to-video"]),
                    CapabilityFieldIDV1.resolutions: value(["1080p"]),
                    CapabilityFieldIDV1.aspectRatios: value(["16:9"]),
                ]
            )
        )
        return ResolvedOfferingCapabilityProfileV1(
            offering: CapabilityOfferingIdentityV1(
                providerID: "fixture-provider",
                offeringID: offeringID,
                endpointID: "\(offeringID)-endpoint",
                catalogModelID: "fixture/\(offeringID)",
                modality: .video
            ),
            intrinsic: profile,
            effective: profile
        )
    }

    private func value<Value>(_ value: Value) -> ResolvedCapabilityValueV1<Value>
    where Value: Codable & Sendable & Equatable {
        ResolvedCapabilityValueV1(
            value: value,
            semantics: .hardAPILimit,
            origin: ResolvedCapabilityOriginV1(
                kind: .exact,
                profileID: "fixture-profile"
            ),
            evidence: []
        )
    }

    private func makeRoute(
        requirement: ProductionRequirementV1,
        candidate: ProductionRouteCandidateV1
    ) -> ProductionRouteV1 {
        let fingerprints = try! ProductionRequirementResolverV1.fingerprints(
            requirement: requirement,
            candidate: candidate
        )
        return ProductionRouteV1(
            id: "route-shot-001",
            projectID: "project-fixture",
            shotID: "shot-001",
            offering: candidate.capabilities.offering,
            capabilitySnapshot: ProductionRouteCapabilitySnapshotV1(candidate: candidate),
            requirementSHA256: fingerprints.requirementSHA256,
            capabilitiesSHA256: fingerprints.capabilitiesSHA256,
            routeSHA256: fingerprints.routeSHA256,
            researchNeeded: false,
            qualityScore: 0,
            preferenceScore: 0,
            estimatedCost: nil,
            estimatedLatencySeconds: nil
        )
    }

    private func makeFixture(_ inputs: [Input]) throws -> Fixture {
        let projectRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let dataRoot = projectRoot.appendingPathComponent("pipeline")
        let inputRoot = dataRoot.appendingPathComponent("inputs")
        let proofRoot = dataRoot.appendingPathComponent(PipelineLayout.rendersDir)
        try FileManager.default.createDirectory(
            at: inputRoot,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: proofRoot,
            withIntermediateDirectories: true
        )
        let assets = try inputs.map { input -> AssetGraphNodeV1 in
            let path = "inputs/\(input.id).bin"
            let url = dataRoot.appendingPathComponent(path)
            let data = Data("asset-\(input.id)".utf8)
            try data.write(to: url)
            var proofPath: String?
            var proofData: Data?
            if let sourceShotID = input.expectedSourceShotID {
                let phase = "preview"
                let outputPath = "inputs/\(input.id)-render.mp4"
                let outputData = Data("render-\(input.id)".utf8)
                try outputData.write(
                    to: dataRoot.appendingPathComponent(outputPath)
                )
                let outputSHA256 = FileDigest.sha256(of: outputData)
                let assetSHA256 = FileDigest.sha256(of: data)
                let renderEntry = RenderEntry(
                    shotId: sourceShotID,
                    phase: phase,
                    status: .rendered,
                    output: outputPath,
                    updatedAt: "2026-08-31T00:00:00Z",
                    lastFramePath: path
                )
                let renderProof = RenderProofEntry(
                    shotId: sourceShotID,
                    output: outputPath,
                    outputSha256: outputSHA256,
                    providerPrompt: "Compiled fixture prompt.",
                    generationModel: "fixture-model"
                )
                let lastFrame = RenderLastFrameProofV1(
                    shotID: sourceShotID,
                    phase: phase,
                    path: path,
                    sha256: assetSHA256,
                    sourceOutput: outputPath,
                    sourceOutputSHA256: outputSHA256,
                    extractedAt: "2026-08-31T00:00:00Z"
                )
                let outputs = [
                    RenderPublishedArtifactV1(
                        path: outputPath,
                        sha256: outputSHA256
                    ),
                    RenderPublishedArtifactV1(
                        path: path,
                        sha256: assetSHA256
                    ),
                ].sorted {
                    if $0.path != $1.path { return $0.path < $1.path }
                    return $0.sha256 < $1.sha256
                }
                let proof = RenderShotProvenanceProofV1(
                    project: "project-fixture",
                    phase: phase,
                    shotID: sourceShotID,
                    renderEntry: renderEntry,
                    renderProofEntry: renderProof,
                    routingProofEntry: Data("fixture-routing-\(input.id)".utf8),
                    frames: nil,
                    lastFrame: lastFrame,
                    outputs: outputs
                )
                let encodedProof = try JSONEncoder().encode(proof)
                let proofSHA256 = FileDigest.sha256(of: encodedProof)
                let immutablePath = RenderShotProvenanceProofV1.artifactPath(
                    phase: phase,
                    shotID: sourceShotID,
                    sha256: proofSHA256
                )
                let immutableURL = dataRoot.appendingPathComponent(immutablePath)
                try FileManager.default.createDirectory(
                    at: immutableURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try encodedProof.write(to: immutableURL)
                proofPath = immutablePath
                proofData = encodedProof
            }
            return try AssetGraphContentAddressV1.reidentified(AssetGraphNodeV1(
                id: "pending",
                version: 1,
                path: path,
                sha256: FileDigest.sha256(of: data),
                modality: input.modality,
                approval: .approved,
                provenance: AssetProvenanceV1(
                    kindID: input.expectedSourceShotID == nil
                        ? "fixture.import"
                        : CoreAssetProvenanceKindIDV1.renderFrame,
                    sourceShotID: input.expectedSourceShotID,
                    sourceRoleID: input.expectedSourceShotID == nil
                        ? nil
                        : CoreReferenceSemanticJobIDV1.lastFrame,
                    sourceProofPath: proofPath,
                    sourceProofSHA256: proofData.map { FileDigest.sha256(of: $0) },
                    recordedAt: "2026-08-31T00:00:00Z"
                ),
                allowedUseIDs: [input.semanticJobID],
                durationSeconds: input.assetDurationSeconds
            ))
        }
        let graph = AssetGraphV1(
            id: try AssetGraphContentAddressV1.graphID(
                projectID: "project-fixture",
                assets: assets
            ),
            projectID: "project-fixture",
            assets: assets
        )
        let graphData = try AssetGraphCanonicalCodecV1.encode(graph)
        let assetIDByInputID = Dictionary(uniqueKeysWithValues: zip(inputs, assets).map {
            ($0.0.id, $0.1.id)
        })
        let demands = inputs.map { input in
            ReferenceDemandV1(
                id: input.id,
                assetID: assetIDByInputID[input.id]!,
                modality: input.modality,
                semanticJobID: input.semanticJobID,
                isRequired: input.isRequired,
                priority: input.priority,
                preservationScopeIDs: input.preservationScopeIDs,
                exclusionDemandIDs: input.exclusions,
                inputSlotID: input.inputSlotID,
                modeID: input.modeID,
                durationSeconds: input.durationSeconds,
                expectedSourceShotID: input.expectedSourceShotID
            )
        }
        let demandSet = ReferenceDemandSetV1(
            id: "reference-demands-shot-001",
            projectID: graph.projectID,
            shotID: "shot-001",
            assetGraph: CanonicalArtifactReferenceV1(
                id: graph.id,
                role: AssetGraphV1.artifactRole,
                path: PipelineLayout.assetGraphFile,
                sha256: FileDigest.sha256(of: graphData)
            ),
            demands: demands
        )
        return Fixture(
            projectRoot: projectRoot,
            dataRoot: dataRoot,
            graph: graph,
            demandSet: demandSet
        )
    }

    private struct Input {
        let id: String
        let modality: AssetPhysicalModalityV1
        let isRequired: Bool
        let semanticJobID: String
        let priority: Int
        let preservationScopeIDs: [String]
        let exclusions: [String]
        let inputSlotID: String
        let modeID: String
        let durationSeconds: Double?
        let assetDurationSeconds: Double?
        let expectedSourceShotID: String?

        init(
            id: String,
            modality: AssetPhysicalModalityV1,
            isRequired: Bool = false,
            semanticJobID: String = "fixture.reference",
            priority: Int = 0,
            preservationScopeIDs: [String] = [],
            exclusions: [String] = [],
            inputSlotID: String? = nil,
            modeID: String = "text-to-video",
            durationSeconds: Double? = nil,
            assetDurationSeconds: Double? = nil,
            expectedSourceShotID: String? = nil
        ) {
            self.id = id
            self.modality = modality
            self.isRequired = isRequired
            self.semanticJobID = semanticJobID
            self.priority = priority
            self.preservationScopeIDs = preservationScopeIDs
            self.exclusions = exclusions
            self.inputSlotID = inputSlotID ?? "reference.\(modality.rawValue)"
            self.modeID = modeID
            self.durationSeconds = durationSeconds
            self.assetDurationSeconds = assetDurationSeconds ?? durationSeconds
            self.expectedSourceShotID = expectedSourceShotID
        }
    }

    private struct Fixture {
        let projectRoot: URL
        let dataRoot: URL
        let graph: AssetGraphV1
        let demandSet: ReferenceDemandSetV1

        var demandIDs: [String] { demandSet.demands.map(\.id) }

        func remove() {
            try? FileManager.default.removeItem(at: projectRoot)
        }
    }

    private enum FixtureError: Error {
        case expectedPlan
    }
}
