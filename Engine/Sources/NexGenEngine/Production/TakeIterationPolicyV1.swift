import Foundation

public struct TakeIterationPolicyV1: Codable, Sendable, Equatable {
    public var rollsPerPrompt: Int
    public var failuresBeforeRewrite: Int
    public var cleanFailuresBeforeModelLimit: Int
    public var channelsBeforeModelLimit: Int
    public var iterationsBeforeSimplification: Int

    public init(rollsPerPrompt: Int = 4, failuresBeforeRewrite: Int = 3,
                cleanFailuresBeforeModelLimit: Int = 2, channelsBeforeModelLimit: Int = 2,
                iterationsBeforeSimplification: Int = 10) {
        self.rollsPerPrompt = rollsPerPrompt
        self.failuresBeforeRewrite = failuresBeforeRewrite
        self.cleanFailuresBeforeModelLimit = cleanFailuresBeforeModelLimit
        self.channelsBeforeModelLimit = channelsBeforeModelLimit
        self.iterationsBeforeSimplification = iterationsBeforeSimplification
    }

    public func validate() throws {
        guard rollsPerPrompt > 0, failuresBeforeRewrite > 0, cleanFailuresBeforeModelLimit >= 2,
              channelsBeforeModelLimit >= 2, iterationsBeforeSimplification >= failuresBeforeRewrite else {
            throw TakeIterationError.invalid("Iteration limits must be positive. A model-limit claim needs at least two clean failures across two control channels.")
        }
    }

    /// How many rolls of one complete batch must fail on the same axis for the batch to count as a
    /// failed iteration. Knowledge 3.1.1: every roll ("four bad rolls"). From 3.6.0 (SKILL rule 15):
    /// three or four bad rolls of four fail the iteration, one or two are roll variance; other batch
    /// sizes keep the same three-quarter share, rounded up.
    public func failedRollThreshold(revision: ProductionKnowledgeRevisionV1) -> Int {
        guard revision != .v3_1_1 else { return rollsPerPrompt }
        return max(1, (rollsPerPrompt * 3 + 3) / 4)
    }
}

public enum TakeIterationError: Error, LocalizedError, Sendable {
    case invalid(String)
    public var errorDescription: String? { switch self { case .invalid(let reason): reason } }
}

public struct TakeIterationRollV1: Sendable, Equatable {
    public let eventID: String
    public let promptRevisionID: String
    public let reviewed: Bool
    public let rejectedAxis: String?
    public let cleanRewrite: Bool
    public let controlChannel: String?

    public init(eventID: String, promptRevisionID: String, reviewed: Bool, rejectedAxis: String?,
                cleanRewrite: Bool = false, controlChannel: String? = nil) {
        self.eventID = eventID
        self.promptRevisionID = promptRevisionID
        self.reviewed = reviewed
        self.rejectedAxis = rejectedAxis
        self.cleanRewrite = cleanRewrite
        self.controlChannel = controlChannel
    }
}

public struct TakeIterationAssessmentV1: Codable, Sendable, Equatable {
    public struct Iteration: Codable, Sendable, Equatable {
        public let promptRevisionID: String
        public let rolls: Int
        public let pendingReviews: Int
        public let hasAcceptedCandidate: Bool
        public let failedAxis: String?
        public let cleanRewrite: Bool
        public let controlChannel: String?
    }
    public enum Recommendation: String, Codable, Sendable {
        case reviewPending, chooseCandidate, rerollAvailable, reviseOneVariable
        case cleanRewriteAndChannelChange, modelLimitEligible, simplifyShot
    }
    public let iterations: [Iteration]
    public let recommendation: Recommendation
    public let axis: String?
    public let completedFailedIterations: Int

    /// Assessment under the 3.1.1 counting rule, the rule of every project without a knowledge pin.
    public static func assess(rolls: [TakeIterationRollV1], currentPromptRevisionID: String,
                              policy: TakeIterationPolicyV1) throws -> Self {
        try assess(rolls: rolls, currentPromptRevisionID: currentPromptRevisionID, policy: policy, revision: .legacy)
    }

    /// Prompt revisions that hold more rolls than one batch of `policy`, with the number of extra
    /// rolls. This happens when the roll limit was lowered after rolls were recorded. It is reported,
    /// never an error: from 3.6.0 the assessment judges the first batch of such a revision, and new
    /// generations stay possible.
    public static func excessRolls(rolls: [TakeIterationRollV1], policy: TakeIterationPolicyV1) -> [String: Int] {
        var counts: [String: Int] = [:]
        for roll in rolls { counts[roll.promptRevisionID, default: 0] += 1 }
        return counts.filter { $0.value > policy.rollsPerPrompt }.mapValues { $0 - policy.rollsPerPrompt }
    }

    /// Assessment under the counting rule of the project's knowledge revision.
    public static func assess(rolls: [TakeIterationRollV1], currentPromptRevisionID: String,
                              policy: TakeIterationPolicyV1, revision: ProductionKnowledgeRevisionV1) throws -> Self {
        try policy.validate()
        guard Set(rolls.map(\.eventID)).count == rolls.count,
              rolls.allSatisfy({ !$0.eventID.isEmpty && !$0.promptRevisionID.isEmpty
                  && ($0.reviewed || $0.rejectedAxis == nil)
                  && ($0.rejectedAxis == nil || ["identity", "continuity", "timing", "camera", "audio", "style"].contains($0.rejectedAxis ?? ""))
                  && (!$0.cleanRewrite || $0.controlChannel?.isEmpty == false) }) else {
            throw TakeIterationError.invalid("Iteration evidence has duplicate events or unobserved failure claims.")
        }
        var order: [String] = []
        var groups: [String: [TakeIterationRollV1]] = [:]
        for roll in rolls {
            if groups[roll.promptRevisionID] == nil { order.append(roll.promptRevisionID) }
            groups[roll.promptRevisionID, default: []].append(roll)
        }
        let threshold = policy.failedRollThreshold(revision: revision)
        let iterations: [Iteration] = order.map { id in
            let group = groups[id] ?? []
            let pending = group.filter { !$0.reviewed }.count
            let accepted = group.contains { $0.reviewed && $0.rejectedAxis == nil }
            let failedAxis: String?
            if revision == .v3_1_1 {
                let axes = Set(group.compactMap(\.rejectedAxis))
                let failed = group.count >= policy.rollsPerPrompt && pending == 0 && !accepted && axes.count == 1
                failedAxis = failed ? axes.first : nil
            } else {
                // The batch is the first `rollsPerPrompt` rolls in recorded order; extra rolls from a
                // lowered limit are reported by `excessRolls` and do not change the verdict.
                let batch = group.prefix(policy.rollsPerPrompt)
                let counts = Dictionary(grouping: batch.compactMap(\.rejectedAxis), by: { $0 }).mapValues(\.count)
                failedAxis = batch.count == policy.rollsPerPrompt && !batch.contains(where: { !$0.reviewed })
                    ? counts.keys.sorted().first(where: { counts[$0, default: 0] >= threshold }) : nil
            }
            let channels = Set(group.compactMap(\.controlChannel))
            return Iteration(promptRevisionID: id, rolls: group.count, pendingReviews: pending,
                hasAcceptedCandidate: accepted, failedAxis: failedAxis,
                cleanRewrite: group.allSatisfy(\.cleanRewrite) && channels.count == 1,
                controlChannel: channels.count == 1 ? channels.first : nil)
        }
        let current = iterations.first { $0.promptRevisionID == currentPromptRevisionID }
        let axis = current?.failedAxis ?? iterations.last(where: { $0.failedAxis != nil })?.failedAxis
        let failures = iterations.filter { $0.failedAxis != nil && $0.failedAxis == axis }
        let clean = failures.filter(\.cleanRewrite)
        let cleanChannels = Set(clean.compactMap(\.controlChannel))
        let recommendation: Recommendation
        if current?.hasAcceptedCandidate == true && current?.failedAxis == nil { recommendation = .chooseCandidate }
        else if (current?.pendingReviews ?? 0) > 0 { recommendation = .reviewPending }
        else if iterations.count >= policy.iterationsBeforeSimplification { recommendation = .simplifyShot }
        else if clean.count >= policy.cleanFailuresBeforeModelLimit && cleanChannels.count >= policy.channelsBeforeModelLimit {
            recommendation = .modelLimitEligible
        } else if failures.count >= policy.failuresBeforeRewrite { recommendation = .cleanRewriteAndChannelChange }
        else if (current?.rolls ?? 0) >= policy.rollsPerPrompt { recommendation = .reviseOneVariable }
        else { recommendation = .rerollAvailable }
        return Self(iterations: iterations, recommendation: recommendation, axis: axis, completedFailedIterations: failures.count)
    }
}
