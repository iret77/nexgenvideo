import Foundation

enum PhaseStartPresentation {
    static func message(_ phase: String) -> String {
        let result: String = switch phase {
        case "project_init": "The AI prepares this project's production workflow."
        case "analysis": "The AI analyses the approved track for the production."
        case "brief": "The AI develops the Brief from the approved inputs and your direction."
        case "production_design": "The AI develops the look from the approved Brief, including visual references, lighting and a colour script."
        case "treatment": "The AI develops the Treatment from the approved Brief and Production Design."
        case "script": "The AI writes scenes and actions from the approved Treatment."
        case "storyboard": "The AI develops the visual Storyboard from the approved story."
        case "shot_planning": "The AI plans shots and their requirements from the approved Storyboard."
        case "bible": "The AI prepares the character, location and style references needed by the approved plan."
        case "shotlist": "The AI builds the executable Shot List from the approved plan and References."
        case "sanity": "The AI checks the approved shots and their production requirements."
        case "frames": "The AI prepares the frames needed by the approved shots."
        case "render_review": "The AI prepares the production for review from the approved takes."
        case "render": "The AI produces the approved shots and assembles the film."
        default: "The AI prepares \(PhaseDisplay.label(phase)) using its approved inputs and required workflow."
        }
        return "\(result) \(cost(phase)) Paid generation asks for your approval separately."
    }

    /// What the phase itself costs, whatever the approval of a single generation says later.
    private static func cost(_ phase: String) -> String {
        switch phase {
        case "production_design": "Generated visual references cost money."
        case "storyboard": "Generated sketches cost money."
        case "bible": "Generated reference images cost money."
        case "frames": "Generated frames cost money."
        case "render": "Every generated shot costs money."
        default: "It usually needs no paid generation."
        }
    }

    static func emptyBrief(status: PipelinePhasePresentation?) -> String {
        status == .question
            ? String(localized: "The AI is preparing the Brief from your input. It continues when you answer the open question.")
            : message("brief")
    }
}
