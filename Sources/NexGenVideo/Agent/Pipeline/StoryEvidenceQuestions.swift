import Foundation
import NexGenEngine

/// A subject the agent quotes a passage for, or states that the story has none.
struct StoryEvidenceClaim: Codable, Sendable, Equatable {
    let shotID: String
    let obligationID: String
    let quote: String?
}

/// The question about planned subjects that the story does not name.
struct StoryEvidenceQuestions: Sendable {
    let context: StoryContext
    let decisions: [StoryEvidenceV1.Decision]
    /// What the user wrote in the chat.
    let userTexts: [String]

    /// Every undecided subject of the draft, so one answer covers them all.
    func questions(claims: [StoryEvidenceClaim]) throws -> [StoryDecisionPlan.Question] {
        let undecided = context.open.filter { isUndecided($0, claims: claims) }
        let unclaimed = undecided.filter { claim(for: $0, in: claims) == nil }
        guard unclaimed.isEmpty else {
            throw ToolError("These planned subjects are not named in the story: \(StoryContext.list(unclaimed)). Send storyEvidence with one entry each: "
                + "the exact passage you mean in quote, for example when the story uses another word or language, or no quote when there is none. "
                + "The user then decides once.")
        }
        return try undecided.map { open in
            .init(topic: .object, open: open, quote: try claim(for: open, in: claims)?.quote.flatMap { try quote($0, open: open) })
        }
    }

    /// A subject left out before is asked about again only when the agent quotes a new message of the user.
    private func isUndecided(_ open: StoryContext.Open, claims: [StoryEvidenceClaim]) -> Bool {
        guard let decided = StoryContext.decision(for: open, in: decisions) else { return true }
        guard decided.answer == .leaveOut, let text = claim(for: open, in: claims)?.quote,
              let passage = try? quote(text, open: open), passage.source.kind == .chat else { return false }
        return passage.text != decided.quote?.text
    }

    private func claim(for open: StoryContext.Open, in claims: [StoryEvidenceClaim]) -> StoryEvidenceClaim? {
        claims.first { claim in
            claim.shotID == open.shotID && claim.obligationID == open.obligationID
                || context.draft.shots.first { $0.shotID == claim.shotID }?.obligations.first { $0.id == claim.obligationID }
                    .map { StoryNameMatcher.normalized($0.subject) == open.key } == true
        }
    }

    private func quote(_ text: String, open: StoryContext.Open) throws -> StoryEvidenceV1.Quote? {
        let wanted = StoryContext.collapsed(text)
        guard !wanted.isEmpty else { return nil }
        if let found = context.quote(wanted, shotID: open.shotID) { return found }
        if wanted.count >= 3, userTexts.contains(where: { StoryContext.isQuoted(wanted, in: $0) }) {
            return .init(text: wanted, source: .init(kind: .chat, id: "", shotID: nil))
        }
        throw ToolError("The quote for \"\(open.subject)\" is not in the story or in the user's messages word for word. "
            + "Copy the passage exactly, or send the entry without a quote.")
    }
}
