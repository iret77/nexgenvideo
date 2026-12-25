import Foundation
import NexGenEngine

/// The extra footage before and after the visible part of a generated video.
enum PipelineProductionCutHandles {
    struct Planned: Sendable, Equatable {
        let pre: Double
        let post: Double
    }

    struct Ordered: Sendable, Equatable {
        let shotID: String
        let seconds: Int
        let pre: Double
        let post: Double

        var result: [String: Any] {
            var value: [String: Any] = ["shot_id": shotID, "ordered_seconds": seconds,
                "extra_seconds_before": pre, "extra_seconds_after": post]
            if pre < CutHandles.handleSeconds || post < CutHandles.handleSeconds {
                value["note"] = "The selected model cannot order this shot with full extra footage on both sides. Tell the user."
            }
            return value
        }
    }

    /// Sets the length to order where the agent gave none, and refuses a given length that leaves out extra footage the model could deliver.
    static func applying(to proposal: PipelineProductionPlanWriter.Proposal, candidates: [PipelineProductionPlanWriter.CandidateInput],
                         dataRoot: URL) throws -> (proposal: PipelineProductionPlanWriter.Proposal, ordered: [Ordered]) {
        guard try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile).cutHandlesMode == .withOverlap else {
            return (proposal, [])
        }
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let timebase = board.timing.timebase
        var ordered: [Ordered] = []
        var refused: [String] = []
        let shots = proposal.shots.map { input -> PipelineProductionPlanWriter.ShotProposal in
            let id = input.execution.id
            guard let planned = board.timing.shots.first(where: { $0.id == id }),
                  let intent = draft.shots.first(where: { $0.shotID == id }),
                  carriesHandles(input.execution, coreInputs: input.coreInputs, chainKind: intent.chainKind),
                  let selected = PipelineProductionPlanWriter.selectedCandidate(input, in: candidates),
                  let lengths = orderableSeconds(selected.target) else { return input }
            let net = timebase.seconds(for: planned.durationTicks)
            let given = input.nativeDurationTicks
                ?? input.execution.generationRequirement?.duration?.preferredSeconds.flatMap { Int64(exactly: ($0 * Double(timebase.ticksPerSecond)).rounded()) }
            guard let order = CutHandles.order(net: net, lengths: lengths) else {
                refused.append("Shot \(id) lasts \(seconds(net)) s and the selected model cannot order a video that long. Choose another model for it.")
                return input
            }
            if input.execution.timedActionBeats.contains(where: { $0.timeSeconds > net }) {
                refused.append("Shot \(id) has an action beat after its visible end at \(seconds(net)) s. Beats count from the start of the visible shot.")
            }
            let native = Int64(order.seconds) * timebase.ticksPerSecond
            let sourceIn = Int64((order.pre * Double(timebase.ticksPerSecond)).rounded())
            let covered = planned.durationTicks + Int64((min(CutHandles.handleSeconds, order.post) * Double(timebase.ticksPerSecond)).rounded(.down))
            if let given {
                guard let offered = lengths.first(where: { Int64($0) * timebase.ticksPerSecond == given }),
                      input.sourceInTicks >= sourceIn, input.sourceInTicks <= given, given - input.sourceInTicks >= covered else {
                    refused.append("Shot \(id) needs a length the selected model offers, with the extra footage the Brief asks for: order \(order.seconds) s "
                        + "(nativeDurationTicks \(native)) and start the visible part at \(seconds(order.pre)) s (sourceInTicks \(sourceIn)). "
                        + "Without nativeDurationTicks and generation_requirement.duration the host sets both.")
                    return input
                }
                return input.ordering(nativeDurationTicks: given, sourceInTicks: input.sourceInTicks, seconds: Double(offered))
            }
            ordered.append(.init(shotID: id, seconds: order.seconds, pre: order.pre, post: order.post))
            return input.ordering(nativeDurationTicks: native, sourceInTicks: sourceIn, seconds: Double(order.seconds))
        }
        guard refused.isEmpty else { throw GateBlocked(refused.joined(separator: "\n")) }
        return (.init(expectedDraftFingerprint: proposal.expectedDraftFingerprint,
            expectedAssetGraphFingerprint: proposal.expectedAssetGraphFingerprint, shots: shots, musicvideoPlan: proposal.musicvideoPlan), ordered)
    }

    /// The extra footage a planned shot really has, whoever chose its length.
    static func current(shotID: String, projection: ProductionPlanProjectionV1, dataRoot: URL) throws -> Planned? {
        guard let shot = projection.shots.first(where: { $0.id == shotID }), ShotDeliveryModeResolverV1.resolve(shot) == .providerVideo,
              let timing = projection.timings.first(where: { $0.shotID == shotID }), let native = timing.nativeDurationTicks else { return nil }
        let promotion = try PipelineShotPlanningPromotionStore.requireCurrent(projection: projection, dataRoot: dataRoot)
        let template = try PipelineShotPlanningPromotionStore.inputTemplate(for: shotID, promotion: promotion, dataRoot: dataRoot)
        guard carriesHandles(shot, coreInputs: template.coreInputs,
            chainKind: projection.chains.first { $0.shotID == shotID }?.kind) else { return nil }
        // Less than a tenth of a second comes from rounding to whole seconds.
        func extra(_ ticks: Int64) -> Double {
            let value = projection.timebase.seconds(for: ticks)
            return value < 0.1 ? 0 : value
        }
        let pre = extra(timing.sourceInTicks), post = extra(native - timing.sourceInTicks - timing.durationTicks)
        return pre > 0 || post > 0 ? .init(pre: pre, post: post) : nil
    }

    /// An extension follows its predecessor's footage and a song phrase starts with the video, so neither can begin a second early.
    private static func carriesHandles(_ shot: ExecutionShotV1, coreInputs: ProductionCoreInputModesV1?,
                                       chainKind: ShotPlanningDraftV1.ShotIntent.ChainKind?) -> Bool {
        shot.sourceMode == .generated && ShotDeliveryModeResolverV1.resolve(shot) == .providerVideo
            && chainKind != .nativeExtension && coreInputs?.audioTimingModeID == nil
    }

    /// nil for a model that decides its length itself.
    private static func orderableSeconds(_ target: ResolvedGenerationTarget?) -> [Int]? {
        let seconds = target?.binding?.resolvedVideoCapabilities?.durationCapabilities.options.compactMap { option -> Int? in
            guard case .seconds(let value) = option else { return nil }
            return value
        }
        return seconds?.isEmpty == false ? seconds : nil
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.4g", value) }
}

private extension PipelineProductionPlanWriter.ShotProposal {
    func ordering(nativeDurationTicks: Int64, sourceInTicks: Int64, seconds: Double) -> Self {
        let old = execution
        let requirement = old.generationRequirement.map {
            GenerationRequirementV1(modalityID: $0.modalityID, modeIDs: $0.modeIDs, visibleEntityCount: $0.visibleEntityCount,
                identityLockAssetIDs: $0.identityLockAssetIDs, referenceDemandIDs: $0.referenceDemandIDs,
                requiresFirstFrame: $0.requiresFirstFrame, requiresLastFrame: $0.requiresLastFrame, sourceVideoAssetID: $0.sourceVideoAssetID,
                duration: .init(preferredSeconds: seconds), resolution: $0.resolution, aspectRatio: $0.aspectRatio,
                requiresOutputAudio: $0.requiresOutputAudio, productionProfileRequirementIDs: $0.productionProfileRequirementIDs,
                qualityTarget: $0.qualityTarget, maximumCost: $0.maximumCost, maximumLatencySeconds: $0.maximumLatencySeconds)
        }
        let shot = ExecutionShotV1(id: old.id, sourceMode: old.sourceMode, sourceAssetID: old.sourceAssetID, startState: old.startState,
            endState: old.endState, primaryAction: old.primaryAction, camera: old.camera, blocking: old.blocking,
            timedActionBeats: old.timedActionBeats, continuityLocks: old.continuityLocks, transitionIntent: old.transitionIntent,
            renderability: old.renderability, risks: old.risks, rescue: old.rescue, acceptance: old.acceptance, generationRequirement: requirement)
        return .init(execution: shot, nativeDurationTicks: nativeDurationTicks, sourceInTicks: sourceInTicks, sourceInputRange: sourceInputRange,
            coreInputs: coreInputs, referenceDemands: referenceDemands, selectedModelID: selectedModelID, selectedOffering: selectedOffering,
            endFrameBoundary: endFrameBoundary)
    }
}
