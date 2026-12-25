import Foundation

/// The parts a Treatment's causality is made of.
public enum StoryCausalityDraftV1 {
    public enum Mode: String, Codable, Sendable { case narrative, hybrid, performance, abstract, documentary, other }
    public enum Relation: String, Codable, Sendable { case therefore, but }
    public enum ReviewQuestion: String, Codable, Sendable, CaseIterable {
        case thereforeBut, visibleCause, coincidenceDirection, endingTurn, plantPayoff, deletionRipple, sceneTurn, removalRewiring
    }
    public enum Verdict: String, Codable, Sendable { case satisfied, concern, notApplicable }

    public struct Element: Codable, Sendable, Equatable {
        public let id: String
        public let label: String
        public let introductionBeatID: String
        public let payoffBeatIDs: [String]
        public let noPayoffReason: String?
    }
    public struct StateChange: Codable, Sendable, Equatable {
        public let elementID: String
        public let beatID: String
        public let causeBeatID: String
        public let before: String
        public let after: String
        public let excerpt: String
    }
    public struct Decision: Codable, Sendable, Equatable {
        public let id: String
        public let affectedBeatIDs: [String]
        public let question: String
        public let alternatives: [String]
    }
    public struct Check: Codable, Sendable, Equatable {
        public let question: ReviewQuestion
        public let verdict: Verdict
        public let explanation: String

        public init(question: ReviewQuestion, verdict: Verdict, explanation: String) {
            self.question = question
            self.verdict = verdict
            self.explanation = explanation
        }
    }
    public struct ChangeReview: Codable, Sendable, Equatable {
        public let reviewer: String
        public let upstreamCause: String
        public let downstreamConsequence: String
        public let affectedBeatIDs: [String]
        public let checks: [Check]

        public init(reviewer: String, upstreamCause: String, downstreamConsequence: String,
                    affectedBeatIDs: [String], checks: [Check]) {
            self.reviewer = reviewer
            self.upstreamCause = upstreamCause
            self.downstreamConsequence = downstreamConsequence
            self.affectedBeatIDs = affectedBeatIDs
            self.checks = checks
        }
    }
}
