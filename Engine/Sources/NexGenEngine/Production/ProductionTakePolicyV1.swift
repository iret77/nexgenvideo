import Foundation

/// Rules for drafts, repairs and the production take (SKILL rules 2, 13 and 15, W3 steps 5–6, W8 step
/// 1b). Pure decisions; the host supplies the recorded takes and the route's catalog capability.
public enum ProductionTakePolicyV1 {
    /// How a shot's production take is made.
    public enum ProductionTakeV1: Sendable, Equatable {
        /// Re-render the approved draft roll at target resolution with the route's Draft→Final
        /// operation. Prompt, references, duration and seed come from the draft and cannot change.
        case draftToFinal(draftTakeID: String)
        /// Generate the locked prompt again at target resolution and full planned length. This is a
        /// new roll and needs its own approval; the draft's approval does not carry over.
        case newGeneration

        public var requiresOwnApproval: Bool {
            if case .newGeneration = self { return true }
            return false
        }
    }

    /// The approved draft roll of a shot.
    public struct ApprovedDraftV1: Sendable, Equatable {
        public let takeID: String
        /// True when the draft was rendered in the Draft mode of the route that offers Draft→Final,
        /// so that route holds the draft task its final can be rendered from.
        public let renderedInDraftMode: Bool

        public init(takeID: String, renderedInDraftMode: Bool) {
            self.takeID = takeID
            self.renderedInDraftMode = renderedInDraftMode
        }
    }

    /// The production-take path for a shot. Draft→Final is chosen only when the route exposes the
    /// operation in the live catalog and the approved draft is a Draft-mode roll of that route.
    public static func productionTake(
        routeOffersDraftToFinal: Bool,
        approvedDraft: ApprovedDraftV1?
    ) -> ProductionTakeV1 {
        if routeOffersDraftToFinal, let approvedDraft, approvedDraft.renderedInDraftMode {
            return .draftToFinal(draftTakeID: approvedDraft.takeID)
        }
        return .newGeneration
    }

    /// A reason why a draft is not in the take's planned length, or nil. A draft runs as long as the
    /// planned take (SKILL rule 2, W3 step 5); a route with discrete durations may round up, never
    /// down by a second or more. Without a planned length there is no rule.
    public static func draftLengthViolation(
        plannedSeconds: Double?,
        requestedSeconds: Double?
    ) -> String? {
        guard let plannedSeconds, plannedSeconds > 0 else { return nil }
        guard let requestedSeconds else {
            return "The draft has no fixed length. Drafts run in the take's planned length of \(Self.seconds(plannedSeconds))."
        }
        guard requestedSeconds + 1 > plannedSeconds else {
            return "The draft runs \(Self.seconds(requestedSeconds)), shorter than the take's planned length of \(Self.seconds(plannedSeconds)). Drafts run in the planned length."
        }
        return nil
    }

    /// Words as the skill's lint counts them (`scripts/lint_prompt.py`, `words`): whitespace tokens
    /// that carry a letter or a digit. Dashes, bullets and fence characters are layout.
    public static func wordCount(_ prompt: String) -> Int {
        prompt.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .filter { token in token.contains { $0.isLetter || $0.isNumber } }
            .count
    }

    /// A reason why a repaired prompt breaks the repair budget, or nil. A repair per iteration
    /// is one line (remove, change, add) and the word count never rises; a clean rewrite is never
    /// longer than the prompt that failed (SKILL rule 15).
    public static func repairWordBudgetViolation(
        failedPrompt: String,
        repairedPrompt: String
    ) -> String? {
        let before = wordCount(failedPrompt), after = wordCount(repairedPrompt)
        guard after <= before else {
            return "The repaired prompt has \(after) words, more than the \(before) of the prompt that failed. A repair never raises the word count: remove or change a line instead of adding one."
        }
        return nil
    }

    /// One input an approved take used, as recorded when it was generated.
    public struct ApprovedTakeInputV1: Sendable, Equatable {
        public let shotID: String
        public let takeID: String
        public let path: String
        public let recordedSHA256: String

        public init(shotID: String, takeID: String, path: String, recordedSHA256: String) {
            self.shotID = shotID
            self.takeID = takeID
            self.path = path
            self.recordedSHA256 = recordedSHA256
        }
    }

    /// An approved shot that must be drafted again because an asset it used was replaced.
    public struct RedraftV1: Sendable, Equatable {
        public let shotID: String
        public let takeIDs: [String]
        public let changedPaths: [String]
    }

    /// Every approved shot whose approved take used an asset whose current bytes differ from the
    /// bytes it was generated with (W8 step 1b: an asset swap is never a drop-in). A missing file
    /// counts as replaced. `currentSHA256` returns the asset's current hash, or nil when it is gone.
    public static func redraftsAfterAssetSwap(
        approvedInputs: [ApprovedTakeInputV1],
        currentSHA256: (String) -> String?
    ) -> [RedraftV1] {
        var hashes: [String: String] = [:]
        var missing: Set<String> = []
        var takes: [String: Set<String>] = [:]
        var paths: [String: Set<String>] = [:]
        for input in approvedInputs {
            if hashes[input.path] == nil, !missing.contains(input.path) {
                if let hash = currentSHA256(input.path) { hashes[input.path] = hash } else { missing.insert(input.path) }
            }
            guard hashes[input.path] != input.recordedSHA256 else { continue }
            takes[input.shotID, default: []].insert(input.takeID)
            paths[input.shotID, default: []].insert(input.path)
        }
        return takes.keys.sorted().map {
            RedraftV1(shotID: $0, takeIDs: takes[$0, default: []].sorted(), changedPaths: paths[$0, default: []].sorted())
        }
    }

    private static func seconds(_ value: Double) -> String {
        value.rounded() == value ? "\(Int(value)) s" : String(format: "%.1f s", value)
    }
}
