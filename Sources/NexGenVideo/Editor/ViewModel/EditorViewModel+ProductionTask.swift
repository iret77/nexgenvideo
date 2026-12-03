import Foundation

extension EditorViewModel {
    @discardableResult
    func continueProductionPhase(_ phase: String, diagnostic: String? = nil, approvable: Bool = false) -> Bool {
        let detail = diagnostic.map { "\nApproval diagnostic: \($0)" } ?? ""
        let goal = approvable
            ? "Its current artifact already passes the approval check and the user chose to continue it instead of approving: run the phase again from its current inputs and present the new result for review."
            : "Resolve its missing evidence and present the result for review."
        let started = agentService.sendWorkOrder(
            .init(title: "Continue \(PhaseDisplay.label(phase))", systemImage: "play",
                  prompt: "Continue the current \(phase) phase using its required workflow. \(goal) Never approve it yourself.\(detail)",
                  phase: phase), direction: "", mentions: [])
        if started { didStartProductionTurn() }
        else { showsAgentActivity = true }
        return started
    }
}
