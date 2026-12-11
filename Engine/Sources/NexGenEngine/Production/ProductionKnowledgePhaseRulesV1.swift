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

    private static let shotLength = "A shot runs as long as its beat; there is no fixed shot-length range. The take holds it within the selected route's take limit from the live catalog. Veo 3.1 makes one scene per clip; match cuts and speed-change cuts are made in the edit (rule 2, 12f)."

    /// Only rules that the system prompt, the render runtime and the tool contracts do not already state.
    private static let v3_6_0: [String: [String]] = [
        "init": [
            "Load nothing beyond the loading map before the director's first answer, and never fill story content yourself (rule 14).",
        ],
        "brief": [
            "Ask the story intake (23a) as one grouped message with all seven items and ASSUMED defaults. Only the director's own words answer a story item; the agent never fills story content (rule 14).",
        ],
        "production_design": [
            "Reuse one lighting fragment across the film (renderability §5b).",
        ],
        "storyboard": [
            shotLength,
        ],
        "bible": [
            "Order sheets only for elements that recur. Every reference that shows a subject is an identity reference (style-control §7 rule 6). State edits start from the approved sheet.",
        ],
        "shotlist": [
            shotLength,
        ],
        "frames": [
            "Attach the approved still as a tagged reference, not as a start or end frame. Use a literal frame only for a frame-exact join on a route without an extension mode, or for a first-to-last-frame interpolation between two stills approved for the shot (rule 1).",
        ],
        "render": [
            "Settings and the Lint row belong to the Render Slate, never inside the prompt (rule 11).",
        ],
    ]
}
