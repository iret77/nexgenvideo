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

    /// Orders the open requests of an outdated batch from the agent; false when the agent did not take the order.
    func prepareGenerationAgain(_ snapshot: GenerationBatchStore.Snapshot, reason: String?) -> Bool {
        let open = snapshot.batch.payload.items.filter { item in
            snapshot.journal.executions.contains { $0.itemID == item.id && $0.state == .queued }
        }
        let phase = snapshot.batch.payload.phase.flatMap { $0 == projectState?.nextPhaseName ? $0 : nil }
        let prompt = "The user asked for the open requests of generation batch \(snapshot.batch.id) again. Their approved versions no longer match the project"
            + (reason.map { " (\($0))" } ?? "") + " and are withdrawn. Read get_generation_batches with this batchID first and keep its completed outputs. "
            + "Compile exactly these items again from the current project and submit them with prepare_generation_batch under a new requestID, so the user can approve them:\n"
            + open.map { "- \($0.purpose) (item \($0.id))" }.joined(separator: "\n")
            + "\nIf an item is no longer needed or cannot be prepared in the current phase, tell the user which one and why. Never drop one silently."
        let started = agentService.sendWorkOrder(.init(title: String(localized: "Prepare requests again"), systemImage: "arrow.clockwise",
            prompt: prompt, phase: phase), direction: "", mentions: [])
        if started { didStartProductionTurn() }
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
