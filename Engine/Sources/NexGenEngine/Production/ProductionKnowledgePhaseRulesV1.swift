import Foundation

/// Pack-neutral rules of a knowledge revision per knowledge phase; every workflow pinned to the revision
/// receives them through the host, so a pack needs no knowledge code of its own.
public enum ProductionKnowledgePhaseRulesV1 {
    public static func rules(revision: ProductionKnowledgeRevisionV1, knowledgePhase: String) -> [String] {
        switch revision {
        case .v3_1_1: return []
        case .v3_6_0: return v3_6_0[knowledgePhase] ?? []
        case .v3_8_2: return (v3_6_0[knowledgePhase] ?? []) + (v3_8_2Additions[knowledgePhase] ?? [])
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

    /// What 3.8.2 adds to the 3.6.0 rules. The scene plan, take results, cut checks, still audit and refusal
    /// handling state themselves in their tools and are not repeated here.
    private static let v3_8_2Additions: [String: [String]] = [
        "storyboard": [
            "At every cut change the camera position by about 30° around the subject or the framing by at least one full shot size, and show the next phase of the action, never the same one again. A jump cut needs the director's words for exactly that cut (W5).",
            "Play the storyboard as an animatic before sheets are ordered and set the shot lengths from it, and plan a blockout per location. Only the director skips either. With one camera axis and flat ground a layout map covers a skipped blockout; for vertical geography, several axes or a location that already drifted, say what skipping risks (W10 stages 4 and 6).",
            "Ask once whether a detail of an outgoing shot should take on a new meaning in the next one. A graphic match is cut in the edit from two takes with aligned framing (film-craft §4).",
            "For a shot that depends on an exact interaction, legible detail or repeatable motion offer both routes: a generated take, or final frames rendered directly from a 3D scene or code and imported. Say what each one controls (production-pipeline ch. 8).",
        ],
        "bible": [
            "Write a detail that belongs to one side of the body on the character's own side, and check that side in every panel of the sheet. Correct a sheet whose panels disagree before it is used (production-pipeline ch. 3).",
            "Compose one scene master still per scene with set, light and the planned background figures, and derive the shot stills from it (W10 stage 7).",
        ],
        "shotlist": [
            "A take that the next one continues or extends never ends on a dramatic peak. A stand-alone take, a take that ends on a hard cut and the film's last take may (rule 2).",
            "Keep one video model within a scene; a change of model or version mid-scene is a change of look. Seedance 2.6 has no 480p and no Draft mode and is chosen over 2.5 after a test of that beat (ch. 11, ch. 14b).",
            "Show the cause and the finished result of a count, a fine manipulation or another process the model does unreliably, and cut before it starts, unless the audience must see the process (B7).",
        ],
        "frames": [
            "Never attach the full frame of a neighbouring shot to a new view: it carries its composition over. Take light and colour from the location plate, an approved still that is not adjacent, or a patch without recognisable layout, and give that reference only this job (W3).",
            "A replacement shot needs its own approved still, derived from the scene master, before its video prompt is written (rule 1).",
        ],
        "render": [
            "Before adding a control to a prompt name what requires it, which lighter touch would do and what it could spoil. Without an answer leave it out and let the model perform (rule 15).",
            "On Seedance 2.5 and 2.6 attach references in the order in which their subjects first appear in the prompt (ch. 12b).",
            "Draft Seedance 2.6 at 720p. A Seedance 2.5 draft or a Flash roll checks the order of beats only; it never stands in for a roll of the production model (ch. 11).",
            "Trim the soft first and last half second of a take only where nothing is lost: keep the trigger, the recovery and the handover to the next shot (ch. 17).",
            "Play the assembled film at its delivery frame rate. Report a layer that moves in uneven steps with its time range, the area, what is visible and what was expected (ch. 17).",
        ],
        "review": [
            "Read each beat as a script supervisor: from the actual starting pose, can the main event happen in its time without an unseen handover, an extra person or a change of prop? Count dependencies, not verbs. If tasks compete, redistribute time or propose another cut, and never delete a required event (W3).",
            "Compare the anchor and every reference with the brief separately from the prompt. An opening picture that already shows the climax hides the event that should lead to it (W3, W5).",
        ],
    ]
}
