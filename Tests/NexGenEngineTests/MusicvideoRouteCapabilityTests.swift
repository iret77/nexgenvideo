import Foundation
import Testing
@testable import MusicvideoPlugin
@testable import NexGenEngine

@Suite("Musicvideo selected-route capabilities")
struct MusicvideoRouteCapabilityTests {
    static let unknownOffering = CapabilityOfferingIdentityV1(
        providerID: "fal", offeringID: "fal/api/vendor/new-video/vendor/new-video",
        endpointID: "vendor/new-video", catalogModelID: "fal-new-video", modality: .video
    )
    static let knownFamilyOffering = CapabilityOfferingIdentityV1(
        providerID: "fal", offeringID: "fal/api/bytedance/seedance-2.0/image-to-video",
        endpointID: "bytedance/seedance-2.0/image-to-video", catalogModelID: "fal-seedance-2", modality: .video
    )
    static let cleanPrompt = "a woman walks slowly through warm golden hour, long soft shadows on the floor"

    struct RouteCaps {
        var maxDuration: Double? = 8
        var firstFrame: Bool? = true
        var lastFrame: Bool? = false
        var ratios: [String]? = ["16:9"]
        var visibleCharacters: Int? = 4
    }

    static func profile(
        _ caps: RouteCaps,
        offering: CapabilityOfferingIdentityV1
    ) -> ResolvedOfferingCapabilityProfileV1 {
        let origin = ResolvedCapabilityOriginV1(kind: .exact, profileID: "test-route")
        func value<V: Codable & Sendable & Equatable>(_ value: V) -> ResolvedCapabilityValueV1<V> {
            ResolvedCapabilityValueV1(value: value, semantics: .hardAPILimit, origin: origin, evidence: [])
        }
        var fields = ResolvedCapabilityFieldsV1()
        if let first = caps.firstFrame { fields.booleans[CapabilityFieldIDV1.firstFrame] = value(first) }
        if let last = caps.lastFrame { fields.booleans[CapabilityFieldIDV1.lastFrame] = value(last) }
        if let maximum = caps.maxDuration { fields.decimals[CapabilityFieldIDV1.durationMaximum] = value(maximum) }
        if let ratios = caps.ratios { fields.strings[CapabilityFieldIDV1.aspectRatios] = value(ratios) }
        if let count = caps.visibleCharacters { fields.integers[CapabilityFieldIDV1.visibleCharacters] = value(count) }
        let resolved = ResolvedCapabilityProfileV1(
            requestedIdentity: nil, resolvedIdentity: nil, defensiveProfileID: nil,
            researchNeeded: false, fields: fields
        )
        return ResolvedOfferingCapabilityProfileV1(offering: offering, intrinsic: resolved, effective: resolved)
    }

    static func currentRequirement(seconds: Double = 12) -> GenerationRequirementV1 {
        GenerationRequirementV1(
            modalityID: "video", modeIDs: ["image-to-video"], visibleEntityCount: 1,
            duration: RequestedDurationV1(preferredSeconds: seconds)
        )
    }

    /// `storedCaps` replaces the persisted snapshot while the fingerprints keep describing `caps`.
    static func route(
        _ caps: RouteCaps = RouteCaps(),
        offering: CapabilityOfferingIdentityV1 = MusicvideoRouteCapabilityTests.unknownOffering,
        requirement: GenerationRequirementV1 = MusicvideoRouteCapabilityTests.currentRequirement(),
        schema: String = productionRouteV1Schema,
        storedCaps: RouteCaps? = nil
    ) throws -> ProductionRouteV1 {
        let candidate = ProductionRouteCandidateV1(
            capabilities: profile(caps, offering: offering), providerActivated: true, liveAvailable: true
        )
        let fingerprints = try ProductionRequirementResolverV1.fingerprints(
            requirement: requirement, candidate: candidate
        )
        let stored = storedCaps.map {
            ProductionRouteCandidateV1(
                capabilities: profile($0, offering: offering), providerActivated: true, liveAvailable: true
            )
        } ?? candidate
        return ProductionRouteV1(
            schema: schema, id: "route-s001", projectID: "proj", shotID: "s001", offering: offering,
            capabilitySnapshot: ProductionRouteCapabilitySnapshotV1(candidate: stored),
            requirementSHA256: fingerprints.requirementSHA256,
            capabilitiesSHA256: fingerprints.capabilitiesSHA256,
            routeSHA256: fingerprints.routeSHA256, researchNeeded: false, qualityScore: 0,
            preferenceScore: 0, estimatedCost: nil, estimatedLatencySeconds: nil
        )
    }

    static func project(route: ProductionRouteV1? = nil, routeBytes: Data? = nil) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let planURL = PipelineLayout.url(PipelineLayout.executionPlanFile, in: root)
        try FileManager.default.createDirectory(
            at: planURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let plan = ExecutionPlanV1(
            id: "plan-001", projectID: "proj",
            creativeContext: CanonicalArtifactReferenceV1(
                id: ExecutionPlanV1.creativeContextArtifactID,
                role: ExecutionPlanV1.creativeContextArtifactRole,
                path: PipelineLayout.creativeContextFile,
                sha256: String(repeating: "a", count: 64)
            ),
            shots: [ExecutionShotV1(
                id: "s001", sourceMode: .generated,
                startState: ExecutionStateV1(summary: "The performer waits."),
                endState: ExecutionStateV1(summary: "The performer has turned."),
                primaryAction: "The performer turns.",
                camera: ExecutionCameraPlanV1(movementID: "core.static"),
                renderability: .green,
                acceptance: [ExecutionAcceptanceCriterionV1(
                    id: "accept-001", requirement: "The turn reads.", severity: "required"
                )],
                generationRequirement: currentRequirement()
            )]
        )
        try ExecutionPlanCanonicalCodec.encode(plan).write(to: planURL)
        var bytes = routeBytes
        if bytes == nil, let route { bytes = try ReferencePlanCanonicalCodecV2.encode(route) }
        if let bytes {
            let routeURL = PipelineLayout.url(PipelineLayout.productionRouteFile(shotID: "s001"), in: root)
            try FileManager.default.createDirectory(
                at: routeURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try bytes.write(to: routeURL)
        }
        return root
    }

    static func shot(
        duration: Double,
        strategy: KeyframeStrategy,
        characters: Int = 0,
        movement: CameraMovement? = nil
    ) throws -> Shot {
        let refs = (0..<characters).map { "c\($0 + 1)" }
        guard let movement else {
            return try Shot(
                id: "s001", section: "verse", timeStart: 0, timeEnd: duration, durationS: duration,
                type: .performance, description: "d", visualPrompt: cleanPrompt, mood: "m",
                characterRefs: refs, keyframeStrategy: strategy
            )
        }
        let plan = try ShotProductionPlan(
            primaryAction: "The performer waits.", cameraMovement: movement, renderability: .green
        )
        return try Shot(
            id: "s001", section: "verse", timeStart: 0, timeEnd: duration, durationS: duration,
            type: .performance, description: "d", visualPrompt: cleanPrompt, mood: "m",
            characterRefs: refs, keyframeStrategy: strategy, productionPlan: plan
        )
    }

    static func context(_ shot: Shot, root: URL?, brief: Brief? = nil) throws -> AuditContext {
        let shotlist = try Shotlist(
            schema_: shotlistSchemaVersion, mode: .beat, project: "proj",
            song: try Song(title: "t", audioPath: "audio/s.wav", analysisPath: "analysis/s.json",
                           bpm: 120, tempoMultiplier: 1, durationS: 180),
            generated: "t", generator: "g", shots: [shot]
        )
        return AuditContext(shotlist: shotlist, brief: brief, extra: root.map { ["data_root": $0.path] })
    }

    static func brief() throws -> Brief {
        try Brief(
            project: "proj", generated: "2026-12-03T00:00:00Z", mission: .artPiece,
            targetPlatform: "Festival", aspectRatio: .landscape16x9, projectMode: "section",
            budgetEur: 50, conceptType: .narrative, visualMedium: .liveActionRealistic,
            tone: [.quiet], figures: .othersOnly, lyricsIntegration: .metaphorical
        )
    }

    @Test("a selected route beyond its maximum duration is truncated at the route's value")
    func routeMaximumDuration() throws {
        let shot = try Self.shot(duration: 12, strategy: .start)
        let root = try Self.project(route: try Self.route(RouteCaps(maxDuration: 8)))
        defer { try? FileManager.default.removeItem(at: root) }

        let findings = try MusicvideoChecks.compatibilityCheck(Self.context(shot, root: root))
        let truncated = try #require(findings.first { $0.code == "DURATION_TRUNCATED" })
        #expect(truncated.shotId == "s001")
        #expect(truncated.level == .warn)
        #expect(truncated.message.contains("fal-new-video max=8.0s"))

        let familyOnly = try MusicvideoChecks.compatibilityCheck(Self.context(shot, root: nil))
        #expect(!familyOnly.contains { $0.code == "DURATION_TRUNCATED" })
    }

    @Test("a selected route without an end keyframe blocks a start_end shot")
    func routeWithoutEndKeyframe() throws {
        let shot = try Self.shot(duration: 6, strategy: .startEnd)
        let root = try Self.project(route: try Self.route(RouteCaps(lastFrame: false)))
        defer { try? FileManager.default.removeItem(at: root) }

        let findings = try MusicvideoChecks.compatibilityCheck(Self.context(shot, root: root))
        let blocked = try #require(findings.first { $0.code == "KEYFRAME_END_NOT_SUPPORTED" })
        #expect(blocked.level == .error)
        #expect(blocked.shotId == "s001")
        #expect(blocked.message.contains("fal-new-video"))

        let familyOnly = try MusicvideoChecks.compatibilityCheck(Self.context(shot, root: nil))
        #expect(!familyOnly.contains { $0.code == "KEYFRAME_END_NOT_SUPPORTED" })
    }

    @Test("a route that publishes no keyframe or ratio facts gets no keyframe or ratio finding")
    func unpublishedRouteFacts() throws {
        let shot = try Self.shot(duration: 6, strategy: .startEnd)
        let root = try Self.project(route: try Self.route(RouteCaps(firstFrame: nil, lastFrame: nil, ratios: nil)))
        defer { try? FileManager.default.removeItem(at: root) }

        let codes = Set(try MusicvideoChecks.compatibilityCheck(
            Self.context(shot, root: root, brief: try Self.brief())
        ).map(\.code))
        #expect(!codes.contains("KEYFRAME_END_NOT_SUPPORTED"))
        #expect(!codes.contains("RATIO_NOT_SUPPORTED"))
        #expect(!codes.contains("PRODUCTION_ROUTE_UNREADABLE"))
    }

    @Test("a selected route's aspect ratios decide RATIO_NOT_SUPPORTED")
    func routeAspectRatios() throws {
        let shot = try Self.shot(duration: 6, strategy: .start)
        let root = try Self.project(route: try Self.route(RouteCaps(ratios: ["9:16"])))
        defer { try? FileManager.default.removeItem(at: root) }

        let findings = try MusicvideoChecks.compatibilityCheck(
            Self.context(shot, root: root, brief: try Self.brief())
        )
        let ratio = try #require(findings.first { $0.code == "RATIO_NOT_SUPPORTED" })
        #expect(ratio.message.contains("fal-new-video"))

        let familyOnly = try MusicvideoChecks.compatibilityCheck(
            Self.context(shot, root: nil, brief: try Self.brief())
        )
        #expect(!familyOnly.contains { $0.code == "RATIO_NOT_SUPPORTED" })
    }

    @Test("an unknown family without a selected route gets the generic checks")
    func unknownFamilyWithoutRoute() throws {
        let ctx = try Self.context(
            Self.shot(duration: 40, strategy: .startEnd, characters: 5), root: nil, brief: try Self.brief()
        )
        let unknown = ShotCapabilityResolver.resolve(ctx, familyModel: { _ in "vendor/unknown-video" })
        #expect(unknown == [.generic])
        let findings = MusicvideoChecks.compatibilityFindings(ctx, resolutions: unknown)
        #expect(!findings.contains { $0.code == "UNKNOWN_MODEL" })
        #expect(findings.isEmpty)

        let known = ShotCapabilityResolver.resolve(ctx, familyModel: { _ in "gen3a_turbo" })
        let familyCodes = Set(MusicvideoChecks.compatibilityFindings(ctx, resolutions: known).map(\.code))
        #expect(familyCodes.isSuperset(of: ["DURATION_TRUNCATED", "KEYFRAME_END_NOT_SUPPORTED", "TOO_MANY_CHARACTERS"]))
    }

    @Test("selected route data that cannot be verified fails closed")
    func unreadableRouteFailsClosed() throws {
        let shot = try Self.shot(duration: 12, strategy: .start)
        let cases = [
            Data("not a production route".utf8),
            try ReferencePlanCanonicalCodecV2.encode(Self.route(schema: "production-route/v0")),
            try ReferencePlanCanonicalCodecV2.encode(Self.route(RouteCaps(maxDuration: 8),
                                                                storedCaps: RouteCaps(maxDuration: 20))),
        ]
        for bytes in cases {
            let root = try Self.project(routeBytes: bytes)
            defer { try? FileManager.default.removeItem(at: root) }
            let ctx = try Self.context(shot, root: root)
            guard case .some(.unreadable) = ShotCapabilityResolver.resolve(ctx).first else {
                Issue.record("route bytes were accepted as a verified selection")
                continue
            }
            let findings = try MusicvideoChecks.compatibilityCheck(ctx)
            #expect(findings.contains {
                $0.code == "PRODUCTION_ROUTE_UNREADABLE" && $0.level == .error && $0.shotId == "s001"
            })
        }
    }

    @Test("a route resolved for an earlier requirement is not the current selection")
    func staleRouteFallsBackToFamilyRules() throws {
        let shot = try Self.shot(duration: 12, strategy: .start)
        let stale = try Self.route(RouteCaps(maxDuration: 8), requirement: Self.currentRequirement(seconds: 8))
        let root = try Self.project(route: stale)
        defer { try? FileManager.default.removeItem(at: root) }

        let ctx = try Self.context(shot, root: root)
        let selected = try #require(ShotCapabilityResolver.resolve(ctx).first?.capabilities)
        #expect(selected.label != Self.unknownOffering.catalogModelID)
        let codes = Set(try MusicvideoChecks.compatibilityCheck(ctx).map(\.code))
        #expect(!codes.contains("PRODUCTION_ROUTE_UNREADABLE"))
        #expect(!codes.contains("DURATION_TRUNCATED"))
    }

    @Test("pack family rules add their character-stability limit only to a known family's route")
    func familyRulesAddToKnownRoute() throws {
        let shot = try Self.shot(duration: 6, strategy: .start, characters: 5)
        let wide = RouteCaps(visibleCharacters: 6)

        let knownRoot = try Self.project(route: try Self.route(wide, offering: Self.knownFamilyOffering))
        defer { try? FileManager.default.removeItem(at: knownRoot) }
        let known = try MusicvideoChecks.compatibilityCheck(Self.context(shot, root: knownRoot))
        let crowded = try #require(known.first { $0.code == "TOO_MANY_CHARACTERS" })
        #expect(crowded.message.contains("fal-seedance-2 stable max 4"))

        let unknownRoot = try Self.project(route: try Self.route(wide))
        defer { try? FileManager.default.removeItem(at: unknownRoot) }
        let unknown = try MusicvideoChecks.compatibilityCheck(Self.context(shot, root: unknownRoot))
        #expect(!unknown.contains { $0.code == "TOO_MANY_CHARACTERS" })
        #expect(!unknown.contains { $0.code == "UNKNOWN_MODEL" })
    }

    @Test("invalid pack family rules fail closed")
    func invalidFamilyRulesFailClosed() throws {
        let ctx = try Self.context(Self.shot(duration: 6, strategy: .start), root: nil)
        let codes = MusicvideoChecks.compatibilityFindings(ctx, resolutions: [.generic], familyRulesValid: false)
            .map(\.code)
        #expect(codes == ["MODEL_RULES_UNREADABLE"])
        #expect(MusicvideoChecks.compatibilityFindings(ctx, resolutions: [.generic]).isEmpty)
    }

    @Test("Seedance duration discipline follows the selected route")
    func seedanceDurationFollowsRoute() throws {
        let shot = try Self.shot(duration: 12, strategy: .start)
        let root = try Self.project(route: try Self.route(RouteCaps(maxDuration: 8)))
        defer { try? FileManager.default.removeItem(at: root) }

        let routed = try MusicvideoChecks.seedanceDisciplineCheck(Self.context(shot, root: root))
        #expect(routed.map(\.code) == ["SHOT_OVER_SEEDANCE_CAP"])
        #expect(try MusicvideoChecks.seedanceDisciplineCheck(Self.context(shot, root: nil)).isEmpty)
    }

    @Test("expanding-camera advice follows the selected route's end-keyframe support")
    func expandingCameraFollowsRoute() throws {
        let shot = try Self.shot(duration: 6, strategy: .start, movement: .pan)
        let root = try Self.project(route: try Self.route(RouteCaps(lastFrame: false)))
        defer { try? FileManager.default.removeItem(at: root) }

        let routed = try MusicvideoChecks.expandingCameraCheck(Self.context(shot, root: root)).map(\.code)
        #expect(routed == ["EXPANDING_CAMERA_NO_END_KEYFRAME_SUPPORT"])
        let familyOnly = try MusicvideoChecks.expandingCameraCheck(Self.context(shot, root: nil)).map(\.code)
        #expect(familyOnly == ["EXPANDING_CAMERA_NEEDS_END_FRAME"])
    }
}
