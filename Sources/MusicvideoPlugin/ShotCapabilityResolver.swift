import Foundation
import NexGenEngine

struct ShotModelCapabilities: Equatable {
    let label: String
    let maxDurationS: Double?
    let minimumDurationS: Double?
    let supportsKeyframeStart: Bool?
    let supportsKeyframeEnd: Bool?
    let supportedRatios: [String]?
    let maxCharactersInFrame: Int?
}

enum ShotCapabilityResolution: Equatable {
    case resolved(ShotModelCapabilities)
    case generic
    case unreadable(String)

    var capabilities: ShotModelCapabilities? {
        if case .resolved(let capabilities) = self { return capabilities }
        return nil
    }
}

/// Per shot: the current selected route's snapshot plus pack family rules, else the family rules alone.
enum ShotCapabilityResolver {
    static func resolve(
        _ ctx: AuditContext,
        familyModel: (Shot) -> String = { CostsConfig.bundledDefault.runwayModel(for: $0, phase: .final) },
        family: (String) -> ShotModelCapabilities? = { ShotCapabilityResolver.familyRules($0) }
    ) -> [ShotCapabilityResolution] {
        let rootPath = ctx.extra?["data_root"] ?? ""
        let dataRoot = rootPath.isEmpty ? nil : URL(fileURLWithPath: rootPath)
        var loadedPlan: ExecutionPlanV1?
        return ctx.shotlist.shots.map { shot -> ShotCapabilityResolution in
            let state: RouteState
            if let dataRoot {
                state = selectedRoute(for: shot, projectID: ctx.shotlist.project, dataRoot: dataRoot) {
                    if let loadedPlan { return loadedPlan }
                    let url = try ProjectLocalFile.resolve(PipelineLayout.executionPlanFile, dataRoot: dataRoot)
                    let plan = try ExecutionPlanCanonicalCodec.decodePlan(Data(contentsOf: url))
                    loadedPlan = plan
                    return plan
                }
            } else {
                state = .none
            }
            switch state {
            case .unreadable(let reason):
                return .unreadable(reason)
            case .current(let route):
                return .resolved(capabilities(of: route, family: family))
            case .none:
                return family(familyModel(shot)).map(ShotCapabilityResolution.resolved) ?? .generic
            }
        }
    }

    static func familyRules(_ model: String) -> ShotModelCapabilities? {
        guard let rules = ModelCapabilities.capability(model) else { return nil }
        return ShotModelCapabilities(
            label: model,
            maxDurationS: rules.maxDurationS,
            minimumDurationS: ModelCapabilities.minimumDuration(model),
            supportsKeyframeStart: rules.supportsKeyframeStart,
            supportsKeyframeEnd: rules.supportsKeyframeEnd,
            supportedRatios: rules.supportedRatios,
            maxCharactersInFrame: rules.maxCharactersInFrame
        )
    }

    private enum RouteState {
        case none
        case current(ProductionRouteV1)
        case unreadable(String)
    }

    private static func selectedRoute(
        for shot: Shot,
        projectID: String,
        dataRoot: URL,
        plan: () throws -> ExecutionPlanV1
    ) -> RouteState {
        let path = PipelineLayout.productionRouteFile(shotID: shot.id)
        guard (try? FileManager.default.attributesOfItem(
            atPath: PipelineLayout.url(path, in: dataRoot).path
        )) != nil else { return .none }
        let route: ProductionRouteV1
        do {
            let url = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
            route = try JSONDecoder().decode(ProductionRouteV1.self, from: Data(contentsOf: url))
        } catch {
            return .unreadable("\(path) is unreadable or not a production route")
        }
        let candidate = ProductionRouteCandidateV1(
            capabilities: route.capabilitySnapshot.capabilities,
            providerActivated: true,
            liveAvailable: true,
            qualityScore: route.qualityScore,
            preferenceScore: route.preferenceScore,
            qualityTargetIDs: route.capabilitySnapshot.qualityTargetIDs,
            satisfiedProductionProfileRequirementIDs:
                route.capabilitySnapshot.satisfiedProductionProfileRequirementIDs,
            inputSlots: route.capabilitySnapshot.inputSlots,
            estimatedCost: route.estimatedCost,
            estimatedLatencySeconds: route.estimatedLatencySeconds
        )
        guard route.schema == productionRouteV1Schema,
              route.projectID == projectID,
              route.shotID == shot.id,
              route.offering == route.capabilitySnapshot.capabilities.offering,
              route.capabilitySnapshot == ProductionRouteCapabilitySnapshotV1(candidate: candidate) else {
            return .unreadable("\(path) does not match this shot or its own capability snapshot")
        }
        let fingerprints: ProductionRouteFingerprintsV1
        do {
            let current = try plan()
            guard current.projectID == projectID else {
                return .unreadable("the execution plan that verifies \(path) belongs to another project")
            }
            // A route without a current generation requirement is not this shot's selection.
            guard let requirement = current.shots.first(where: { $0.id == shot.id })?.generationRequirement else {
                return .none
            }
            fingerprints = try ProductionRequirementResolverV1.fingerprints(
                requirement: requirement,
                candidate: candidate
            )
        } catch {
            return .unreadable("the execution plan that verifies \(path) is unreadable")
        }
        // A route resolved for an earlier requirement is replaced at Render; it is not the current selection.
        guard route.requirementSHA256 == fingerprints.requirementSHA256 else { return .none }
        guard route.capabilitiesSHA256 == fingerprints.capabilitiesSHA256,
              route.routeSHA256 == fingerprints.routeSHA256 else {
            return .unreadable("\(path) does not match its capability fingerprint")
        }
        return .current(route)
    }

    private static func capabilities(
        of route: ProductionRouteV1,
        family: (String) -> ShotModelCapabilities?
    ) -> ShotModelCapabilities {
        let fields = route.capabilitySnapshot.capabilities.effective.fields
        let discrete = fields.integerLists[CapabilityFieldIDV1.durationValues]?.value ?? []
        let rules = family(route.offering.endpointID) ?? family(route.offering.catalogModelID)
        let characterLimits = [
            fields.integers[CapabilityFieldIDV1.visibleCharacters]?.value,
            rules?.maxCharactersInFrame,
        ].compactMap { $0 }
        return ShotModelCapabilities(
            label: route.offering.catalogModelID,
            maxDurationS: fields.decimals[CapabilityFieldIDV1.durationMaximum]?.value
                ?? discrete.max().map { Double($0) },
            minimumDurationS: fields.decimals[CapabilityFieldIDV1.durationMinimum]?.value
                ?? discrete.min().map { Double($0) },
            supportsKeyframeStart: fields.booleans[CapabilityFieldIDV1.firstFrame]?.value,
            supportsKeyframeEnd: fields.booleans[CapabilityFieldIDV1.lastFrame]?.value,
            supportedRatios: fields.strings[CapabilityFieldIDV1.aspectRatios]?.value,
            maxCharactersInFrame: characterLimits.min()
        )
    }
}
