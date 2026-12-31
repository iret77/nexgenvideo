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

    /// The shortest order that holds the extra footage the selected model can deliver around the visible part.
    private struct Required {
        let lengths: [Int]
        let seconds: Int
        let pre: Double
        let post: Double
        let native: Int64
        let sourceIn: Int64
        private let covered: Int64
        private let ticksPerSecond: Int64

        init?(durationTicks: Int64, timebase: RationalTimebaseV1, lengths: [Int]) {
            guard let order = CutHandles.order(net: timebase.seconds(for: durationTicks), lengths: lengths) else { return nil }
            self.lengths = lengths
            seconds = order.seconds; pre = order.pre; post = order.post
            ticksPerSecond = timebase.ticksPerSecond
            native = Int64(order.seconds) * timebase.ticksPerSecond
            sourceIn = Int64((order.pre * Double(timebase.ticksPerSecond)).rounded())
            covered = durationTicks + Int64((min(CutHandles.handleSeconds, order.post) * Double(timebase.ticksPerSecond)).rounded(.down))
        }

        /// The offered length a given order names, or nil when it leaves out extra footage.
        func offered(native given: Int64, sourceIn start: Int64) -> Int? {
            guard start >= sourceIn, start <= given, given - start >= covered else { return nil }
            return lengths.first { Int64($0) * ticksPerSecond == given }
        }
    }

    /// Refuses a plan that takes away extra footage the Brief asks for. A shot keeps the order it already has in the plan in place.
    static func requireExtraFootage(in proposal: PipelineProductionPlanWriter.Proposal, candidates: [PipelineProductionPlanWriter.CandidateInput],
                                    brief: Brief, timing: StoryboardTimingV1, draft: ShotPlanningDraftV1,
                                    inPlace: () -> PipelineProductionPlanWriter.Proposal?) throws {
        guard brief.cutHandlesMode == .withOverlap else { return }
        var short: [(input: PipelineProductionPlanWriter.ShotProposal, message: String)] = []
        for input in proposal.shots {
            let id = input.execution.id
            guard let index = timing.shots.firstIndex(where: { $0.id == id }),
                  let intent = draft.shots.first(where: { $0.shotID == id }),
                  carriesHandles(input.execution, coreInputs: input.coreInputs, chainKind: intent.chainKind),
                  let lengths = orderableSeconds(PipelineProductionPlanWriter.selectedCandidate(input, in: candidates)?.target) else { continue }
            guard let required = Required(durationTicks: timing.shots[index].durationTicks, timebase: timing.timebase, lengths: lengths) else {
                short.append((input, "Shot \(index + 1) is longer than the selected model can generate. Choose another model."))
                continue
            }
            if let native = input.nativeDurationTicks, required.offered(native: native, sourceIn: input.sourceInTicks) != nil { continue }
            short.append((input, "Shot \(index + 1) needs the extra footage set in the Brief. Generate at least \(required.seconds) s"
                + (required.pre > 0 ? " and use the video from \(seconds(required.pre)) s." : ".")))
        }
        guard !short.isEmpty else { return }
        let kept = inPlace()?.shots ?? []
        let refused = short.filter { item in
            !kept.contains {
                $0.execution.id == item.input.execution.id && $0.nativeDurationTicks == item.input.nativeDurationTicks
                    && $0.sourceInTicks == item.input.sourceInTicks && $0.selectedModelID == item.input.selectedModelID
                    && $0.selectedOffering == item.input.selectedOffering
            }
        }
        guard refused.isEmpty else { throw GateBlocked(refused.map { $0.message }.joined(separator: "\n")) }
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
            guard let order = Required(durationTicks: planned.durationTicks, timebase: timebase, lengths: lengths) else {
                refused.append("Shot \(id) lasts \(seconds(net)) s and the selected model cannot order a video that long. Choose another model for it.")
                return input
            }
            if input.execution.timedActionBeats.contains(where: { $0.timeSeconds > net }) {
                refused.append("Shot \(id) has an action beat after its visible end at \(seconds(net)) s. Beats count from the start of the visible shot.")
            }
            if let given {
                guard let offered = order.offered(native: given, sourceIn: input.sourceInTicks) else {
                    refused.append("Shot \(id) needs a length the selected model offers, with the extra footage the Brief asks for: order \(order.seconds) s "
                        + "(nativeDurationTicks \(order.native)) and start the visible part at \(seconds(order.pre)) s (sourceInTicks \(order.sourceIn)). "
                        + "Without nativeDurationTicks and generation_requirement.duration the host sets both.")
                    return input
                }
                return input.ordering(nativeDurationTicks: given, sourceInTicks: input.sourceInTicks, seconds: Double(offered))
            }
            ordered.append(.init(shotID: id, seconds: order.seconds, pre: order.pre, post: order.post))
            return input.ordering(nativeDurationTicks: order.native, sourceInTicks: order.sourceIn, seconds: Double(order.seconds))
        }
        guard refused.isEmpty else { throw GateBlocked(refused.joined(separator: "\n")) }
        return (.init(expectedDraftFingerprint: proposal.expectedDraftFingerprint,
            expectedAssetGraphFingerprint: proposal.expectedAssetGraphFingerprint, shots: shots, musicvideoPlan: proposal.musicvideoPlan,
            sceneContinuity: proposal.sceneContinuity), ordered)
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
