import Foundation

/// Results the host writes for calls it never ran. They answer the model, but nothing failed.
enum AgentToolOutcome {
    static let cancelled = "Cancelled"
    static let notExecuted = "Not executed: an earlier tool opened a host decision and suspended this turn."

    static func wasNotRun(_ detail: String?) -> Bool {
        guard let detail else { return false }
        return [cancelled, notExecuted].contains(detail.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
