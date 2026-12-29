import Foundation

extension EditorViewModel {
    @discardableResult
    func continueProductionPhase(_ phase: String, diagnostic: String? = nil, approvable: Bool = false, direction: String = "") -> Bool {
        let readiness = phaseApprovalReadiness
        let artifact = readiness.phase == phase && readiness.revision == engineStateRevision && readiness.mutation.isReady
            && !readiness.isRefreshing ? readiness.artifact : .unknown
        let order = PhaseWorkOrderPresentation(phase: phase, artifact: artifact, diagnostic: diagnostic, approvable: approvable,
            hasResults: generationBatchCoordinator.hasResults(phase: phase, projectID: projectId))
        let started = agentService.sendWorkOrder(
            .init(title: order.title, systemImage: "play", prompt: order.prompt, phase: phase), direction: direction, mentions: [])
        if started { didStartProductionTurn() }
        else { showsAgentActivity = true }
        return started
    }
}

struct PhaseWorkOrderPresentation {
    let title: String
    let prompt: String

    init(phase: String, artifact: PhaseArtifactReadState, diagnostic: String?, approvable: Bool, hasResults: Bool = false) {
        let action: String
        let goal: String
        switch artifact {
        case .missing where hasResults:
            action = "Continue"
            goal = "No artifact exists yet, but results were already generated for it. Read get_generation_batches first, keep the completed outputs, develop what is still missing and present the result for review."
        case .missing:
            action = "Start"
            goal = "No artifact exists yet. Develop its first result from its approved inputs and the user's direction, then present it for review."
        case .unreadable:
            action = "Repair"
            goal = "Inspect and repair its unreadable saved artifact using the canonical writer. Preserve prior versions and the user's content, then present the repaired result for review."
        default:
            action = "Continue"
            goal = approvable
                ? "Its current artifact already passes the approval check and the user chose to continue it instead of approving: run the phase again from its current inputs and present the new result for review."
                : "Resolve its missing evidence and present the result for review."
        }
        let detail = (artifact == .missing ? nil : artifact.diagnostic ?? diagnostic).map { "\nApproval diagnostic: \($0)" } ?? ""
        title = "\(action) \(PhaseDisplay.label(phase))"
        prompt = "\(action) the current \(phase) phase using its required workflow. \(goal) Preserve the required phase order. Never approve it yourself.\(detail)"
    }
}
