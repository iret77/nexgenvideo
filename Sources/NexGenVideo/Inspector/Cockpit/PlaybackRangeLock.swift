import Foundation

/// Why the song range cannot be changed now. An open question locks nothing: the Brief binds the range when it is written.
enum PlaybackRangeLock {
    static func reason(nextPhase: String?, runningPhase: String?, agentIsWorking: Bool,
                       blocker: AgentService.ComposerBlocker?) -> String? {
        guard nextPhase == "brief" else { return String(localized: "Reopen Brief to change the song range.") }
        if let runningPhase {
            return String(localized: "\(PhaseDisplay.label(runningPhase)) is running. You can change the range when it finishes.")
        }
        if agentIsWorking {
            return String(localized: "The AI is working on the Brief. You can change the range when it finishes or asks you a question.")
        }
        switch blocker {
        case .gateApproval: return String(localized: "The Brief waits for your decision. Decide it before changing the range.")
        case .hostFollowUp: return blocker?.reason
        case .dialog, .repairPause, .spendApproval, .generationBatch, nil: return nil
        }
    }
}
