import Foundation

/// Pack-neutral rules of a knowledge revision per knowledge phase; every workflow pinned to the revision
/// receives them through the host, so a pack needs no knowledge code of its own.
public enum ProductionKnowledgePhaseRulesV1 {
    public static func rules(revision: ProductionKnowledgeRevisionV1, knowledgePhase: String) -> [String] {
        switch revision {
        case .v3_1_1: return []
        case .v3_6_0: return v3_6_0[knowledgePhase] ?? []
        }
    }

    public static func prompt(revision: ProductionKnowledgeRevisionV1, knowledgePhase: String) -> String? {
        let lines = rules(revision: revision, knowledgePhase: knowledgePhase)
        guard !lines.isEmpty else { return nil }
        return "# Production knowledge \(revision.rawValue) rules for this phase\n"
            + lines.map { "- \($0)" }.joined(separator: "\n")
    }

    private static let creativeAuthority = "Creative choices belong to the director. Offer conventions (camera grammar, cut style, genre defaults, structures, recipes, color script, score) as Crew choices marked ASSUMED until the director confirms them; only technical limits (route capacity, red list, canon) block."

    private static let shotLength = "A shot runs as long as its beat; there is no fixed shot-length range. The take holds it within the selected route's take limit from the live catalog. Veo 3.1 makes one scene per clip; match cuts and speed-change cuts are made in the edit (rule 2, 12f)."

    private static let economy = "The plan stays complete and approved. A video prompt states the action in order, its end state, the scene and each reference's job; camera, continuity locks, match-action cue, rescue cut and numeric look controls enter it only through a recorded steering reason: canon, a deliberate look, or a failed batch on that axis (rules 4, 6, 7)."

    private static let iteration = "Judge an iteration on 4 rolls: 3 or 4 failures on one axis fail it. Repair works REMOVE, then CHANGE, then ADD and never grows the prompt (rule 15)."

    private static let v3_6_0: [String: [String]] = [
        "init": [
            "Load nothing beyond the loading map before the director's first answer, and never fill story content yourself (rule 14).",
        ],
        "brief": [
            "Ask the story intake (23a) as one grouped message with all seven items and ASSUMED defaults. Only the director's own words answer a story item; the agent never fills story content (rule 14).",
            creativeAuthority,
        ],
        "production_design": [
            creativeAuthority,
            "A director recipe is a safe proposal. When its Verify fails, flag it; the director decides and a deviation is logged, never auto-rerolled.",
            "Reuse one lighting fragment across the film (renderability §5b).",
        ],
        "treatment": [
            "The causal change lint (rule 16, 23g) binds only the agent's own script, treatment and beat proposals: items 1, 2, 5, 6 and 8 block a proposal, items 3, 4 and 7 are named. The director's own material gets one note and is never blocked or rewritten.",
            creativeAuthority,
        ],
        "storyboard": [
            shotLength,
            creativeAuthority,
        ],
        "bible": [
            "Order sheets only for elements that recur. Every reference that shows a subject is an identity reference (style-control §7 rule 6). State edits start from the approved sheet.",
        ],
        "shotlist": [
            shotLength,
            economy,
        ],
        "frames": [
            "Attach the approved still as a tagged reference, not as a start or end frame. Use a literal frame only for a frame-exact join on a route without an extension mode, or for a first-to-last-frame interpolation between two stills approved for the shot (rule 1).",
        ],
        "review": [
            iteration,
            "A failing recipe Verify is flagged for the director and logged as a deviation, not rerolled.",
        ],
        "render": [
            economy,
            "Draft in the planned take length. Where the live catalog offers Seedance 2.5 Draft mode, the production take is the Draft→Final render of the approved draft roll; otherwise a new generation of the locked prompt that is approved again. Never a video extension of the draft (rule 13, ch. 14b).",
            "Audio in a video prompt is diegetic only; the score is built in post and stays the director's choice (rule 10).",
            "Settings and the Lint row belong to the Render Slate, never inside the prompt (rule 11).",
            iteration,
        ],
    ]
}
