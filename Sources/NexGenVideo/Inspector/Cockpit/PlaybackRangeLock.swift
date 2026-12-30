import Foundation

/// Why the song range cannot be changed now. An open question locks nothing: the Brief binds the range when it is written.
enum PlaybackRangeLock {
    /// `agentTaskPhase` is the phase of the running agent task; an agent turn about anything else leaves the range open.
    static func reason(nextPhase: String?, runningPhase: String?, agentTaskPhase: String?,
                       blocker: AgentService.ComposerBlocker?) -> String? {
        guard nextPhase == "brief" else { return String(localized: "Reopen Brief to change the song range.") }
        if let runningPhase {
            return String(localized: "\(PhaseDisplay.label(runningPhase)) is running. You can change the range when it finishes.")
        }
        if agentTaskPhase == "brief" {
            return String(localized: "The AI is working on the Brief. You can change the range when it finishes or asks you a question.")
        }
        switch blocker {
        case .gateApproval: return String(localized: "The Brief waits for your decision. Decide it before changing the range.")
        case .hostFollowUp: return blocker?.reason
        case .dialog, .repairPause, .spendApproval, .generationBatch, .storyChoice, nil: return nil
        }
    }
}
