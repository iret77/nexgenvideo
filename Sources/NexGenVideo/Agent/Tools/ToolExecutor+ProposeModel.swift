import Foundation

extension ToolExecutor {
    /// Presents the host-owned model choice; only the user's answer changes the project's preferred model.
    func proposeModel(_ editor: EditorViewModel, _ args: [String: Any], origin: ToolCallOrigin) throws -> ToolResult {
        try requireDialogOrigin(origin)
        guard let task = GenerationTask(rawValue: try args.requireString("task")) else {
            throw ToolError("task: expected one of \(GenerationTask.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let requested = try args.requireString("model")
        let reason = try args.requireString("reason").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw ToolError("reason: say in one sentence why this model fits.") }

        let index = ModelCatalogOverview.index(catalog: modelCatalog, activation: providerActivation())
        let state = ModelSetupState(index: index, choices: modelSetupChoices(), protectedIDs: [])
        let choices = ProjectModelRouting.choices(for: task, state: state)
        let modelID = modelCatalog.internalId(forLogical: requested)
        guard choices.contains(modelID) else {
            if choices.isEmpty {
                throw ToolError("No usable model serves \(task.rawValue). Ask the user to activate a provider in Settings → Providers.")
            }
            throw ToolError("Model '\(requested)' can't run \(task.rawValue) with the connected providers. Runnable models: "
                + choices.map(ModelCatalog.deriveLogicalId).joined(separator: ", ") + ".")
        }
        let route = ProjectModelRouting.route(
            for: task, preferences: editor.projectModelPreferences, state: state, isEnabled: { self.isModelEnabled($0) }
        )
        if route.source == .project, route.preferredID == modelID {
            return .ok("\(requested) is already this project's preferred model for \(task.rawValue). Use it; no choice is needed.")
        }
        return try presentModelChoice(editor, task: task, proposedID: modelID, choices: choices, state: state, index: index,
            reason: reason, scope: .thisTime, origin: origin)
    }

    /// The native model choice for one task; `scope` is only its preselected answer.
    func presentModelChoice(_ editor: EditorViewModel, task: GenerationTask, proposedID: String, choices: [String],
                            state: ModelSetupState, index: ModelCatalogIndex, reason: String,
                            scope: ProjectModelChoicePlan.Scope, origin: ToolCallOrigin,
                            callerHoldsMutation: Bool = false) throws -> ToolResult {
        try requireDialogOrigin(origin)
        let route = ProjectModelRouting.route(
            for: task, preferences: editor.projectModelPreferences, state: state, isEnabled: { self.isModelEnabled($0) }
        )
        let plan = ProjectModelChoicePlan(task: task, modelIDs: choices, proposedID: proposedID, currentID: route.modelID,
            alternativeIDs: ProjectModelRouting.alternatives(to: proposedID, for: task, choices: choices, index: index))
        let dialog = plan.dialog(reason: reason, displayName: { ProjectModelRouting.displayName($0, index: index) }, listing: { index.listing($0) })
        try editor.pipelineAgentHarness.guardAgentDecision(dialog, editor: editor, callerHoldsMutation: callerHoldsMutation)
        try editor.agentService.presentDialog(dialog, origin: origin)
        var selections = plan.initialSelections
        selections[ProjectModelChoicePlan.scopeSection] = [scope.rawValue]
        editor.agentService.dialogChoiceSelections = selections
        return .suspended("The model choice for \(task.rawValue) is presented in the composer. STOP — the user's answer "
            + "arrives as the next user turn and names the model to use; do not generate until then.")
    }

    private func requireDialogOrigin(_ origin: ToolCallOrigin) throws {
        guard case .externalMCP = origin else { return }
        throw ToolError(
            "External MCP sessions cannot own an in-app dialog. Ask in the MCP client or start the request from an in-app chat."
        )
    }
}
